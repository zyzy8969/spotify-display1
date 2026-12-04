# Custom PCB (V2 board): plan

Status: **schematic first draft (rev 0.1), not reviewed; no PCB layout yet.** Replaces the Waveshare ESP32-S3-LCD-1.3 devkit with a board
built around a 2.0" square AMOLED. Requirements are the owner's answers from 2026-11-25.

## Prototype vs ideal (owner, 2026-11-25)

One board design serves both. The prototype saves money where it does not change the electronics.

| | **Prototype (first build)** | **Ideal / product** |
|---|---|---|
| Storage | **v1: 512 MB** SD NAND, CSNP4GCR01-AMW (C2691596), 6 x 8 mm; **v2: 2 GB** MKDV16GCL-STP (C19192127), 6.6 x 8 mm, same board | 2 GB SD NAND (v2), or the microSD-socket board |
| Case | **3D-printed plastic**, no magnets | **Aluminium** body (1.2 mm walls), **plastic antenna cap** across the top, **flush aluminium back with 10 hidden N52 magnets** + 0.3 mm steel shim |
| Depth | ~13.5 mm | ~14.3 mm |
| Module | ESP32-S3-WROOM-2-N32R16V (16 MB PSRAM) | Same (or WROOM-1-N16R16VA if it becomes buyable) |
| Screen, power, battery, button, LED, layout E | Same | Same |
| Peer-to-peer | Built in: the module's Bluetooth / ESP-NOW radio | Same; optional NFC tag chip for tap-to-pair |

There are three board variants (v1 512 MB, v2 2 GB, microSD socket); see **Board variants** below.

**Peer-to-peer needs no extra module.** The "music similarity score" (TODO_SWIFT.md) has two keychains
compare cached track IDs. The ESP32-S3 can do that over Bluetooth (one unit acts as a central while
still connected to its phone) or over ESP-NOW (Espressif's direct device-to-device Wi-Fi, ~tens of
metres, no router). Both are firmware work only. An NFC tag chip (~$1, e.g. NXP NTAG I2C) could be
added later for "tap two keychains to pair", but it is optional.

## Requirements

| | |
|---|---|
| Shape | Square, electronics hidden behind the screen, thinner than today's 20.6 mm |
| Screen | OSPTEK AM200Q460460LK, 2.0" square AMOLED (sunlight readability still to check on a sample) |
| Power switch | Top edge. Off = system off, but USB still charges the battery |
| Side button | Left or right edge. Action set in the app: skip track / switch to photo / brightness |
| LED | Keep the RGB status LED (blue hit, orange transfer, green done, red error) |
| Battery | Fuel gauge for an accurate % in the app |
| Storage | Lots of cached art, soldered on (no card to pop out) |
| Build | Fully assembled by PCBWay (turnkey); owner 3D-prints the case |

## Screen: OSPTEK AM200Q460460LK

From the seller's spec table and drawing ([shop page](https://shop.osptek.com/product/4f412ad8333c4e00b508911edaf62101), $20.80, in stock):

- 16.7M LTPS AMOLED, **460 x 460**, square.
- Active area 35.88 x 35.88 mm; viewing area 36.08 x 36.08 mm.
- Module 37.88 x 39.08 x 0.81 mm; with cover glass and touch 38.50 x 39.20 x 2.28 mm.
- Driver **CO5300**, **QSPI**. Espressif ships `esp_lcd_co5300`.
- **Power IC BV6802 is on the panel's flex.** We feed `VBAT` (3.3-5.5 V) and switch it with `VCI_EN`.
  No AMOLED rails to design.
- Touch: **CST820** controller over I2C (`CTP_*` pins).
- 24-pin FPC on a long tail that folds behind the panel.
- **Brightness 600 cd/m²** (OSPTEK spec table, owner-supplied 2026-11-25): fine in shade and
  indoors, readable outdoors; direct summer sun is borderline, so test with the demo kit.
- **Temperature:** operating -20 to 60 °C, storage -30 to 70 °C. A car in summer can pass 70 °C
  on the dashboard; worth a line in the product's care notes.
- **Not stated:** high-brightness mode, FPC connector part number (tail is 0.3 mm pitch).

### Panel FPC pinout (from the seller's pin table)

| Pin | Name | Connects to |
|---|---|---|
| 1 | VCI_EN | `PANEL_EN` GPIO (panel power IC enable, 1.8/3.3 V) |
| 2-5 | QSPI_SIO3..SIO0 | QSPI data |
| 6 | QSPI_CLK | QSPI clock |
| 7 | LCD_CS | QSPI CS |
| 8 | LCD_RST | GPIO |
| 9 | LCD_TE | GPIO (tearing effect: draw without tearing) |
| 10, 16, 21 | GND | GND |
| 11-12, 13, 24 | NC | - (13 is labelled `LCD_VDD 3.3V` but marked NC) |
| 14 | LCD_IOVCC | 3V3 |
| 15 | VBAT | `VSYS` (charger output), 3.3-5.5 V |
| 17 | CTP_INT | GPIO |
| 18 | CTP_RST | GPIO |
| 19 / 20 | CTP_SCL / CTP_SDA | shared I2C |
| 22 / 23 | CTP_VDD / CTP_IOVCC | 3V3 |

Panel `VBAT` needs at least 3.3 V. A LiPo runs to about 3.0 V, so the screen stops with roughly the
last 10% of charge left; the fuel gauge warns first.

## Block diagram

```
USB-C ──ESD──┬─ D+/D- ─────────────────────────────► ESP32-S3 native USB (GPIO19/20)
             └─ VBUS ─► BQ24074 charger (power path) ─► VSYS ─┬─► panel VBAT (on/off via VCI_EN)
                              │                               └─► TPS63802 buck-boost ─► 3V3
                              └─ LiPo ─ MAX17048 fuel gauge        ▲ EN = slide switch
                                                                     │
3V3 ─► ESP32-S3-WROOM-2-N32R16V module, SD NAND, panel IO + touch,
       LED (gated), fuel gauge pull-ups
```

- **Switch on the regulator's EN**, not the battery wire: off means the 3V3 rail and panel are
  dead, but plugging in USB still charges. Only a few µA flow through the switch, so a tiny one
  is fine.
- **Buck-boost, not an LDO:** keeps 3.3 V steady down to a ~3.0 V battery; an LDO browns out the
  ESP32 during radio peaks once the battery sags below about 3.5 V.

## Parts (first pass; exact JLC/LCSC numbers picked during schematic)

| Block | Part | Why |
|---|---|---|
| MCU + BLE | **ESP32-S3-WROOM-2-N32R16V** module | Pre-certified radio (saves full FCC/CE radio testing for a product). 32 MB octal flash, **16 MB** octal PSRAM (twice today). Built-in antenna at the board's top edge |
| USB | USB-C 16-pin, 2 x 5.1k CC, USBLC6-2SC6 ESD | Flash + serial over native USB; no USB-serial chip |
| Charger | **BQ24074** | Power path (runs from USB while charging), charge + power-good pins to GPIOs |
| 3V3 | **TPS63802** buck-boost | 3.3 V down to ~3.0 V battery, 2 A, ~11 µA idle, EN pin for the switch |
| Fuel gauge | **MAX17048** | Battery % over I2C, ~3 µA hibernate |
| Storage | **SD NAND** 2 GB (MKDV16GCL-STP, 6.6 x 8 mm) | Soldered; speaks the SD protocol so the cache code is unchanged |
| LED | WS2812B-2020 + P-FET on its supply | Same protocol as now; FET cuts its ~1 mA idle draw in sleep |
| Button | Side-push SMD tact **E-Switch TL3340AF160QG** (4.2 x 3.3 mm) on GPIO0, square cap printed in the case | GPIO0 doubles as boot-mode button and deep-sleep wake |
| Switch | Small SPDT slide (MSK-12C02 class), top edge | |
| Panel | **24-pin 0.3 mm** ZIF FPC connector (panel drawing: tail 7.30 mm wide) | Part to match the demo kit |
| Debug | Pads: TX, RX, EN, GPIO0, 3V3, GND | Recovery if USB is ever bricked |

### Parts already in the project library (`lib/spotify_display.*`)

Pulled from JLC/LCSC with `easyeda2kicad` (2026-11-25), so footprints match what JLC places.
KiCad's own libraries already have the WS2812B-2020 and USBLC6-2SC6.

| Part | LCSC | Footprint | Note |
|---|---|---|---|
| **ESP32-S3-WROOM-2-N32R16V** (used, BOM primary) | C42417293 | WIRELM-SMD 18 x 25.5 | 16 MB PSRAM, 32 MB flash. Stocked at DigiKey (owner checked 2026-11-25) and LCSC (307): PCBWay can buy it |
| ESP32-S3-WROOM-1-N16R16VA (BOM alternate) | not stocked | same footprint and pins | Owner's preferred part, but only sold in bulk (MOQ 3,250) so far; swap in if PCBWay can source it |
| ESP32-S3R8 bare chip + GD25Q128 + 40 MHz crystal + Molex 47948 (not used) | C2913194 / C2928891 / C5261245 / C152351 | | Bare-chip version (would need full radio certification); kept in the library |
| **GD25Q128ESIGR** 16 MB flash (used) | C2928891 | SOP-8 208 mil | Powered from VDD_SPI (3.3 V); W25Q128JVSIQ is out of stock |
| **40 MHz crystal** L327S400H11L (used) | C5261245 | 3225 | 10 pF load, ±10 ppm |
| **Molex 47948-0001** chip antenna (used) | C152351 | ANT-SMD 4 x 3.2 mm | "On-ground" type, made for PCB corners |
| ESP32-S3-WROOM-1U-N16R8 (not used) | C3013946 | WIRELM-SMD_ESP32-S3-WROOM-1U | Module + flex antenna option, kept in the library |
| ESP32-S3-WROOM-1-N16R8 (not used) | C2913202 | WIRELM-SMD_ESP32-S3-WROOM-1 | Module with PCB antenna, kept in the library |
| BQ24074RGTR charger | C54313 | QFN-16 3x3 | |
| TPS63802DLAR buck-boost | C2845237 | VSON-10 3x2 | |
| MAX17048G+T10 fuel gauge | C2682616 | TDFN-8 2x2 | |
| **MKDV16GCL-STP SD NAND, 2 GB** (v2) | C19192127 | LGA-8 6.6x8 | ~17,000 covers (1850 MB usable); -25..85 °C; ~$46, 437 in stock (2026-11-26) |
| XTSDG08GWSIGA SD NAND, 1 GB (not used) | C25836657 | WSON-8-EP 6x8 | ~$40, 66 in stock |
| **CSNP4GCR01-AMW SD NAND, 512 MB** (v1) | C2691596 | LGA-8 6x8 | 0 stock at LCSC: consign. Same pin order as MKDV16 (both datasheets checked) |
| CSNP32GCR01-BOW SD NAND, 4 GB (not used) | C5440134 | LGA-9 6.2x8 | ~$40, 552 in stock, but **0-70 °C only** and offset rows + 9th pad: needs its own land |
| **TF-06A microSD socket**, push-pull, 1.5 mm (microSD variant) | C693844 | `TF-SMD_TF-06A` | HRO (same maker as J1); -25..85 °C; 2,933 in stock; courtyard covers the card's overhang |
| TYPE-C-31-M-12 USB-C | C165948 | 16-pin SMD | |
| MSK12C02 slide switch | C431540 | through-hole tabs | JLC hand-solders through-hole parts (extra fee) |
| **TL3340AF160QG** side-push button (used) | C2886925 | 4.2 x 3.3 mm, J-lead | Side-actuated; **confirm which pads switch** (1/3 assumed) |
| TS-1088R-02526 (not used) | C455281 | 3.9 x 2.9 mm | Turned out to be top-push |
| 24-pin **0.3 mm** ZIF FPC connector | TBD | TBD | Panel drawing shows a 7.30 mm wide tail for 24 pins = 0.3 mm pitch; copy the demo kit board's connector |
| 0.47 µH inductor, 2520 | C55096246 (CKNR252012A-R47YC) candidate | not pulled yet | **Check saturation current ≥ 3 A** for the TPS63802 |
| Battery connector **JST PH 2.0** S2B-PH-SM4-TB (used) | — | KiCad built-in | Matches off-the-shelf cells (PKCELL LP503035); check polarity |

To add a part: `python -m easyeda2kicad --full --lcsc_id C123456 --output <abs path>\hardware\pcb\lib\spotify_display`,
then change the new footprint's absolute 3D-model path to `${KIPRJMOD}/lib/...`.

**Left off on purpose:** USB-serial chip and auto-reset transistors, AMS1117 or any LDO, 5 V
rail, pin headers, power LED, IMU, microSD socket (except the microSD variant), separate battery protection (use a cell with
its own protection board).

## Pin map (proposal, needs owner OK before firmware changes)

ESP32-S3-WROOM-2-N32R16V: GPIO26-37 are used inside the module by the octal flash/PSRAM.
GPIO47/48 run at 1.8 V on this module, so they are not used (I2C moved to GPIO18/GPIO3).
PSRAM; none are used. GPIO45 has a 10k pull-down (VDD_SPI = 3.3 V); 3 and 46 are left free.
GPIO numbers below are unchanged from the module plan.

| GPIO | Use | Notes |
|---|---|---|
| 0 | Side button | Boot strap: held at power-up = download mode. RTC pin, wakes deep sleep |
| 9 | QSPI D3 (SIO3) | FSPI IOMUX pins 9-14: full speed, no GPIO matrix |
| 10 | QSPI CS | |
| 11 | QSPI D0 (SIO0) | |
| 12 | QSPI CLK | |
| 13 | QSPI D1 (SIO1) | |
| 14 | QSPI D2 (SIO2) | |
| 21 | LCD_RST | |
| 8 | LCD_TE | |
| 7 | PANEL_EN (VCI_EN) | Pull-down: panel off until firmware enables it |
| 5 | CTP_INT | |
| 6 | CTP_RST | |
| 18 / 3 | I2C SDA / SCL | Touch + fuel gauge. GPIO3 is a strapping pin, ignored with default eFuses |
| 4 | Fuel gauge ALRT | Low-battery interrupt |
| 39 | SD CLK | SD NAND wired for 4-bit SDMMC; SPI mode uses CLK/CMD/D0/D3 |
| 38 | SD CMD | |
| 40 / 41 / 42 / 2 | SD D0 / D1 / D2 / D3 | |
| 15 | LED data | Same GPIO as today |
| 1 | LED power FET | |
| 16 | Charger CHG (charging) | Fixes the stubbed "charging" state |
| 17 | Charger PGOOD (USB present) | |
| 19 / 20 | USB D- / D+ | |
| 43 / 44 | UART TX / RX | Test pads only |
| 3, 18, 45, 46 | Spare | |

## Mechanical

- **Board:** 38 x 39 mm (the panel's outline), no tab; 4 layers, 0.8 mm thick.
- **Antenna (owner's choice 2026-11-25, "option 2"): WROOM-2's built-in antenna at the PCB's
  top edge, under the screen's edge.** Case stays 42 x 43 square. The antenna is left exactly as
  Espressif certified it. Like the Waveshare board in use today (its antenna is fully under its
  LCD and works), it radiates through the plastic side and top walls.
  - The case ledge holds the PCB ~1.5 mm behind the panel; no copper under the antenna end; the
    battery, magnet and keyring stay away from the antenna corner.
  - **Range must be tested.** Quick test before building: hold the AMOLED over the current
    keychain's antenna corner and check the connection at 2-5 m. Fallback: WROOM-1U-N16R8
    (8 MB PSRAM) + Taoglas FXP75 flex antenna (5.9 x 4.1 mm), same footprint and pins.
- **Status LED:** small dot on the **left edge (seen from the front), just below the side button**, seen through a
  ~2 mm window (clear insert or thin wall) in the case. Same WS2812B-2020, no firmware change.
- **Stack, front to back:** cover glass + panel 2.28 mm, gap 1.5 (antenna clearance), PCB 0.8,
  module 3.2 (tallest part), battery ~4.5 mm, back wall ~1.2 → **about 13.5 mm deep**
  (today 20.6 mm), plus a 2 mm magnet if fitted.
- **Battery:** fits a 403035 / 503035 class cell (~400-500 mAh, about 2-2.5x today's 200 mAh).
- **Case outside:** 42 x 43 x ~12.3 mm plus the keyring loop (today: 30.1 x 33.0 x 20.6 mm).
- **Layout E (owner's choice 2026-11-25):** power switch on the top edge toward the right, antenna
  behind a plastic cap on the top-left, keyring loop on the right side near the top.
  USB-C stays centred on the bottom: centred on the top it would sit within ~4 mm of the antenna.
- **Layout E is the layout for this build** (owner, 2026-11-25). Keyring loop position undecided.
- Case direction (later): aluminium body with 1.2 mm walls, plastic antenna cap across the top,
  **flush** 2 mm aluminium back plate with ten 5 x 1.5 mm N52 magnets in pockets cut from the
  inside (0.4 mm skin, nothing visible) + a 0.3 mm steel shim; sticks to steel (~+0.8 mm depth,
  ~14.3 mm total). The screen flex folds back under the panel inside the case: keep ~1 mm clear
  below the glass for the fold.
- Battery sits offset to one side so the JST PH plug (4.6 mm tall) fits in the strip beside it.
- Button and LED window on the **left edge** (owner's change 2026-11-25),
  **USB-C centered on the bottom
  edge** (owner's request). The panel FPC connector sits just above the USB-C, where the panel's
  tail folds back; the power ICs go on the left side.

## Firmware and protocol impact

- **No BLE protocol change for the screen:** the app keeps sending 240 x 240 RGB565; the board
  scales to 460 x 460 while drawing. Native 460 x 460 would be sharper but 3.7x the data; later
  decision.
- New display driver (CO5300 QSPI instead of ST7789 SPI), new pins, SD_MMC instead of SPI SD
  (optional), fuel gauge, charger pins, touch.
- **Burn-in protection** needed for AMOLED: dimming, small pixel shift, screen timeout.
- **Programmable button** needs new BLE messages (button press, button mode). That is a protocol
  change: ask before writing it, then bump `docs/BLE_PROTOCOL.md`.
- Transitions run on 240 x 240 frames; upscaling happens on the way to the panel.

## Buying it

- **Panel:** the OSPTEK shop's "screen" option for this model is disabled (2026-11-25); only the
  **demo kit** ($20.80) can be ordered. The kit includes the panel, so it serves both purposes:
  develop firmware on the kit now, then unplug the panel and fit it to our board. For more
  panels: the page's "Request Quote" button, the OSPTEK Official Store on AliExpress, or the
  newer version **AM200Q460460FLS1** (same 2.0" 460x460 QSPI CO5300, per
  [OSPTEK's repo](https://github.com/osptek/amoled-2.0-460x460-qspi-co5300)): check its pinout
  matches before mixing versions.
- **Board: fully assembled by PCBWay (turnkey PCBA)** — owner's choice 2026-11-25. PCBWay buys the
  parts itself from big distributors (not only LCSC), so a part JLC lacks, such as the
  ESP32-S3-WROOM-1-N16R16VA, can go on their quote; parts they cannot get can be sent to them
  (kitted / consigned). They need, from KiCad:
  - Gerbers + drill files,
  - a BOM with **manufacturer part numbers** (the LCSC numbers here are a cross-reference only;
    the library symbols carry the MPN as their value),
  - a pick-and-place (centroid) file.
  PCBWay's KiCad plugin ("PCBWay Fabrication Toolkit") exports all three in one go.
  Arrives finished; you only:
  1. plug the panel's flex into the board's FPC connector (latch, no soldering),
  2. plug in the battery,
  3. flash the firmware over USB-C (assembly houses do not program boards unless asked; step by step, pads and pins: [FLASHING.md](FLASHING.md)),
  4. close the printed case.
- Cost: PCBWay quotes each BOM by hand, so get the real number from their upload once the layout
  exists. JLCPCB stays a fallback (it needs every part in LCSC stock, or Global Sourcing /
  consignment for the module).

## Schematic (rev 0.1 draft)

Open `spotify_display.kicad_pro` in KiCad 10. `spotify_display.pdf` is a printout.

- Generated by `tools/gen_schematic.py`, which holds the whole netlist in one readable file.
  Pins are joined by net labels on their ends, not drawn wires. **Once you edit the schematic in
  KiCad, don't re-run the script**: it overwrites the file.
- ERC (`kicad-cli sch erc`): **0 errors**, 87 warnings. All the warnings are "Unspecified pin
  connected to ..." because the JLC symbols mark every pin as Unspecified; harmless.
- Every net has at least two pins. Pins left open on purpose: LED DOUT, USB SBU1/2, panel NC pins
  11-13/24, switch pin 3, charger TMR (default timers), buck-boost PG, ESP32 IO3/18/45/46 (spare)
  and IO35-37 (octal PSRAM).

Values chosen (from the TI/Maxim datasheets):

| Part | Value | Sets |
|---|---|---|
| BQ24074 EN1 = VSYS, EN2 = GND | USB500 mode | Input limited to 500 mA: safe on any USB port |
| R3 ILIM | 1.5k | Absolute input ceiling ~1 A |
| R4 ISET | 3.57k | Charge current 890 / 3570 = ~250 mA (0.5C for a 500 mAh cell) |
| R5 ITERM | 3k | Charge ends at ~25 mA |
| R6 TS | 10k to GND | No thermistor |
| R12 / R13 FB | 511k / 91k | TPS63802 output 0.5 x (1 + 511/91) = 3.31 V (TI's table values) |
| L1 | 0.47 µH, 2520 | TI's recommended value; pick a JLC-stocked part |
| C6, C7 | 2 x 22 µF | TPS63802 output (TI minimum 22 µF) |
| R14 | 1M | Holds the buck-boost off when the switch is open |
| R24 | 100k | Panel power off until firmware drives PANEL_EN high |

### Check before layout

0. **Module antenna range:** the WROOM-2 antenna sits under the screen edge; test range on the
   first board (see Mechanical). The bare-chip comparison with Waveshare's schematic is kept in
   git history (it applies if the bare-chip version comes back).

1. **MSK12C02 pinout:** the draft assumes pin 2 is common. Confirm against the LCSC datasheet.
2. **TL3340 button:** confirm which pads are the switched pair (draft uses 1 and 3).
3. **Panel FPC connector:** the panel drawing shows a 7.30 mm wide tail for 24 pins, so it is a
   **0.3 mm pitch** ZIF; J3 has no footprint yet. Copy the connector on the demo kit's board
   (contact side, pin 1 end): a flipped connector reverses all 24 pins. The panel's flex parts are
   up to 1.35 mm thick where they fold behind the screen; the 1.5 mm gap covers that.
4. **WS2812B-2020 at 3.3 V:** its datasheet minimum is above 3.3 V on some versions. Most run
   fine; check on the demo, or switch to an LED rated for 3.3 V.
5. **LCSC numbers not pulled by easyeda2kicad** (USBLC6 C7519, WS2812B-2020 C965555,
   AO3401A C15127) and every passive: confirm in JLC's BOM tool.
6. **Battery:** PKCELL LP503035 500 mAh with protection board (29 x 36 x 4.75 mm, JST PH 2.0);
   check its polarity against J2 before plugging in.

## PCBA workflow (2026-11-26): humanized schematic + candidate layout

Done with the pcba-design-skills + kicad-happy skills; everything lives in `.pcba-workflow/`
(gate states in `program-state.json`, layout record in `layout-review.json`).

- **Schematic is now drawn by `tools/gen_schematic_humanized.py`** (8 functional blocks, real
  wires). It imports the netlist from `tools/gen_schematic.py`, which stays the source of truth
  and now writes its label-only draft into `.pcba-workflow/01-netlist-like/` instead. Connectivity
  proven identical (242 pin memberships) except: power rails are power symbols (`3V3`, not `/3V3`).
- **Board: `tools/gen_pcb.py` (placement) then `tools/route_pcb.py` (Freerouting autoroute)**, both
  with KiCad's Python (`C:\Program Files\KiCad\10.0\bin\python.exe`). Freerouting 2.6 + Java 25
  live in `C:\Users\Zyan\tools\freerouting`. Stack: F.Cu parts / In1 solid GND / In2 routing +
  3V3 / B.Cu routing + GND. Candidate only: 0 unconnected, 0 real DRC errors.
- J3 uses `lib/.../FPC-24P_P0.30mm_ZIF_PLACEHOLDER` until the demo kit's connector is known.
- Library fixes: SW1/SW2/J1 locating-peg holes were plated with no ring; now non-plated.
- Open before fab: MPNs on every line, real J3 part, fiducials + CPL origin, In2 3V3 pour split,
  USB pair edge distance, 0.10 mm spacing (advanced process), SW1/SW2 pin maps.

## Board variants (2026-11-26)

Owner: "512 for v1 of prototype and 2-4gb for v2 prototype ... also make a version with an sd card holder".
Only the storage block differs; every other part, net and pin is the same. Pick the variant with the environment
variable `SPOTIFY_PCB_VARIANT` (`v1` default, `v2`, `microsd`) when running the generators.

| | **v1 prototype** | **v2 prototype** | **microSD socket** |
|---|---|---|---|
| Files | `spotify_display.*` | `spotify_display_v2.*` | `spotify_display_microsd.*` |
| Storage | U6 CSNP4GCR01-AMW, 512 MB SD NAND, 6 x 8 mm | U6 MKDV16GCL-STP, 2 GB (1850 MB usable), 6.6 x 8 mm | J4 HRO TF-06A push-pull microSD socket (card not included) |
| LCSC | C2691596, **0 stock: consign** | C19192127, 437 in stock, ~$46 | C693844, 2,933 in stock, ~$0.16 |
| Temperature | -40..85 °C | -25..85 °C | socket -25..85 °C (the card's own rating applies) |
| Board | **one shared board** (same Gerbers) | same board as v1; only the U6 BOM line changes | own layout: right side re-placed around the card |
| Connectivity vs v1 baseline | PASS (U6 footprint only) | PASS (U6 part + footprint only) | PASS (U6 -> J4 only) |
| DRC + parity | 0 unconnected; 4 waived SW2 hole errors; 2 known SW2 peg-pad parity notes | identical to v1 | 0 unconnected after Freerouting; same findings as v1 (4 waived SW2 hole errors, 2 SW2 parity notes, 1 GND neck warning) |
| Top render | `.pcba-workflow/06-variants/v1/render_top.png` | `.../v2/render_top.png` | `.../microsd/render_top.png` |

`bom/bom.csv` has a `Variants` column: shared lines say `v1,v2,microsd`; U6 has one line for v1 and one for v2,
and J4 is microsd only. Evidence (netlists, expected-vs-actual connectivity, ERC, DRC, renders) is in
`.pcba-workflow/06-variants/<variant>/`.

**Why 2 GB for v2, not 4 GB:** all three SD NAND candidates have the same pinout, checked against each
datasheet (1 DAT2, 2 CD/DAT3, 3 CLK, 4 VSS, 5 CMD, 6 DAT0, 7 DAT1, 8 VCC), so the old "same pin order" note holds.
The 2 GB MKDV16GCL-STP lands (0.75 mm square, 7.00 mm apart, 1.27 mm pitch; MK datasheet p.20) sit inside v1's
existing 1.70 x 0.80 mm pads, so one footprint, `LGA-8_SDNAND_6.0x8.0_6.6x8.0_P1.27`, takes either chip: v1's
pads unchanged, courtyard sized for the 6.6 mm body. The 4 GB CSNP32GCR01-BOW is rated only 0-70 °C (a car
dashboard passes that) and has offset rows plus a 9th pad, so it would need its own land. MK also makes a 4 GB
part in the same package (MKDV32GCL-STP), but LCSC does not list it; if PCBWay can source it, it drops onto this
board unchanged.

**v1 changed only in U6's footprint name:** pads, tracks and zones are identical (track and pad hashes match the
board from before the change). The v1 schematic was regenerated; UUIDs are now seeded per variant, so re-running
the generators no longer breaks the board's links. `tools/relink_pcb.py` re-links a routed board to a regenerated
netlist; v2's board is made with it from v1's.

**microSD variant layout:** J4 sits at the right edge beside the module's SD pins; the card goes in from the
right side. A push-pull socket is short (7.1 mm): the 15 mm card sticks out of its mouth by ~9 mm (estimate from
the HRO drawing), so J4's courtyard covers that zone and no part sits under the card (tracks and vias are fine).
To make room, the buck-boost and charger are packed into the top-right block, the SD pull-ups and decoupling sit
in two rows between the module and the buck, three charger pull-ups (R6-R8) and C15 sit in the strip between the
card and the battery plug, and the fuel gauge moves left of J2. Test pads TP1 (TX), TP2 (RX) and TP5 (3V3) move
to the back (B.Cu: bare pads, nothing to assemble) under the card zone. The socket's card-detect switch (J4 pad G)
is left open: no spare GPIO is assigned to it.

**JLCPCB build: `v1-1u` (2026-11-26, owner: "make a build with the n16r16va through jlc").** v1's board with U5 =
ESP32-S3-WROOM-1U-N16R16VA (16 MB quad flash + 16 MB octal PSRAM, U.FL; JLCPCB C50033030, pre-order, 0 stock; Espressif
quote for 5 requested) and an external stub antenna.
**Orientation:** F.Cu (the parts side, KiCad's top view) faces the battery, so KiCad's top view is the BACK of the
keychain. The other boards (v1, v2, microsd) are therefore left-right mirrored against Layout E seen from the screen.
This variant is mirrored to match Layout E (owner: antenna on the left): in KiCad, U5 sits unrotated in the top-RIGHT
corner, below the antenna notch, which is the top-LEFT seen from the screen; SW1 is KiCad top-left (front top-right),
USB-C still bottom centre. The top half's x was mirrored (U5's 3V3/EN parts C9, C10, R15, C8, TP3 and R27/R28 sit in
the strip between U5 and U6 beside those pins). Owner, later the same day: side button + LED on the RIGHT seen from the
screen, so the bottom band keeps v1's original spots: SW2/D1 (+R16, R22, R23, TP4, Q1, C13) on the KiCad left edge,
USB ESD/CC parts left of J1, battery plug J2 + fuel gauge U3 on the KiCad right (front bottom-left); TP5 left of J1.
Owner, 2026-11-27: button + LED higher: the button group moved up 9.5 mm (SW2 at about mid-edge, LED just below) and
the charger block (U2, C2, C3, R3-R8) swapped down into the old button spot.
**Antenna (owner, 2026-11-26): screw-on, at the far front-left of the top edge, only black rubber showing.**
- Antenna (owner 2026-11-27: shortest straight stub, top-left only): Siretta DELTA19/X/SMAM/RP/S/35, 19 mm long incl.
  RP-SMA male, 7.8 mm dia., 0 dBi (inside Espressif's 2.33 dBi limit; a monopole, so Espressif must confirm the type).
  With its nut sunk in the case pocket about 12 mm shows. RP-SMA also meets FCC 15.203 (non-standard coupling).
  Rejected for looks: right-angle stubs (DELTA25) along the top or the side; the 28.5 mm DELTA20 (too tall); Taoglas
  WCM.01.0151 "button" (14.3 mm tall but 19.8 x 16.4 mm wide, and 2-4.5 dBi on a ground plane).
- Socket: RP-SMA female bulkhead with a factory U.FL pigtail. Prototype: Data Alliance "U.FL to RP-SMA-female" in the
  stock 2-inch (~50 mm) length (nut + washer included; O-ring by special order), or Rokland's 2.25-inch pair. Branded
  waterproof option: LSR 080-0013 (O-ring, 1.13 mm, but 105 mm long, so more cable to coil). Held by the CASE in a ~10 mm pocket in the top wall, so knocks load the case,
  not solder joints; the antenna's nut sinks into the pocket (~21 mm of rubber shows). The U.FL clicks onto U5.
- Board: a 10 x 6.3 mm NOTCH at the KiCad top-right corner (front top-left) takes the bulkhead's back end; U5 and its
  support parts moved 6.2 mm down (U5 at 28.0, 16.7), SW2 0.4 mm down. No new board parts, no schematic change,
  board stays 0.8 mm. Antenna centre ~7 mm from the case's left side.
- Rejected: an edge-launch RP-SMA soldered to the board (needs a 1.2-1.6 mm board and its pads reach ~4 mm into the
  board, forcing a full re-pack; solder joints take the knocks); the 21 mm U.FL-pigtail stub (owner wants screw-on).
Netlist identical to v1 except U5 (242 pin memberships); ERC same as v1; DRC 0 unconnected, only the 4 waived SW2 hole
items. Routed with `SPOTIFY_ROUTE_3V3=1` (3V3 as real tracks under the In2 pour, so no plane island leaves a pin open).
Files: `spotify_display_1u.*`; evidence and renders in `.pcba-workflow/06-variants/v1-1u/`; JLCPCB package from
`tools/export_jlc.py` in `fab/v1-1u-jlc/` (gerber zip, BOM, CPL). Before ordering: J3 still has the placeholder
footprint and no LCSC number; U6 (C2691596) and U5 have 0 stock; the stub antenna must match Espressif's certified
antenna type/gain; firmware needs the WROOM-1U memory setting (quad flash + octal PSRAM, not octal flash).

**Fallback, not for ordering: `antenna-out` (2026-11-26).** `SPOTIFY_PCB_VARIANT=antenna-out` places U5 6.55 mm higher so
the WROOM-2's antenna end hangs past the board's top edge (out from under the panel), and writes
`spotify_display_antenna_out.*` (v1 schematic). Owner rejected a visible antenna cap as ugly and kept the current
boards; use this only if the range test fails, with the overhang hidden in a case ~5 mm taller (42 x ~48 mm).
Unfinished: 1 unconnected 3V3 net (C6's via lands on an In2 3V3 island), no renders. Volume idea for later:
WROOM-1U-N16R16VA (custom order, ask Espressif) + a real stub antenna.

### Owner checks before ordering a variant

- **v2:** the MKDV16GCL-STP datasheet says "Commercial Grade"; 1850 MB usable (fine for ~17,000 covers).
- **microSD, case:** a slot in the right wall at PCB level (card 11 mm wide, 0.7 mm thick, sitting about 0.5 mm
  above the board) plus a finger notch. With the overhang estimate, the card's end sits ~1.1 mm past the PCB edge,
  inside the ~2 mm wall: check the real overhang on a sample socket before printing the case.
- **microSD, keyring loop:** Layout E puts the loop on the right side near the top. The card slot is mid-right
  (about 15-26 mm from the top edge), so the loop has to stay above it.
- **microSD, hot-plug:** inserting a card on the live 3V3 rail causes a short inrush spike; firmware should mount
  at boot or after a deliberate "card changed" action. No card-detect line is wired.
- **microSD, test pads:** UART TX/RX and 3V3 are on the back (panel side), so they're reachable only before the
  panel is fitted.
- **All variants:** everything under "Check before layout" and the PCBA workflow's "Open before fab" still applies
  (J3 placeholder, SW1/SW2 pin maps, fiducials, CPL origin).

### PCBWay online quote, v1 (2026-11-26)

Instant quote, not yet reviewed by PCBWay ("Final price is subject to our review"); parts not included.

| | Settings / result |
|---|---|
| PCB | 5 pcs, 38 x 39 mm, 4 layers, FR-4 TG150-160, 0.8 mm, 4/4 mil, 0.25 mm min hole, green / white, ENIG 1U", tenting vias, 1 oz outer, 1 oz inner (0.5 oz not offered) |
| Assembly | Combo (U6 consigned), single pieces, top side, 5 pcs, sensitive parts yes, China substitutes yes (passives only, per note), no function test, no firmware; 31 unique / 54 SMD / 0 BGA-QFP / 1 THT |
| PCB cost | **$112.48** (5-6 days) |
| Assembly cost | **$88.00** ($17.60 each); at 20 pcs $11.90 each, 50 pcs $5.30, 200 pcs $2.30 |
| Shipping | $28.95 DHL to the US, cancelled by an order discount |
| **Total (no parts)** | **$200.48**, customs/VAT not included |

Adding parts at LCSC prices (~$18.50 per board without U6, so ~$93 for 5) plus five consigned
CSNP4GCR01-AMW chips bought elsewhere (~$5 each at LCSC's list price when stocked) puts 5 v1 boards at roughly
**$320, about $64 each**. For v2, the PCB and assembly lines are the same; parts rise by ~$40 per board (2 GB chip,
Turnkey). J3 is still a placeholder: don't place the order until its part number is in the BOM.

## Order of work

1. Buy the demo kit; check brightness outdoors and get the FPC connector part number.
2. ~~Schematic in KiCad (this folder).~~ First draft done; clear the "Check before layout" list.
3. ~~Owner OK on the pin map.~~ Approved 2026-11-25.
4. Layout, DRC, fab order (PCBWay turnkey PCBA).
5. Bring-up firmware for the new board as a separate PlatformIO environment.

## Open questions

- Panel in direct sun (600 cd/m²): check with the demo kit.
- ~~Button side~~: left edge (decided).
- LED position: which edge, or behind a small front hole?
- Battery: exact cell once the case depth is fixed.
