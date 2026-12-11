# Fixed bugs and where each one is pinned

Every `fix` commit in the history (2026-12-11 sweep: 60 commits). **11** are pinned by an automatic check
that runs in CI; the rest depend on Bluetooth timing, the LED, the panel or how a screen looks, and are covered by
`docs/VALIDATION_CHECKLIST.md` on the device. When a fix's logic can move into a pure function, add a test to
`ios/SpotifyDisplayTests/FixedBugRegressionTests.swift` and update its row.

Also pinned since 2026-12-11, without an older fix commit: every board message reader is fuzzed
(`BoardMessageFuzzTests`, which found a crash on a garbled `TRANSITION_START` index), and every transition is
checked pixel for pixel against a fixed base at every step (`tools/txbench`, CI job `transitions`).

| Commit | Date | Fix | Pinned by |
|---|---|---|---|
| `24c7e3b` | 2026-12-09 | fix(ui): header gap; Settings controls centred, status bar under the icons, no song name | on device: SwiftUI layout / motion, judged by eye (VALIDATION_CHECKLIST) |
| `478c804` | 2026-12-09 | fix: static songTextDelayMs in the after-green mirror | on device: LED / panel timing on the board |
| `723900e` | 2026-12-08 | fix(text): explicit CGFloat angle maths | CI build (compile fix) |
| `9c525a9` | 2026-12-08 | fix(test): run the firmware packet tests on the main actor (CI test build failed) | FirmwareUpdateTests run on the main actor (CI) |
| `140bfd1` | 2026-12-08 | fix(ui): the box flies into Settings by measured frames, not matchedGeometryEffect (it showed no movement) | on device: SwiftUI layout / motion, judged by eye (VALIDATION_CHECKLIST) |
| `c2cd50b` | 2026-12-08 | fix: audit fixes - free update buffer, crash rollback to the other slot, drop strangers fast, update frees GIF memory, firmware packet tests, CI builds firmware once | FirmwareUpdateTests (packets); rollback/strangers on device |
| `96def46` | 2026-12-06 | fix(ui): song band bottom right-aligned, Settings flip keeps old picture, GIF video import fallbacks, smoother Live entry, movable text | on device: SwiftUI layout / motion, judged by eye (VALIDATION_CHECKLIST) |
| `89358dc` | 2026-12-06 | fix(ui): launch logo flies to the header corner (was always fading), then its square fades to the status colour | on device: SwiftUI layout / motion, judged by eye (VALIDATION_CHECKLIST) |
| `0071bd3` | 2026-12-06 | fix(ios): build the status-light bytes step by step (type-check timeout in CI) | CI build (compile fix) |
| `0b4a8ad` | 2026-12-04 | fix(board): searching flash starts at once; boot: slow 3 s rainbow on the whole logo and wordmark | on device: LED / panel timing on the board |
| `3732972` | 2026-12-04 | fix(ui): add the missing Now screen pieces (banner, status line, chips, brightness sheet, empty cover) | on device: SwiftUI layout / motion, judged by eye (VALIDATION_CHECKLIST) |
| `89a26fb` | 2026-12-03 | fix(stats): KB/s over the real on-air time, not the board's draw too | FixedBugRegressionTests.testSpeedIsOverAirTimeOnly |
| `a2efdc1` | 2026-12-03 | fix(firmware): album-colour light shows the new song's colour right after the green | on device: LED / panel timing on the board |
| `f73a8c7` | 2026-12-03 | fix(app): cover no longer flashes an older song on quick skips | on device: SwiftUI layout / motion, judged by eye (VALIDATION_CHECKLIST) |
| `75ca29b` | 2026-11-23 | fix: even green pulse, scaled nerd text, disconnect on app close | on device: SwiftUI layout / motion, judged by eye (VALIDATION_CHECKLIST) |
| `ef3de2c` | 2026-11-23 | fix: app picks every transition; swap cards; Keyring cover moves; LED cap | FixedBugRegressionTests.testMaskHasExactlyTheSwitchedOnTransitions (transition part) |
| `a7b4a09` | 2026-11-23 | fix(ios): honour switched-off transitions, fade dark mode, multi-add photos | FixedBugRegressionTests.testMaskHasExactlyTheSwitchedOnTransitions (switched-off part) |
| `842ff4a` | 2026-11-23 | fix(lights): loading-colour pulse = cover coming, short green pulse = confirmed | on device: SwiftUI layout / motion, judged by eye (VALIDATION_CHECKLIST) |
| `4c60e98` | 2026-11-23 | fix(lights): consumer green pulses while drawing, lingers 0.8 s after | on device: LED / panel timing on the board |
| `3865ae0` | 2026-11-23 | fix(lights): cached covers go straight to green (consumer) | on device: SwiftUI layout / motion, judged by eye (VALIDATION_CHECKLIST) |
| `c52131c` | 2026-11-23 | fix(lights): consumer green for exactly the transition | on device: LED / panel timing on the board |
| `9286984` | 2026-11-23 | fix: flash only for saved-ahead covers; LED and app line change on the same BLE message | on device: SwiftUI layout / motion, judged by eye (VALIDATION_CHECKLIST) |
| `e0e3e77` | 2026-11-22 | fix(ios): rest of the ponytail audit (findings 3-12) | on device: behaviour across app + board (no pure function to pin) |
| `d464dc2` | 2026-11-22 | fix(ios): stop token refresh retry loop, keep prefetch off photo uploads | on device: Bluetooth / Spotify timing (race-sensitive list in CLAUDE.md); needs the phone and the box |
| `be92d58` | 2026-11-22 | fix: white waiting screen after a disconnect; "cache" for any album already on the card | on device: SwiftUI layout / motion, judged by eye (VALIDATION_CHECKLIST) |
| `3eb8d53` | 2026-11-22 | fix(app): separate nerd / normal layouts; mark an album as seen at DRAWN | on device: SwiftUI layout / motion, judged by eye (VALIDATION_CHECKLIST) |
| `e676c38` | 2026-11-22 | fix(app): "new" is per album: a later song from an album already shown is "cache" | on device: behaviour across app + board (no pure function to pin) |
| `9cf756c` | 2026-11-22 | fix(app): "new" + orange LED for a song's first play, "cache" + blue after that | on device: LED / panel timing on the board |
| `b1003d2` | 2026-11-22 | fix(app): nerd mode live details sit under the small cover (collapse, don't remove) | on device: SwiftUI layout / motion, judged by eye (VALIDATION_CHECKLIST) |
| `cf83bc8` | 2026-11-22 | fix(app): "new" only for fresh or prefetched-but-unshown songs; tighter nerd spacing | on device: SwiftUI layout / motion, judged by eye (VALIDATION_CHECKLIST) |
| `89d557f` | 2026-11-22 | fix(app): nerd mode live details start right under the progress line | on device: SwiftUI layout / motion, judged by eye (VALIDATION_CHECKLIST) |
| `3aa2083` | 2026-11-22 | fix: "All off" in the transition picker means no transition, not all of them | FixedBugRegressionTests.testAllOffMeansNoTransition |
| `b8f6d33` | 2026-11-22 | fix(fw): don't cover the first song with "Play some music" after boot | on device: SwiftUI layout / motion, judged by eye (VALIDATION_CHECKLIST) |
| `82eb1d3` | 2026-11-22 | fix(fw): status LED reacts at once; cap 47%; backlight boots at 180 | on device: LED / panel timing on the board |
| `59d5742` | 2026-11-21 | fix(fw): fast boot — scan cache dir by name, white startup screen, BLE before greeting | on device: SwiftUI layout / motion, judged by eye (VALIDATION_CHECKLIST) |
| `92e97fd` | 2026-11-20 | fix(app): fill the whole screen (add UILaunchScreen) | on device: SwiftUI layout / motion, judged by eye (VALIDATION_CHECKLIST) |
| `465b5d4` | 2026-11-20 | fix(app): preview swaps to the new cover only when the keychain does | on device: SwiftUI layout / motion, judged by eye (VALIDATION_CHECKLIST) |
| `5132dde` | 2026-11-20 | fix(app): typed send stage so failed sends don't leave the preview stuck | on device: SwiftUI layout / motion, judged by eye (VALIDATION_CHECKLIST) |
| `7046add` | 2026-11-20 | fix: show new songs only when whole; drop stale Spotify answers by timestamp | on device: Bluetooth / Spotify timing (race-sensitive list in CLAUDE.md); needs the phone and the box |
| `fcdfcd3` | 2026-11-20 | fix: keep background transfers alive; no duplicate resend after drawing | on device: Bluetooth / Spotify timing (race-sensitive list in CLAUDE.md); needs the phone and the box |
| `3a3f2b6` | 2026-11-20 | fix: stop stale polls redrawing old art; no half frames on fast skips | on device: Bluetooth / Spotify timing (race-sensitive list in CLAUDE.md); needs the phone and the box |
| `e23e7ca` | 2026-11-19 | fix(fw): keep backlight off until the panel is cleared at boot | on device: LED / panel timing on the board |
| `d2e8c98` | 2026-11-19 | fix(app): stop in-app skips from re-sending the old song; 1 s heartbeat | on device: Bluetooth / Spotify timing (race-sensitive list in CLAUDE.md); needs the phone and the box |
| `cccfe45` | 2026-11-19 | fix(app): make Spotify token refresh single-flight | on device: LED / panel timing on the board |
| `ac3633d` | 2026-11-19 | fix(app): never send a cache check while the board owes a reply | on device: Bluetooth / Spotify timing (race-sensitive list in CLAUDE.md); needs the phone and the box |
| `e11a890` | 2026-11-19 | fix(fw): save finished frame before cache check; clear panel at boot | on device: Bluetooth / Spotify timing (race-sensitive list in CLAUDE.md); needs the phone and the box |
| `96ec521` | 2026-11-19 | fix: brightness LEDC channel and unset-brightness default | on device: LED / panel timing on the board |
| `0b9e3a9` | 2026-09-14 | Fix iOS/ESP32 BLE mismatches, HIG accessibility fixes, add cloud build | on device: firmware behaviour on the board |
| `db25bfa` | 2026-04-15 | fix: stabilize display sync flow and capture project status | on device: behaviour across app + board (no pure function to pin) |
| `3a5feee` | 2026-04-15 | fix: harden artwork fallback and disconnect recovery flow | on device: SwiftUI layout / motion, judged by eye (VALIDATION_CHECKLIST) |
| `16941d4` | 2026-04-15 | fix: harden firmware cache path and ownership boundaries | on device: firmware behaviour on the board |
| `0e38668` | 2026-04-14 | fix transfer status flow and refresh roadmap docs | on device: behaviour across app + board (no pure function to pin) |
| `7caebb8` | 2026-04-13 | fix: make track sync faster and self-healing after reconnects | on device: Bluetooth / Spotify timing (race-sensitive list in CLAUDE.md); needs the phone and the box |
| `0d6f2f0` | 2026-04-13 | fix: improve display quality and automatic recovery behavior | on device: SwiftUI layout / motion, judged by eye (VALIDATION_CHECKLIST) |
| `cd53610` | 2026-04-13 | fix: resolve BLEManager clamp build issue and restore disconnect waiting screen | CI build (compile fix) |
| `02ab5b7` | 2026-04-12 | Fix Swift rasterize/CACHE_COUNT handling; doc and platformio comments | on device: rasterize output and CACHE_COUNT reply from the board |
| `7b67fea` | 2026-04-12 | fix(esp32): defer SUCCESS until after image processing (buffer race) | on device: Bluetooth / Spotify timing (race-sensitive list in CLAUDE.md); needs the phone and the box |
| `2dbc939` | 2026-04-12 | fix: Swift BLE/cache UX + poll guard; ESP32 reset lastDrawnBytes on new image | on device: Bluetooth / Spotify timing (race-sensitive list in CLAUDE.md); needs the phone and the box |
| `0fd7f32` | 2026-04-11 | fix: correct BLE write-no-response constant to PROPERTY_WRITE_NR | firmware build (CI `firmware`) |
| `52c1720` | 2026-04-11 | fix: repair duplicate barn-doors transition, implement zoom-blocks, add Swift backlog | tools/txbench compare.py: fails on new duplicate transitions (CI `transitions`) |
