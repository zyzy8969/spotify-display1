# Release audit (2026-12-11, branch feat/release-gate)

Goal: the box and the app are ready for strangers to own. Every area ends **PASS** (with the evidence) or **BLOCKER**
(what is missing and who decides). Found by a whole-repo read (firmware, transition core, app, tools, CI), split
into four areas, each finding checked against the code before it was listed. Nothing here is verified on hardware
until the device checks at the end pass.

| # | Area | Result |
|---|---|---|
| 1 | Bluetooth pairing and access | PASS after fixes, 2 BLOCKERS (owner recovery, pairing attempts) |
| 2 | Firmware: Bluetooth input handling | PASS after fixes; BLOCKER: no host fuzzer for the firmware parsers yet |
| 3 | Firmware update | Signed + anti-downgrade (BLE 1.44); BLOCKER until the `FW_SIGNING_KEY` secret is set |
| 4 | SD cache robustness | PASS after fixes (device checks pending) |
| 5 | Cache speed | Built; numbers pending from the box (`cachebench`) |
| 6 | App sign-in and secrets on the phone | PASS after fixes |
| 7 | App privacy / App Store | PASS (manifest); BLOCKERS: privacy policy, App Privacy answers |
| 8 | Secrets in the repo | PASS (whole history scanned) |
| 9 | Supply chain and CI | PASS after fixes; owner decision on the GIPHY key in public artifacts |
| 10 | Hardware (dev board) | Device checks pending; custom PCB parked |

## 1. Bluetooth pairing and access
- PASS: every writable characteristic needs an encrypted, authenticated link (`WRITE_ENC | WRITE_AUTHEN`); only the
  first phone to pair with the 6-digit code on the screen becomes the owner; other bonds are deleted.
- FIXED: legacy pairing was allowed (an attacker could force it and brute-force the code from a sniffed pairing).
  Now LE Secure Connections only (`ble_hs_cfg.sm_sc_only = 1`). Every iPhone since iOS 8 uses it.
- FIXED: anyone nearby could open the L2CAP image channel (the library accepts all by default) and take the only slot.
  Now only the paired owner's connection may open it, and data from any other connection is dropped.
- BLOCKER (owner): **no way back if the owner's phone is lost or reset.** The code is only drawn while the box has no
  owner, so a new phone can never pair; only a USB reflash recovers it. Needs a physical action, e.g. hold the dev
  board's BOOT button 5 s to forget the owner and show a code (a pin/hardware use: needs your OK).
- BLOCKER (small): no limit on failed pairing attempts (1 in a million per try, unlimited tries). Fix with the item
  above: pairing only while the button window is open.
- Note: the Message characteristic (notify only) can be subscribed to without pairing, so status lines such as
  `CAPS:` leak to a nearby phone. No private data goes there; song names do not.

## 2. Firmware: Bluetooth input handling
- FIXED (memory corruption): a second firmware-update start after the box had taken the first changed the size from
  the Bluetooth task while the buffer kept the old size, so the following pieces could be copied past its end, and
  loop() could free the buffer under a copy. The start now only records a request; loop() swaps buffer and size
  together under a lock that each piece copy also holds.
- FIXED: a firmware start could free the GIF store while a GIF was arriving into it (crash).
- FIXED: image chunks are now checked against the real size of the buffer they land in, with the shared state read
  once, so a transfer reset by loop() mid-callback can no longer overflow `rxBuffer`; a zero size no longer divides.
- PASS by reading: L2CAP record framing, header parsers, words/song-text offsets, settings writes, cache key length.
- BLOCKER: the firmware's parsers have no host fuzzer. They live inside the 5,000-line `main.cpp` with its globals;
  fuzzing them means moving the receive state machine into its own file (like the transition core). The app's
  readers of the box's messages are fuzzed (`BoardMessageFuzzTests`).

## 3. Firmware update
- PASS: a power cut mid-update keeps the old firmware: pieces go to the spare slot, and the boot slot changes only
  in `Update.end()`. Three crash resets in a row go back to the other slot.
- BUILT (owner chose option a, 2026-12-11, BLE_PROTOCOL 1.44): updates must carry an ECDSA P-256 signature from the
  owner's key over the image's SHA-256, build number and size; the box hashes the image while writing it and checks
  the signature before the boot slot changes, and refuses a lower build number. `tools/fw_sign.py` signs (CI step,
  secret `FW_SIGNING_KEY`) and `tools/test_fw_sign.py` checks it in CI (good signatures pass; a changed image, build
  or signature fails). Still open: the secret must be set, and USB flashing stays possible (that needs option b).
- Was: **the update is not signed.** The MD5 comes in the same message as the image, so it only proves
  the bytes arrived. A compromised phone, or a fake app on the owner's phone, can flash anything, including older
  versions. Two options:
  a) Signed image check, no eFuses: CI signs `firmware.bin` (Ed25519, private key as a repo secret), the app sends
     the signature with the update, the box checks it with a public key built in before switching slots, and refuses
     a lower build number. Changes the update messages: needs a `BLE_PROTOCOL.md` bump and your OK.
  b) ESP32-S3 Secure Boot v2 (+ flash encryption): also blocks USB flashing of unsigned code. Burns eFuses for good
     and changes the bootloader/partition setup: needs your OK, and a recovery plan for your dev boards.

## 4. SD cache robustness
- FIXED: a failed or damaged read left garbage in `imageBuffer` (read by the words band and the next transition).
  Now read into scratch with the CRC computed as it lands, and only a cover that checks reaches `imageBuffer`.
- FIXED: a cover file missing on the card stayed in the index, so every later lookup said "hit", failed, and cost a
  transfer. It now leaves the index.
- FIXED: no card at boot halted the board for good (Bluetooth never started, so even an update could not reach it).
  It now says so for 4 s and runs without a cache (every cover sent whole; recent ones still from RAM).
- FIXED: files without a CRC trailer are refused (this firmware never writes them into `/cache/XY`).
- Open (should fix): a power cut in the middle of a rename could, in a narrow window, let one cover's file pass for
  another's. Fold the key into the CRC in a new file version. Card removed at runtime: needs a restart.
- Open (should fix): loading a saved GIF from the card reads up to 4.5 MiB and checks it in one go inside loop().

## 5. Cache speed
- Before (estimated by reading, 25 MHz SD): open 3-10 ms + 115 KB read 50-70 ms + bitwise CRC ~19 ms = 75-100 ms.
- Now:
  - CRC is table-driven (same values, existing files still check), computed while the cover is read in 16 KB pieces.
  - Up to 31 recent covers (every one drawn, saved ahead or loaded) are kept in the unused top of the 4.5 MiB GIF
    store. A hit on one is two PSRAM copies plus a CRC and never touches the card.
  - Safety rules: slots sit above 1 MiB and above any GIF bytes, nothing is written while a GIF arrives, and every
    RAM hit is CRC-checked before use.
- Proof: serial `cachebench` prints card vs RAM load times and the card's raw read speed (the floor for a cold hit).
  **The before/after table needs your box** (see device checks).
- Not done: a faster SD clock (40 MHz is untested on these pins; many cards refuse it in SPI mode) and 4-bit SDMMC
  (a pin change).

## 6. App sign-in and secrets on the phone
- PASS: PKCE with S256 and a SecRandom verifier, no client secret, the refresh token only in the Keychain
  (`AfterFirstUnlockThisDeviceOnly`), the access token only in memory, no `print`/`NSLog`/`os_log` in the app.
- FIXED: the sign-in sent no OAuth `state`; it now sends a random one and refuses a redirect without it.
- FIXED: the Keychain save deleted the old token, then ignored whether the new one was stored (e.g. phone locked), so
  the sign-in could vanish. It now updates in place and reports failure.
- PASS by reading: board messages are copied before use; the app's parsers are fuzzed; the remaining force unwraps
  are on constant URLs.
- Open (should fix): downloads (covers, GIPHY, queue) have no size limit. The hosts are Spotify's and GIPHY's CDNs
  over HTTPS, so the risk is a huge body from a compromised CDN (memory). Cap at 10 MB.
- Open: the custom URL scheme `spotifydisplay://` is registered in Info.plist although the sign-in sheet does not
  need it; another app could register it too (PKCE + state make a stolen code useless).

## 7. App privacy / App Store
- FIXED: Apple's privacy manifest was missing (uploads are rejected without it). Added `PrivacyInfo.xcprivacy`: no
  tracking, nothing collected by the app's maker, UserDefaults reason CA92.1. Bundled by `gen_xcodeproj.py`.
- BLOCKER (owner): a privacy policy URL, and the App Privacy answers in App Store Connect. GIF search text goes to
  GIPHY, and covers and song names are kept on the phone (history up to 2,000 entries).
- Open (should fix): sign-out does not delete the kept song history and thumbnails (`ShownCovers`).
- Open (owner): the built-in GIPHY key is a beta key (100 calls an hour shared by every user): get a production key.

## 8. Secrets in the repo
- PASS: all 1,960 text files reachable from all 58 refs scanned (Spotify, GIPHY, generic keys, AWS, private keys,
  GitHub tokens, `.env` files, Wi-Fi): no credential ever committed. `Info.plist` keys are empty in every commit;
  the GIPHY key comes only from the CI secret.

## 9. Supply chain and CI
- PASS: PlatformIO platform and libraries pinned to exact versions; no Swift package dependencies.
- FIXED: every Action pinned to a full commit SHA; the workflow token is read-only; PlatformIO pinned (6.2.0).
- Owner decision: the repo is public and every push's `.ipa` artifact (kept 14 days) contains the GIPHY key, so any
  GitHub user can download it. Options: embed the key only on `main`/manual runs, shorten retention, or make the
  repo private. Rotate the key either way.
- Open (low): `python/requirements.txt` is unpinned (archived tools, not shipped). `.github/hooks/impeccable.json`
  runs a design tool after Copilot edits that can download a binary (checksum-checked); remove it if unused.

## 10. Hardware (dev board)
- Device checks below. The custom PCB is parked (2026-12-08); for it, list: a user button (pairing / reset),
  battery fuel gauge and brown-out threshold, SD card detect pin (for remount), 4-bit SDMMC wiring (faster cache),
  and an ESD-protected USB port.

## Device checks (do these on the box)
1. Flash this branch. Pair the phone as usual: it must still pair and connect (Secure Connections only now).
2. Serial monitor (921600), type `cachebench`: send me every `CB` line and the summary. Play 20 songs you have
   played before and send the app's Live log `Box: look / load` lines, so we have the cache table.
3. Skip quickly through 20 songs, some new, some cached: every cover right, no garbage band, no crash.
4. Send a GIF, then skip mid-send: the GIF and covers still fine.
5. Start a firmware update from the app, then start it again at once: it finishes or fails cleanly, no reboot.
6. Pull USB/battery halfway through a firmware update: the old firmware must boot.
7. Boot without the SD card: the no-card screen for 4 s, then it connects; covers still show (sent whole).
8. Pull the SD card while a cover is being saved, put it back, restart: the box boots, damaged files are refused.
9. Run the battery low (or a bench supply down to the brown-out level): it resets cleanly, no corrupt cache.
10. App: sign out and sign in again; force-quit and reopen: still signed in.
11. Signed updates (needs the `FW_SIGNING_KEY` secret set and a new app build): flash this branch by USB first, then
    update from the app: it installs. An app build without the signature says it can't update. Downgrades refused.
