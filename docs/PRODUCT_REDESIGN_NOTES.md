# Product redesign notes (from the 2026-11-28 redesign review)

What the product version of Spotify Display should change, split into what can be done on today's dev board and
what waits for the plan B board. Nothing here is built yet. Items marked **protocol** change the shared BLE
contract: ask the owner first, then update `docs/BLE_PROTOCOL.md` and the app together (CLAUDE.md rules).

Plan B board (chosen by the owner 2026-11-28): STM32U5G9 + certified Nordic nRF54L15 BLE module, AUO H163QLN01
1.63" 320x320 AMOLED in DSI command mode (kept on purpose: the owner likes its raw, prototype-like look). Hardware
notes live in `hardware/pcb/concepts/plan-b/`.

Already done on the dev board, so not on these lists: LE 2M PHY, MTU 517, fast connection interval, DEFLATE frames.

## Can be done now, on the ESP32-S3 dev board

| # | Change | Why | Kind |
|---|---|---|---|
| N1 | **Request IDs on every reply** (cache check, image ACK, replay) | Cache replies carry no song id; the 2026-11-19 skip artifact came from that. `cacheReplyOwed` works around it; an ID removes the bug class | protocol |
| N2 | **Task watchdog** (`esp_task_wdt`) on `loop()`; log `esp_reset_reason()` at boot and report it in stats | A hung board just looks dead today, with no record of why it reset | firmware only |
| N3 | **BLE pairing/bonding** (LE Secure Connections) | Any phone in range can push images now | protocol (security level) |
| N4 | **Firmware update over BLE** | No way to fix boards already in people's hands. Needs a partition table with two app slots (16 MB flash has room; `huge_app.csv` has one) | partition + protocol |
| N5 | **Song detection from Apple Media Service (AMS)** on the dev board | Owner's plan: read the iPhone's own now-playing (title, artist, album, play state, track change) straight from iOS, like a watch does. Works for any music app, wakes the app only on a real track change, avoids 1 Hz Spotify polling and its API user limits. Needs N3 (AMS requires bonding). The app then only fetches the art | firmware + app |
| N6 | **Store covers compressed on SD** (keep the DEFLATE stream the app already sends) | Smaller files, faster SD writes and reads; the board already inflates on transfer | firmware only (cache file format v2) |
| N7 | **Fault log** on SD, pulled by the app | Field debugging | firmware + app |

Suggested order: N2 (no risk), N1, N3 then N5, then N4. N6 and N7 any time.

## Waits for the plan B board (product firmware rewrite)

- **RTOS with message passing**: Zephyr on the STM32U5 and on the nRF54L15. Tasks for BLE, storage, display, power,
  input, update. Keep today's rule "one owner per piece of state"; replace `volatile` flags with queues.
- **Keep the shared transitions core** (`TransitionsCore/`); draw with the U5's 2D hardware (DMA2D / GPU2D) and send
  only changed regions to the panel (command mode, partial window, synced to TE).
- **Images as JPEG** (~20-30 KB at 320x320) instead of raw RGB565 + DEFLATE, decoded on the board. Check whether the
  U5G9's hardware JPEG codec applies, else software decode. Panel likely takes 24-bit over DSI, so maybe no dither. (protocol)
- **Bulk transfer over L2CAP CoC** instead of GATT write-without-response; one binary message format with request
  IDs, capability list and version. (protocol)
- **Storage**: 128 MB SPI NAND (1.8 V) with littlefs instead of 2 GB SD NAND: ~5,000 JPEG covers, ~$40 less per unit.
- **Firmware updates**: MCUboot, signed images, two slots, rollback; mcumgr over BLE (iOSMcuManagerLibrary in the app).
- **Power states**: screen on (panel holds the picture, MCU in Stop 2), screen off, ship mode. Wake on button or BLE.
- **Factory**: test firmware, serial-number and key provisioning, pogo-pin test jig.

## Plan B cost decisions (owner, 2026-11-28)

- **Decided:** 128 MB serial NAND + JPEG covers instead of the 2 GB SD NAND (~$35-40 saved per unit).
- **Decided:** one power-management chip (e.g. Nordic nPM1300) instead of BQ24074 + TPS63802 + MAX17048 + 2 LDOs.
- **Radio decided:** KAGA FEI ES4L15BA1 (FCC 2A6NFES4L15, single modular, antenna >= 7 mm from people);
  backups Ezurio BL54L15u, Murata 2NR.
- **Decided:** smaller battery (suggested 400 mAh 403035, 4 mm; exact size to confirm after dev-kit current tests).
- **Open:** cheaper STM32 (U5F9 vs U5G9 vs U599/U5A9; only U5F9/G9 have the hardware JPEG codec). Owner undecided.
- **Decided:** no power slide; the side button is the power button (nPM1300 SHPHLD: press = on from ship mode,
  firmware long-press = ship mode, 10 s hold = forced restart). Applied in the rev 0.5 board
  (`hardware/pcb/concepts/plan-b/README.md`).
- **Screen seller extras (MLD1634212, each +$0.50 at 1,000 pcs), owner 2026-11-28:** backlight = n/a (AMOLED);
  touch = decide later (button-only for now); custom FPC vs AXE520127 socket = worry about later.
  Seller's stock pinout (owner, 2026-11-28) matches J3 pin for pin (1-3 ELVSS, 4 VDD, 5 IOVDD, 6 GND, 7 TE, 8 MTP ->
  GND, 9 RESX, 10 SWIRE, 11-13 ELVDD, 14 GND, 15/16 D0N/P, 17 GND, 18/19 CLKN/P, 20 GND), and the drawing's sizes
  (32.08 x 36.48, 29.28 AA, 2.81 offset) are the ones the board uses: same panel as the AUO H163QLN01. Still to ask
  the seller: the part number of the board-to-board plug on the flex end (Detail A), to confirm it mates with
  AXE520127.
- **Firmware work this creates (product rewrite):** nPM1300 driver over I2C 0x6B: enable the charger (4.20 V, ~200 mA
  for 400 mAh) and raise VBUS to 500 mA after reading CC at every boot; turn on LDSW2 (panel 3.0 V) and LDSW1 (LED)
  when needed; handle the PMIC interrupt (button presses, VBUS, charge events); long-press -> ship mode only with USB
  unplugged; nRF Fuel Gauge library for battery %. SPI NAND driver + a flash file layer (e.g. FatFs over a NAND FTL
  or LittleFS) for the JPEG cover cache.

## Status: rev 0.5 board is UNFINISHED (owner, 2026-11-28)

The rev 0.5 board (`hardware/pcb/concepts/plan-b/plan-b-kaga.kicad_pcb`: nPM1300, W25N01GV NAND, APS6404 PSRAM,
side-button power, KAGA radio) is routed and DRC-clean apart from the inherited SW2 hole clearances, but it is a
working draft, not a release. Do not order it. Open before it can be called done:

- **Radio not decided: KAGA ES4L15BA1 vs Ezurio BL54L15.** Same nRF54L15 chip, so firmware carries over.
  - KAGA: 8.55 x 3.25 mm, FCC 2A6NFES4L15 / ISED / Japan (CE not confirmed), $23.62 at 1 (Mouser), ~$10-15 at
    volume (estimate). Already placed and routed.
  - BL54L15 trace antenna (453-00001C/R): 14 x 10 x 1.6 mm (series figure), pre-certified per Ezurio (regions not
    checked), no price on Ezurio's site. Needs a re-layout of that edge; keep-out and magnet-plate notch stay.
  - BL54L15 MHF4 version (453-00044) + certified mFlexPIFA EFA2400A3S-10MH4L (25.4 x 23.4 x 2.5 mm, Ezurio says it
    can mount directly on metal, so it could stick inside the magnet back): removes the board keep-out and plate
    notch, but adds a cable, thickness and a larger module. Other certified antennas (NanoBlue 44 mm, i-FlexPIFA /
    FlexPIFA ~40 mm) are too long or need distance from metal.
  - BL54L15u (~6.3 x 7.9 mm, ~$4.80 earlier): not found on the series page; confirm it is still sold.
  - **Next:** live DigiKey/Mouser prices for all of them and their certification regions, then decide.
- Still to verify on the draft: STM32 alternate functions for SPI3 (NAND) and OCTOSPI1 (PSRAM) in DS14395, nPM1300
  QFN32 exposed-pad land, TPS65631W input range vs VSYS up to 5.5 V, KAGA footprint vs KAGA's CAD file, USB-C PTH
  legs under the screen edge, the screen flex's board-to-board plug part number vs AXE520127, cheaper STM32 (#3).

## Making it cheaper to produce (owner wants it even cheaper, 2026-11-28)

Estimated cost now ~$55-73 per unit at 1,000 (incl. PSRAM); target retail $50-60 needs roughly $25-30 to make.
Ideas, biggest saving first (all estimates until quoted):

| Idea | Saves / unit | Catch |
|---|---|---|
| Injection-moulded case instead of printed nylon ($0.50-1.50 vs $6-10) | $5-8 | Mould ~$3-8k one-off; worth it from ~1,000 units. Keep printing for prototypes |
| Cheaper radio module (BL54L15 / BL54L15u vs KAGA ~$10-15) | $5-10 | See the radio decision above |
| Bare nRF54L15 chip + own antenna (~$2) | $8-13 | Own FCC/CE testing ~$10-20k one-off; only pays at ~5,000+ units |
| STM32U5F9 instead of U5G9 (decision #3) | $1-2 | None known: keeps DSI and the JPEG codec, drops crypto. Check stock |
| Stock disc magnets in a plastic back instead of a custom NdFeB plate | $1-3 | Weaker grip, still plenty for a keychain |
| Screen at the 3,000 tier ($7.40) or negotiated | $0.60-1.60 | Upfront cash |
| JLCPCB "basic" parts instead of "extended" where possible; panelize boards | $1-2 | Helps small batches most |
| Snap-fit back instead of 4 screws; a test jig | $1-2 | Owner likes the visible Torx screws |
| Skip PSRAM | ~$1 | Owner chose it to de-risk the firmware port |

The top three (moulded case, U5F9, cheaper radio) bring it to roughly $40-55. Getting near the $50-60 retail target
likely needs the bare-chip radio at volume plus quoted prices for the STM32, screen and assembly.

## Bring-up order for plan B: prove the screen on a dev kit first (owner, 2026-11-28)

Plan B may be the real product board, so de-risk it before ordering the custom PCB:

1. **STM32U5G9J-DK1 dev kit** (ST's own board, DSI screen on it): learn the toolchain (CubeIDE/CubeMX or Zephyr),
   flashing (ST-Link / USB DFU) and get a picture on its own screen.
2. **AUO H163QLN01 on the dev kit**: small adapter board (AXE520127 socket + TPS65631W + 1.8 V / 3.0 V LDOs) wired to
   the kit's DSI. Prove: RM69032 init code (spec v6.0 section E.2), command mode, partial updates, TE sync, LP/HS
   switching (known U5 DSI quirks), power sequence, real current draw at 300 nits.
3. **Nordic module (nRF54L15) on its dev kit**, linked to the U5 kit over UART: BLE to the app, transfer speed.
4. Only after 1-3 pass: order the plan B custom PCB.

## Long battery life, cheaply (owner asked to keep these, 2026-11-28)

- Turn the screen off after a timeout, and wake it with the button or on a new song.
- Dim it, and use dark backgrounds around text.
- Let the processor sleep whenever the picture isn't changing.
- Fit the biggest battery the case allows. It's a cheap upgrade, at the cost of thickness.

### Where the brainstorm stopped (estimates and ideas, nothing decided or measured)

- Screen always on: about 16 hours at most on 400 mAh (the panel alone is ~25 mA on album art). With a screen
  timeout, 1-2 weeks of standby looks possible if the electronics sleep near 1 mA.
- Leaning: keep rev 0.5. Open question: does the screen need to stay on all the time?
- Chip idea: the nRF54L15 stays awake and the STM32 sleeps. Check first that the HCI UART (USART3) can wake the
  STM32U5 from Stop 2; LPUART1 may be needed (board change).
- Rev 0.5 reliability issues seen in the board file (not fixed): most power nets other than VBAT, GND and 3V3 are
  routed at 0.1 mm; the battery thermistor is a fixed 10k; the DSI clock pair differs by ~3.6 mm; no ESD part on
  the side button; check the WS2812B's minimum voltage against 3.3 V.
- SiFli (owner: look into it). First check, 2026-11-28, from SiFli's datasheets/wiki; nothing quoted or tested:
  - SF32LB56x: **no MIPI DSI** (QSPI/SPI/8080/RGB only), so it cannot drive the 1.63" panel. BLE connection at
    500 ms ~12.5 uA + standby 1.7 uA (datasheet V1.9.4, table 4-6).
  - SF32LB58x: MIPI DSI (command/video), JPEG codec, ~3.7 MB SRAM, but the chip is BGA256 at **0.4 mm pitch** and
    SiFli asks for a 6-layer HDI board (expensive). A 24 x 24 mm SF32LB58-MOD exists; price, antenna and whether
    it eases the board are unchecked.
  - SF32LB52x: cheap (third-party module ~$4.60 at 1 on LCSC, C42924267), in Zephyr, used in Pebble Time 2, but no
    DSI: needs a QSPI screen.
  - No FCC/CE or Bluetooth listing found for any SiFli chip or module.
  - Ask sales@sifli.com: 58-MOD price and certifications, sleep current with a DSI panel holding a picture, and
    whether the AUO H163QLN01 (RM69032, 1 lane) is supported.
- Bluetooth SIG product fee listed as $12,000 (2026 schedule), on top of FCC/CE testing.

## Song detection roadmap (owner, 2026-11-28)

1. Now: AMS on the dev board (N5), the iPhone's own now-playing info, no Spotify login needed for detection.
2. Art: the app looks up the cover when AMS reports a change; Spotify sign-in stays the art source for now.
3. If the product gains users: apply for Spotify extended API access (development-mode apps are limited to a small
   number of named users; check Spotify's current rules before launch).
4. Android (future): `MediaSessionManager` gives now-playing and album art from any music app.
