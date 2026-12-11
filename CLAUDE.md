# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project

Spotify Display (`zyzy8969/spotify-display1`) — a digital keychain that shows live Spotify
listening as album art. Three cooperating parts:

- **ESP32-S3 firmware** (`src/main.cpp`, C++/Arduino via PlatformIO) — BLE GATT peripheral,
  SD-card album-art cache, 240x240 ST7789 LCD, 107 animated transitions (indices 0-116, shared core; BLE 1.15) (frame-composed ones use
  two extra PSRAM buffers, `prevBuffer`/`composeBuffer`).
- **iOS app** (`SpotifyDisplay.swiftpm/Sources/SpotifyDisplay/`, Swift/SwiftUI) — the active
  client: Spotify PKCE auth, ~1 Hz now-playing poll, art download, RGB565 conversion, BLE send.
- **Python tools** (`python/`) — archived prototype sender/color-tuning scripts. Not the active
  client; kept for reference.

GIFs (BLE 1.25, 2026-11-24): GIPHY search or 4 s of one video on the Photos page's GIFs tab (nothing saved;
frames stretched to square), 120x120 frames held in PSRAM and looped by `animTick()` in `loop()`. Since BLE 1.31
(`CAPS:anim240`) new GIFs are 240x240, up to 15 s (192 frames: 15 fps up to 12.8 s): the board keeps only their JPEGs
(`ANIM_MAX_PACKED`, 4.5 MiB) and decodes each frame as it plays (`animStream`); saved 120 px GIFs still work.
Since BLE 1.27 each frame goes over the air as a JPEG and the board decodes and Bayer-dithers it (`tx_dither_bayer`).
Since BLE 1.28 frames after the first carry only the changed rectangle (format 0x03, `tx_dither_bayer_rect`), and
GIFs made from the owner's videos may be kept on the board's SD card (`/gif`, lookup magic `0xCAC4E1EF`); GIPHY
GIFs are never stored on SD (GIPHY's terms).
Since BLE 1.29 the board notifies `RX:<bytes>` every 2 KB of any transfer (`CAPS:rxcredit`): it wakes a
backgrounded app so background sends use fast writes instead of one replied write per round.
Since BLE 1.30 (branch `feat/l2cap`) images go over an L2CAP channel when the board says `CAPS:l2cap:<psm>`
(`L2CAPLink`, records `[kind][len][bytes]`, `docs/L2CAP_PLAN.md`); GATT stays the fallback and carries every reply,
because only GATT notifies wake a suspended app.
Since BLE 1.44 (2026-12-11) the box installs only firmware updates signed with the owner's ECDSA P-256 key
(`tools/fw_sign.py`; public key in `src/fw_pubkey.h`, private key only in the `FW_SIGNING_KEY` repository secret and
the owner's offline copy; never commit it) and never an older build; pairing is Secure Connections only.
The app's cover plays the same frames (`BLEManager.playingAnimation`). The board keeps its last GIF in PSRAM
for a cover tap to replay it (BLE 1.26). The GIPHY key is the app's own, built in by CI from the
`GIPHY_API_KEY` repository secret; never commit it. Planned next: peer-to-peer connection (see
`docs/FUTURE_*.md`).

## Developer environment constraints (important)

The owner develops on **Windows and has no Mac — Xcode is unavailable locally.**

- Firmware: build/flash locally with PlatformIO. This is the only part testable on this machine.
- iOS app: Swift sources are editable, but **cannot be compiled locally.** The authoritative
  iOS build is the `ios` job in `.github/workflows/build.yml` (GitHub-hosted macOS runner),
  which uploads an unsigned `.ipa` artifact to sideload from Windows via Sideloadly/AltStore.
- **BLE and hardware cannot be tested from here.** Never state that hardware behavior is fixed.
  After each change, list concretely what must be verified on the physical device — see
  `docs/VALIDATION_CHECKLIST.md` for the standing on-device test script.

## Working rules

- **Work only on a new git branch. Never commit to `main`.**
- **Ask before**: deleting files, changing the BLE protocol, or changing pin/hardware config.
- The BLE protocol is a **shared contract** between firmware, the iOS app, and the Python
  scripts. If any of them changes, keep the others in sync, update `docs/BLE_PROTOCOL.md`
  (it carries its own version number), and say explicitly what changed.
- Small steps. After each, say what to verify on the device.

## Commands

### Firmware (PlatformIO, the one locally buildable target)

```powershell
pio run -e esp32-s3-devkitc-1
```

```powershell
pio run -t upload
```

```powershell
pio device monitor -b 921600
```

```powershell
pio device list
```

Type `bench` in the serial monitor to draw and time every transition on the panel (`TXB <index> <name> total=…
worstStep=… waits=… work=…`, 2026-12-11).

Transition core golden check (CI job `transitions`, no device): `tools/txbench/harness.cpp` draws every index × 3
seeds × 3 speeds into memory and hashes the panel at every pause; CI builds it against the core at `TX_BASE` and at
HEAD and `tools/txbench/compare.py` fails on any difference. A core change must keep every step's pixels, or move
`TX_BASE` on purpose with the owner's OK. Needs `g++` (none on the owner's PC: CI only).

`platformio.ini` hardcodes `upload_port`/`monitor_port` as `COM6` (upload at 921600 baud); change it if the board
enumerates elsewhere. There is no firmware test suite (`test/` holds only a README).

### iOS app

```powershell
python ios/gen_xcodeproj.py
```

`ios/SpotifyDisplay.xcodeproj` is **generated** and compiles the same sources as
`SpotifyDisplay.swiftpm`. Re-run `gen_xcodeproj.py` from the repo root after adding or
renaming any Swift file under `SpotifyDisplay.swiftpm/Sources/SpotifyDisplay/`, or the cloud
build will not see it.

Cloud build (no Mac needed): push, or run the **Build** workflow from the Actions tab; download
the `SpotifyDisplay-unsigned-ipa` artifact. On a Mac the equivalent is
`xcodebuild -project ios/SpotifyDisplay.xcodeproj -scheme SpotifyDisplay ... build`.
`swift build` on the swiftpm package is unreliable in sandboxed environments and is not the
authoritative check.

Unit tests live in `ios/SpotifyDisplayTests/` (a test target only in the generated xcodeproj, not in
`SpotifyDisplay.swiftpm`). CI runs them on a simulator after the IPA upload. The generator picks up every `.swift`
file in that folder; re-run it after adding one.

### Python tools

```powershell
cd python; python -m venv venv; venv\Scripts\activate; pip install -r requirements.txt
```

Copy `env.example` to `.env` for `SPOTIFY_CLIENT_ID`/`SECRET`. `.env` is gitignored.

## Architecture

### Data flow

Spotify Web API (poll ~1 Hz) → art URL → download JPEG → `ImageProcessor` resize (native colour, no grade)/
JPEG at 0.95 (BLE_PROTOCOL 1.27; 0.88 until 2026-12-04; GIF frames 0.80) → app decodes it and dithers with the shared core's `tx_dither_atkinson`
(the mirror frame) → BLE cache-key probe → hit: firmware renders from SD; miss: send the JPEG if the board
sent `CAPS:jpeg`, else raw-DEFLATE the frame if it sent `CAPS:deflate` (1.11), else raw → chunked BLE
image write → (nothing drawn until complete) → firmware decodes (ROM TJpgDec → `jpegRGB` → Atkinson →
`rxBuffer`) or inflates (ROM `tinfl`) → transition draw + SD save → ACK. The app also prefetches the next 10 queued covers (store-only; 0.3 s after a song change in the background).

### Firmware (`src/main.cpp`, ~2000 lines, plus the shared transition core)

The Bluetooth stack is **NimBLE-Arduino 2.6.0** (since 2026-12-04, branch `feat/l2cap`; was the core's Bluedroid,
which has no L2CAP channels: `docs/L2CAP_PLAN.md`). The critical structural constraint: **BLE callbacks run on
NimBLE's host task, which has a small stack (4 KB).**
Every callback class (`CacheCheckCallbacks`, `ImageTransferCallbacks`, `BrightnessCallbacks`,
`MyServerCallbacks`) does nothing but copy bytes and set a `volatile` flag
(`cacheCheckPending`, `imageTransferComplete`, `statsRequestPending`, `clearCachePending`).
All SD, display, and transition work happens in `loop()`, which has the large stack. Do not move
work into a callback — it overflows the stack and crashes the board.

`loop()` is the single owner of ordered state transitions, in this sequence: pending stats →
pending clear-cache → pending cache check (which first *resets* a partial `RECEIVING_DATA`
frame) → transfer-complete (copy rx → image, transition draw, ACK, then SD save) →
connect/disconnect UI. Exception: a cache
check waits one iteration while `imageTransferComplete` is pending, so a finished frame is drawn and
saved (under `transferCacheKey`, snapshotted at its header) before a hit can load over
`imageBuffer`. Disconnect recovery
and waiting-screen reset were deliberately consolidated into this one path to stop duplicate
resets; keep them there.

Transfer state machine: `WAITING_FOR_SIZE` → `RECEIVING_DATA` → `COMPLETE`. A valid header
arriving mid-frame is treated as a client resync and discards the partial frame.

Two PSRAM frame buffers: BLE chunks land only in `rxBuffer`, and nothing is drawn from it while
it fills (owner's choice, 2026-11-20: "whole image, then show" — no progressive draw). On
completion `loop()` copies rx → `imageBuffer` and draws it with a transition, like a cache hit.
`imageBuffer` is the picture on the panel (SD load/save, transitions). A transfer abandoned by a
skip or an app suspension therefore never changes the screen.

Transitions live in a **shared C++ core**, not in `main.cpp`:
`SpotifyDisplay.swiftpm/Sources/TransitionsCore/transitions_core.cpp` + `include/transitions_core.h`
(the `TransitionType` enum, every transition, the name table, `tx_name`/`tx_resolve`/`tx_run`). Both
the firmware (built once via `src/transitions_core_fw.cpp`; `platformio.ini` adds the include path) and
the iOS app compile it, so the app can draw exactly what the board draws. It must stay free of
Arduino/ESP/Apple headers: all output goes through the `TxPanel` function pointers (bitmap, pixel,
wait, large alloc), and randomness comes from a seeded xorshift (`tx_random`), never `random()`.
**New transitions go in the core**, with a new enum value appended (indices are the BLE header's
transitionIndex: never renumber). `main.cpp`'s `runTransition()` is the board wrapper: 1x1 window
resync, `TRANSITION_START:<index>:<seed>:<expectedMs>:<oldBlack>` notify (BLE_PROTOCOL 1.13, sent from
`loop()`), then `tx_run` with an `esp_random()` seed, timed per index for the next `expectedMs`.

Cache: 16-byte MD5 key from the app, stored as `/cache/<first key byte in hex>/v1_<key>.bin` with a CRC32
trailer (256 subfolders since 2026-12-04, made on first save: FAT searches a whole folder per open, ~330 ms with
~320 files in one). No cap on covers but the card (owner: "cache shouldnt be limited"). Files elsewhere in
`/cache` from older firmware are ignored (the owner clears the cache instead of migrating); Clear cache deletes them.
An in-memory index (`cacheIdx*`, a PSRAM hash set that doubles as it fills) means a lookup never searches the
card. Boot only lists `/cache`; each subfolder is read the first time a lookup needs it, the rest while idle
(`cacheIndexLoadStep`), and a count for the phone reads them all (reading all 256 at boot took 4 s).
Writes are temp-write-then-rename; CRC mismatch deletes the file and reports a miss so the
client falls back to a full transfer. Firmware owns filename/version semantics — the app's key
is a hint. Telemetry goes out as `CACHE_COUNT:`/`CACHE_HEALTH:`/`CACHE_HIT_MS:` messages, and
clients must keep count parsing tolerant of the optional ones.

The ACK is sent **after the draw**, not on last chunk received (the phone must not start the next image while the
transition still reads `imageBuffer`). Since BLE 1.43 the SD save comes right after the ACK: the next transfer lands in
`rxBuffer` and only `loop()` changes `imageBuffer`, so the save cannot be torn; a cache check is handled after it.
Saved-ahead covers save from a copy in `composeBuffer` (the next transfer overwrites `rxBuffer`).

**Dithering (since BLE 1.27, 2026-12-03):** JPEG covers are dithered **on the board** after decoding,
by `tx_dither_atkinson` in the shared transition core; the app runs the same function on its own decode
of the same JPEG so its mirror matches. Raw and DEFLATE frames still arrive dithered by the phone and
are never re-dithered. JPEG before dithering, never after: compression smears the dither pattern.

### iOS app

- `BLEManager` — `CBCentralManager` with state restoration (`willRestoreState`), scans by GAP
  name `Spotify Display`, subscribes to Status/Cache/Image/Message, then **reads** Status
  because firmware's `READY` notify fires before the client has subscribed. Owns
  `processTrack` (cache probe → transfer), write-without-response queueing via
  `peripheralIsReadyToSendWriteWithoutResponse`, a `readyEpoch` guard that invalidates
  in-flight transfers across reconnects, an 8 s post-chunk SUCCESS timeout, and
  counted background time (`holdTransferBackgroundTime`/`releaseTransferBackgroundTime`):
  `SpotifyManager` takes a hold *before* launching a send and `processTrack` takes its own, so an
  overlapping cancelled send can't end the live one's background time.
- `SpotifyManager` — PKCE auth (no client secret; redirect `spotifydisplay://callback`),
  proactive token refresh, ~1 Hz currently-playing poll with HTTP 429 `Retry-After` cooldown,
  per-track failure cooldown plus global backoff after display errors, and
  `requestResync`/`lastSentToDisplayTrackId` to stop 1 Hz resend loops.
- `ImageProcessor` — JPEG decode → CIImage Lanczos resize (colour grade off since 2026-11-22: `applyColorGrade`) → RGBA
  rasterize → dither (`DitherMode`) → packed LE RGB565.
- Views — `ContentView` (root: owns the managers, picks the screen, applies the theme),
  `NowPlayingView` (now playing + sending state, live strip, playback controls),
  `SignedOutView`, `SettingsView` (incl. theme picker), `StatsView` (transfer log + live
  details, shown when "show stats" is on). Views only *read* manager state.
- Theme system — `Theme` (token struct per theme, exposed as `\.theme` in the environment),
  `ThemeTypography` (text roles → fonts scaled with Dynamic Type), `ThemeCopy` (wording per
  theme), `CrayonShapes` (seeded wobble shapes and icons; wobble 0 = crisp for Quiet),
  `ThemeComponents`. Add a theme by adding a `ThemeID` case and its tokens, not new screens.
- `KeychainHelper` holds tokens; Client ID comes from `Resources/Info.plist`
  (`SpotifyClientID`) with a UserDefaults override in Settings.

## Known race-sensitive areas

Changes here need on-device stress testing (rapid skip, disconnect mid-transfer):

- `BLEManager` cache-hit confirmation timing — the app must wait for the authoritative
  `CACHE_RENDERED` message rather than showing optimistic cache-hit UI.
- `SpotifyManager` skip/resync sequencing and in-flight cancellation. Polls overlap and can
  answer out of order; `pollOnce` drops any answer older than one already applied (`pollSeq`)
  and ignores every recently replaced track for 3 s (`recentlyReplaced`); going back to a track
  replaced within 20 s needs 1.5 s of agreeing answers (`returnCandidateId`). It also drops answers
  whose Spotify `timestamp` is older than the newest seen (a lagging Spotify server; accepted after
  5 s so a real device switch still goes through). Without these, an old answer re-sends the
  previous song right after the new one is drawn.
- `src/main.cpp` partial-frame and transition sequencing during rapid track changes.
- Skip-render artifact: root cause found 2026-11-19 — cache replies carry no song id, so after a
  skip the old song's late reply was matched to the new song. The app now never sends a cache check
  while the board still owes a reply (`BLEManager.cacheReplyOwed` / `imageAckOwed`). Fix awaiting
  hardware verification; keep that invariant when touching the cache/transfer path.

## Project tracking

`PROJECT_STATUS.md` is the most recent state snapshot and wins over `TODO_SWIFT.md` (the longer
roadmap and bug backlog) where they disagree. `docs/BUG_REGRESSIONS.md` lists every fix commit and what pins it (a test or the device checklist). `docs/DEV_HANDOFF.md` records what was last
committed and what still needs device verification.

The iOS UI follows the user's Design canvas mockup. Two user-selectable themes remain (Serif was
removed 2026-11-22): **Crayon** (default; hand-drawn crayon marks, Chalkboard SE; day = white,
night = chalkboard) and **Quiet** (system font, small colour accents; night = near-black, its
original, day = light grey). The theme is picked in Settings and stored under
`@AppStorage("uiTheme")`; each theme's day/night choice under `uiDark.<theme>`. The
older monochrome `SpotifyDisplay_UI_Spec.md` is superseded; only its live strip under the art
and its "debug stats behind a Settings toggle" ideas were kept. GIFs are built (a tab on the Photos
page, not the canvas's "+ gif" button). The canvas's live serial log and 240x240 device-screen boards
need firmware or BLE protocol changes and are not built; ask before starting them.

## Hardware pins (do not change without asking)

LCD: BL 20, RST 42, DC 38, CS 39, MOSI 41, SCLK 40. SD: CS 17, MISO 16, MOSI 18, CLK 21. Status LED (WS2812B): 15 — blue cache hit, orange transfer or a song never shown before (BLE 1.17), green done, red error; driven only from `loop()`.
Display 240x240, frame size 115,200 bytes. **Display SPI runs at 40 MHz — do not raise it.** 80 MHz
(above the ST7789's ~62.5 MHz rating) garbled transfers: covers logged as drawn never appeared, single
lines, stray squares (webcam-verified 2026-11-20). The S3's SPI clock is 80 MHz / integer, so there is
nothing between 40 and 80. `runTransition()` also resyncs the panel window with a 1x1 write first,
because Arduino_ST7789 caches CASET/RASET and one garbled command used to stick for several songs. Board needs PSRAM (`qio_opi`, 16 MB flash,
`huge_app.csv` partitions). `resources/` holds ST7789 gamma tuning references.
