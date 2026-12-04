# L2CAP transfers: build plan (2026-12-04, not started; needs the owner's go-ahead)

**Why:** new songs with the app closed move at 13-16 KB/s over GATT, because iOS sends about one queued
write per wake. In the spike (`spike/l2cap`, `spike/l2cap-board/VERDICT.md`), an L2CAP channel moved
68 KB/s with the phone locked for a minute, and 76 KB/s with the app open. A 30 KB cover would take about
0.45 s with the app closed, down from ~2 s.

**What the spike settled:**
- Data on the channel does not wake a suspended app; GATT notifies do. The board's existing notifies
  (`RX:` every 2 KB, the heartbeat, the ACK) stay the wake source, and the app refills the channel on each one.
- The board's current stack (Bluedroid in Arduino core 2.0.17) has no L2CAP channel API. NimBLE-Arduino
  2.6.0 has one, so the firmware has to move to NimBLE first.

## Phase 1: firmware Bluedroid → NimBLE, nothing else changes

The phone must not be able to tell. Same GATT table, UUIDs, properties, advert name, messages and timing,
so no BLE protocol change, and the current app and the Python sender keep working.

The Bluedroid code in `src/main.cpp` (3888 lines) is about 300 lines:

| Today (Bluedroid) | NimBLE-Arduino 2.6.0 |
|---|---|
| `BLEDevice.h`, `BLEServer.h`, `BLEUtils.h`, `BLE2902.h`, `esp_gap_ble_api.h` | `NimBLEDevice.h` |
| `onGapEvent` (PHY, data length, conn params, lines 428-460) | `NimBLEServerCallbacks::onConnParamsUpdate` / `onPhyUpdate` / `onMTUChange` |
| `MyServerCallbacks::onConnect` with `esp_ble_gap_set_pkt_data_len`, `esp_ble_gap_set_prefered_phy` | `onConnect(NimBLEServer*, NimBLEConnInfo&)` + `setDataLen(handle, 251)`, `updateConnParams(handle, 12, 12, 0, 400)` (as in the spike) |
| 4 `onWrite(BLECharacteristic*)` classes (cache 516, image 911, LED 1085, brightness 1149) | `onWrite(NimBLECharacteristic*, NimBLEConnInfo&)`, bodies unchanged |
| `new BLE2902()` on 4 characteristics | removed (NimBLE adds the CCCD for NOTIFY itself) |
| `esp_ble_gap_set_prefered_default_phy` | `NimBLEDevice::setDefaultPhy(2M, 2M)` |
| 48 `setValue` + `notify()` | unchanged (same API) |

The rule that callbacks only copy bytes and set flags stays. NimBLE runs every callback on its host task,
which also has a small stack (raise `CONFIG_BT_NIMBLE_TASK_STACK_SIZE` if the image callback needs it).
GATT and L2CAP callbacks then share that one task, so they can never run at the same time as each other.

Side benefit: NimBLE uses roughly 50 KB less RAM and less flash than Bluedroid.

**Check on the device before Phase 2** (the whole of `docs/VALIDATION_CHECKLIST.md`), especially:
- the app finds and reconnects to the board, including after a board reset and after iOS restores the app
  in the background (the board's Bluetooth address must not change with the stack);
- the serial log shows the 15 ms interval, 2M PHY and 251-byte data length;
- covers (JPEG, DEFLATE, raw), cache hits, photos, GIFs, the startup picture, brightness, the LED and
  `RX:` wakes all behave as before;
- rapid skips, and a disconnect in the middle of a transfer.

## Phase 2: BLE 1.30, images over L2CAP (additive, GATT stays as the fallback)

**Board:**
- opens an L2CAP server (PSM 0x0081 or similar, SDU 5000 as in the spike) and announces
  `CAPS:l2cap:<psm>` in the stats reply;
- the body of `ImageTransferCallbacks::onWrite` becomes `imageWrite(const uint8_t*, size_t)`, called by
  both the GATT callback and the channel's record parser. Headers, resync, `rxBuffer`/`animPacked`,
  `RX:` notifies, the ACK after draw and save, and the cache path do not change.

**Channel records** (the stream is cut into SDUs anywhere, so it needs its own framing):
`[kind u8][len u16 LE][len bytes]`.
- `0x01` is a header: exactly what is written to ffe3 today, and it resyncs the same way.
- `0x02` is a data chunk.

The app writes whole records only, so a skip stops between records and then sends the new header record.
The channel is one ordered stream, so the old transfer's bytes always arrive before the new header. Data
that arrives with no header (after a cache check reset the frame) is dropped, as it is on GATT today.

**App** (`BLEManager`; new `L2CAPLink` class for the channel and its streams):
- after `CAPS:l2cap`, open the channel. Re-open it after every reconnect and state restoration: iOS does
  not restore channels;
- `writeTransfer` is the only place that sends images (covers, photos and GIFs all go through it). When the
  link is open, it writes the header record and data records into the output stream, refilling on
  `hasSpaceAvailable` and on every board notify. Otherwise it uses the GATT path as today;
- `readyEpoch`, the ACK wait, the 8 s timeout, `cacheReplyOwed`/`imageAckOwed` and progress from `RX:`
  stay as they are;
- if the channel fails to open or closes, fall back to GATT for the rest of the connection and log it.

**Unchanged:** cache checks, transition, brightness and LED writes stay on GATT. The Python sender stays
on GATT and needs only a note.

**Docs:** `BLE_PROTOCOL.md` 1.30 (CAPS, PSM, record format, wake rule); CLAUDE.md data-flow and BLE stack
lines; checklist items.

**Check on the device:**
- background speed with the app closed (the Live log's KB/s);
- rapid skips while sending over the channel: no half frames and no old cover after a skip;
- a disconnect mid-transfer, then reconnect and reopen the channel;
- iOS restoring the app with the board on, then the first cover;
- GIFs and photos over the channel;
- an old app against the new firmware (GATT only) still works.

## Phase 3: tuning (only if Phase 2 leaves time on the table)

- SDU size and NimBLE buffer counts (`MSYS`) to try:
  - the app-open speed is 76 KB/s against 43-55 KB/s on GATT;
  - the app-closed speed depends on how much the app hands iOS per wake.
- Whether `RX:` every 2 KB is still needed when the channel carries the data, or the heartbeat is enough
  (fewer notifies leave more air time for data).

## Risks

- **Phase 1 touches every Bluetooth path at once.** That is why it ships alone and gets the full
  checklist before any L2CAP code.
- **The board's Bluetooth address or advert changes with the stack.** The app would then look for a new
  board, and state restoration would miss it. Check the address in the serial log before and after.
- **Race-sensitive paths** (CLAUDE.md "Known race-sensitive areas"): the cache-reply and ACK rules do not
  change, but the image bytes now arrive on a different channel from the cache check, so skip tests matter
  more than usual.
- **NimBLE host task stack.** The image callback copies into PSRAM and parses headers. Watch for stack
  overflow resets in Phase 1.

## Branch and order

New branch `feat/l2cap` from `feat/jpeg-transfer` (not from the spike). Steps:
1. Phase 1 firmware;
2. the owner flashes it and runs the checklist;
3. Phase 2 firmware, app and docs;
4. a cloud build;
5. the owner checks it on the device;
6. Phase 3 if wanted.

The spike branch stays as the record of the measurement.
