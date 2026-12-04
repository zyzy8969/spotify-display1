# the box — Functional requirements (v1 product)

Draft 1, 2026-12-02. Product name: **the box** (owner, 2026-12-02; formerly Flexchain). The next level down from the [MRD](11-requirements.md) and [PRD](13-prd.md): those say which
problems matter, this says what the product must *do*, with numbers that can be tested. The "PRD" column links each
line back to the PRD requirement it serves.

Written **before** the product PCB is chosen, on purpose: every board option (plan B STM32 + nRF54L15, SiFli, ESP32
variants) gets checked against this list, not the other way round. Nothing here names a chip.

How to read it:

- **Must** = v1 doesn't ship without it. **Should** = planned for v1, can slip. **Could** = later.
- Numbers marked **(proposed)** are suggestions, not yet agreed by the owner. Change them freely.
- **Check now** = can be proven on today's ESP32-S3 dev board, so the behaviour is right before any PCB money is spent.

## 1. The product in one paragraph

the box is a small square keychain that shows the album art of whatever is playing on your phone, changes within about a
second of a new song, and also shows your own photos and GIFs. It hangs on keys or a bag and has a magnetic back
so it also sticks to a fridge, a locker or any steel surface. It retails for **$40-60, aiming at $50** (owner,
2026-12-02).

## 2. Price and cost

| ID | Requirement | Priority |
|---|---|---|
| C1 | Retail price $40-60, target **$50**. | Must |
| C2 | All-in cost per unit (parts, board, assembly, case, magnets, battery, box) at 1,000 units: **≤ $20, ceiling $24**, i.e. roughly a third to two-fifths of the price (same rule as the README's price notes). | Must |
| C3 | One-off costs (moulds, FCC/CE testing, Bluetooth SIG listing ~$12,000) tracked separately and paid back over the first production run. | Must |

**Conflict to resolve first:** the latest plan B estimate (`docs/PRODUCT_REDESIGN_NOTES.md`) is **~$55-73 per
unit**, about 3x C2. At $50 retail the board, screen and radio must get much cheaper, or the price goes up. Read
every section below with this in mind; it is the main filter for choosing the board.

## 3. Showing music (core)

| ID | Requirement | PRD | Priority | Check now |
|---|---|---|---|---|
| F1 | Shows the album art of the song playing on the paired phone, full screen. | 4 | Must | Yes |
| F2 | Notices a song change on its own; the user never taps anything. | 4 | Must | Yes |
| F3 | Keeps working while the phone app is in the background or the phone is locked. | 4 | Must | Yes |
| F4 | Works with Spotify. | 4 | Must | Yes |
| F5 | Works with any music app on iPhone (Apple Music, YouTube Music...) via Apple's now-playing service (AMS). | 5 | Should | Yes (N5 in redesign notes) |
| F6 | Never shows a half-drawn, torn or wrong-song cover. | 6 | Must | Yes |
| F7 | Pausing music leaves the last cover up (until the screen timeout, P4). | 4 | Should | Yes |

## 4. Speed (the main thing to improve)

**Time to art** = from the moment the phone learns the song changed to the moment the new cover is fully on the
screen, **not counting** the transition animation (a style choice, timed separately).

| ID | Requirement | PRD | Priority | Check now |
|---|---|---|---|---|
| S1 | Cover already on the keychain (seen before or sent ahead): time to art **≤ 0.3 s** (proposed). | 6 | Must | Yes |
| S2 | Cover never seen before: time to art **≤ 1.5 s** typical, **≤ 3 s** worst case (proposed). | 6 | Must | Yes, measure first |
| S3 | The next 5 songs in the queue are sent ahead, so most skips are S1, not S2. | 6 | Should | Yes (built) |
| S4 | Rapid skipping (5 skips in 3 s) always ends on the right cover. | 6 | Must | Yes |
| S5 | When phone and keychain drift apart and come back, it reconnects by itself within **10 s** (proposed) and shows the current song. | 4 | Must | Yes |
| S6 | Transitions can be switched off for the fastest feel. | 6 | Should | Yes |

**Before changing anything:** measure today's numbers on the dev board (StatsView transfer log: time to art
cached and uncached, KB/s). Transfers feel slow, but nobody has measured them yet.

## 5. Bluetooth and protocol

The protocol may be redesigned for the product; it does not have to stay compatible with today's dev board.
(Any change still follows CLAUDE.md: ask first, update `docs/BLE_PROTOCOL.md`, keep app and firmware in sync.)

| ID | Requirement | Priority | Check now |
|---|---|---|---|
| B1 | Bluetooth LE to the phone; no Wi-Fi, no server of our own. | Must | Yes |
| B2 | Only the owner's paired phone can send pictures (bonded, encrypted). | Must | Yes (N3) |
| B3 | Every reply carries the ID of the request it answers (ends the "late reply matched to the wrong song" bug). | Must | Yes (N1) |
| B4 | Images sent compressed (JPEG or similar), not raw pixels. | Must | Partly (DEFLATE today) |
| B5 | Firmware updates from the phone app; a failed update rolls back and never bricks the keychain. | Must | Yes (N4) |
| B6 | Protocol carries a version and a capability list so old apps and new firmware still talk. | Must | Partly built |

## 6. Screen

| ID | Requirement | PRD | Priority |
|---|---|---|---|
| D1 | Square, about **1.6 inch** (small). At least 240x240; 320x320 preferred. | 7 | Must |
| D2 | Readable indoors and in shade outdoors (≥ 300 nits, proposed). Direct sunlight not required. | 7 | Should |
| D3 | Brightness set from the app, at least 5 levels. | 7 | Must |
| D4 | Colours look like the album art (no obvious banding or colour cast). | 7 | Must |
| D5 | No touch screen in v1; the button covers control. | — | Decided |

## 7. Pictures and storage

| ID | Requirement | PRD | Priority | Check now |
|---|---|---|---|---|
| M1 | Stores at least **2,000 covers** (proposed) and keeps them when switched off. | 6 | Must | Yes |
| M2 | When full, the least recently shown covers are dropped automatically. | 6 | Must | Yes |
| M3 | Shows the user's own photos, sent from the app. | 9 | Must | Yes (built) |
| M4 | Plays short GIFs (GIPHY or a clip from a video). | 9 | Should | Yes (built) |
| M5 | Storage can be cleared from the app. | — | Should | Yes (built) |

## 8. Controls and status

| ID | Requirement | Priority |
|---|---|---|
| K1 | One side button: press to turn on, long press to turn off. | Must |
| K2 | Short press does an action picked in the app (next song / photo / brightness / screen on-off). | Should |
| K3 | Status light shows connected, sending, done and error. | Should |
| K4 | Battery % in the app; low-battery warning on the keychain. | Must |

## 9. Power and battery

| ID | Requirement | PRD | Priority |
|---|---|---|---|
| P1 | Charges over USB-C, full in **≤ 2 h** (proposed). | 8 | Must |
| P2 | A full day on one charge: **≥ 12 h** with the screen on and songs changing (proposed). | 8 | Must |
| P3 | **≥ 7 days** standby with the screen off but still connected, waking on a new song or the button (proposed). | 8 | Should |
| P4 | Screen turns off after a timeout set in the app (default 5 min without a song change, proposed); wakes on a new song or the button. | 8 | Must |
| P5 | "Off" is really off (ship mode): months in a drawer without going flat. | 8 | Must |
| P6 | Safe charging: battery protection, no charging outside 0-45 °C. | — | Must |

Screen-on on the 1.63" AMOLED is about 25 mA, so ~16 h on 400 mAh (estimate, see redesign notes). Whether the
screen must stay on all day decides battery size, thickness and part of the cost — **decided 2026-12-02: timeout** (P4), not always on, so the battery can stay small and the case thin.

## 10. Physical

| ID | Requirement | PRD | Priority |
|---|---|---|---|
| H1 | Square body, about **42 x 42 mm** or smaller (proposed, from the plan B case). | 7 | Must |
| H2 | Thickness **≤ 10 mm** (proposed; thinner than today's dev-board build). | 7 | Must |
| H3 | Weight **≤ 30 g** (proposed), so it doesn't drag a keyring. | 7 | Should |
| H4 | **Key-ring** loop strong enough to hang keys from (proposed: survives a 2 kg pull). | 7 | Must |
| H5 | **Magnetic back** holds it flat on a steel surface (fridge, locker, lamp) without sliding down. | 7 | Must |
| H6 | The magnet doesn't spoil Bluetooth range (cut-out or spacing at the antenna). | — | Must |
| H7 | Safe in a pocket next to bank cards and a phone (proposed: test against a mag-stripe card and an iPhone compass). | — | Should |
| H8 | Survives a 1 m drop onto concrete with the screen still working (proposed). | 7 | Should |
| H9 | Cover glass over the screen. | 7 | Must |
| H10 | Splash resistant (rain on a bag), not waterproof. | — | Could |

## 11. Phone app

| ID | Requirement | PRD | Priority |
|---|---|---|---|
| A1 | iPhone app: pair, connect music, pick photos/GIFs, settings, battery %, firmware update. | 1 | Must |
| A2 | First-time setup alone in under 2 minutes, no technical words. | 1 | Must |
| A3 | Installable without sideloading (TestFlight or App Store). | 3 | Must |
| A4 | Android app. | — | Could |
| A5 | Two keychains nearby compare music (peer-to-peer). | — | Could |

## 12. Legal and selling

| ID | Requirement | PRD | Priority |
|---|---|---|---|
| L1 | FCC (US) and CE (EU) through a pre-certified radio module. | — | Must |
| L2 | Bluetooth SIG listing. | — | Must |
| L3 | Each buyer can connect their music: Spotify extended access, or detection that doesn't need it (F5). | 2 | Must |
| L4 | Battery meets shipping rules (UN38.3, from the battery supplier). | — | Must |
| L5 | GIPHY production key and terms followed (no stored GIFs). | — | Must |

## 13. Not in v1

Touch screen, Wi-Fi, speaker, vibration, motion sensor, waterproofing, Android, peer-to-peer.

## 14. Order of work

1. Owner reviews this list: change the (proposed) numbers, answer the open questions.
2. Measure today's speed on the dev board (S1, S2) for a baseline.
3. Do the **Check now** items on the dev board: N2 watchdog, N1 request IDs, N3 pairing, N5 AMS, N4 updates, speed work.
4. Score each board option (plan B, SiFli, ESP32) against sections 2, 6, 9 and 10; the cheapest that passes wins.
5. Only then: the product PCB.

## Open questions for the owner

1. ~~Screen on all the time, or off after a timeout?~~ **Timeout** (owner, 2026-12-02).
2. What is the magnetic back mainly for: fridge/desk display, car dash, or clipping to a bag? (Car use needs a
   stronger magnet and a heat requirement.)
3. Is $50 firm, or is $60-70 acceptable if the cost target (C2) can't be met?
4. iPhone only for v1, confirmed?

## Change tracking

| Version | Date | Changes |
|---|---|---|
| 0.1 | 2026-12-02 | First draft from the owner's brief: $40-60 (ideal $50), magnetic back, key ring, faster transfers, protocol open to change, small screen, before the PCB |
