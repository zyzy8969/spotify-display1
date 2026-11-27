# Flexchain — what to work on next

**Author:** zyan  ·  **Date created:** 2026-11-26

A list to follow from today's devkit keychain to a real product. Work top to bottom; each phase ends with a
**gate**, a check that tells you you're ready for the next one. No dates: this fits around school.
Selling and growth come last, on purpose (owner's call, 2026-11-26).

## Phase 0 — Make today's keychain solid (now)
Cheap things that pay off later.
- [ ] Fit the new screen when it arrives; retire the 2 broken ones.
- [ ] Attach the side button; give it one action in firmware (skip track / photo / brightness).
- [ ] Finish the case so it holds everything without tape.
- [ ] Run the GIF checks in `docs/VALIDATION_CHECKLIST.md` on the device (BLE 1.26 is still untested).
- [ ] Measure battery life: full charge, normal use, note the hours. (Today's cell is 200 mAh.)
- [ ] Measure BLE transfer time (StatsView log) so you have a baseline before the bigger screen.
- [ ] Merge the finished feature branches into `main` through a pull request, so one branch is the truth.
- [ ] Every time a friend tries it, write 3 lines: what they said first, what they liked, Spotify or Apple Music.

**Gate:** the keychain works all day in your pocket without you fixing it.

## Phase 1 — Prove the new screen before designing around it
- [ ] Order the OSPTEK 2.0" AMOLED demo kit ($20.80).
- [ ] Get it drawing a cover from an ESP32-S3 (Espressif's `esp_lcd_co5300` driver, QSPI).
- [ ] Look at it outdoors in sun (600 nits) and check that it reads well.
- [ ] Decide how covers reach a 460x460 screen. A full frame is 423 KB vs 115 KB today, so about 3.7x
      longer over Bluetooth. Options: send 240x240 and scale up on the keychain, send full size compressed,
      or a mix. This changes the BLE protocol, so it's a deliberate decision, not a side effect.
- [ ] Note the panel's exact FPC connector (copy the one on the demo kit's board).
- [ ] Only if the Phase 0 baseline says Bluetooth is the bottleneck: benchmark an L2CAP channel against
      today's GATT writes on your iPhone. Needs a switch from the Arduino BLE library to NimBLE (or ESP-IDF)
      and is a BLE protocol change. Keep GATT as the fallback.

**Gate:** a cover shows on the AMOLED, looks good, and you know how covers will be sent to it.

## Phase 2 — PCB v1
- [ ] Review the schematic (rev 0.1, `hardware/pcb/`) and close the open items: FPC connector part,
      which side-button pads switch, keyring loop position.
- [ ] Lay out the board in KiCad; run DRC; check the 3D model against the case (~42x43 mm, ~13.5 mm deep).
- [ ] Apply to the PCBWay Future Innovators Program. Get a turnkey quote for 5 boards, and ask for 100 and
      500 too (for the business case later). Sponsored boards stay demo units.
- [ ] Assemble and bring up step by step: power and switch → charging with the switch off → 3.3 V rail →
      fuel gauge → SD NAND → screen → Bluetooth.
- [ ] Port the firmware to the new pins and screen; update `docs/BLE_PROTOCOL.md` and the app to match.
- [ ] Print a case for the new board.

**Gate:** PCB v1 shows covers from the app, charges, and reports battery %.

## Phase 3 — Close to final
- [ ] Carry it every day for 2 weeks. Log battery life, drops, heat, anything that breaks.
- [ ] Fix what you learned in a PCB v1.1 (if needed).
- [ ] Decide storage size (512 MB vs 2 GB) against the cost: the 2 GB chip is ~$39 on its own.
- [ ] Music sources:
  - [ ] Read Spotify's Developer Terms for a device you'd sell.
  - [ ] Keep the Spotify sign-in as a connector (5 users per Client ID, Premium, until extended access).
  - [ ] iPhone: add Apple Music now-playing (iOS lets apps read only the Music app).
  - [ ] Android: an Android app could read any player's song and cover (notification access).
- [ ] First-run setup a stranger can do alone: pair, connect music, see a cover.
- [ ] Join the Apple Developer Program ($99/yr) and ship the app through TestFlight.
- [ ] Name: check "Flexchain" is free to use; plan to drop "Spotify" from the Bluetooth name and the app.

**Gate:** someone who has never seen the code sets it up from scratch and wears it for a week.

## Phase 4 — Then grow and sell
The details are already in the dossier ([14](14-release-plan.md), [16](16-launch-plan.md)); start them only after the Phase 3 gate.
- [ ] Build-in-public videos (TikTok / Instagram) and a waitlist page.
- [ ] Real unit cost from the 100/500-unit quote; set the price.
- [ ] Rules for selling electronics with a lithium battery (radio/EMC testing, battery shipping rules): get advice before taking money.
- [ ] Refundable pre-orders, then the first production run.

## Always, in the background
- Small steps; after each, test on the device (`docs/VALIDATION_CHECKLIST.md`).
- Keep friend feedback notes (Phase 0). By Phase 4 they are your evidence.
