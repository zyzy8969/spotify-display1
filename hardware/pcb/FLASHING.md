# Flashing and bring-up: custom PCB (v1-1u, ESP32-S3)

What to do when the ordered boards arrive. Written 2026-12-02 from the design files (`spotify_display_1u.*`,
`tools/gen_schematic.py`, `README.md`); **nothing here has been tried on a real board yet.** Fix this file as soon
as the first board teaches you something.

Covers the **v1-1u** board (ESP32-S3-WROOM-1U-N16R16VA, the one with the JLCPCB package in `fab/v1-1u-jlc/`).
v1 / v2 / microsd use the same pins and pads. The plan B board (STM32 + nRF54L15) is flashed completely differently
(SWD); see the end.

## Tools to have ready

- USB-C **data** cable (not charge-only).
- Multimeter.
- A **3.3 V** USB-to-serial adapter (CP2102 / CH340 / FTDI set to 3.3 V, *never 5 V*) + 3 fine wires or pogo pins.
  Only needed if USB flashing fails.
- Tweezers or a wire to short a pad to GND.
- The battery (JST PH 2-pin) and the screen, kept **unplugged** for the first steps.

## Where things are

Board is 38 x 39 mm. Positions below are in mm from the **top-left corner in KiCad's view**. Remember: on v1-1u
KiCad's top view is the **back** of the keychain (parts side faces the battery), so left/right are mirrored compared
with looking at the screen. All test pads are 1 mm round pads on the parts side, reachable with the battery out.

| Pad | Signal | ESP32-S3 pin | Position (x, y) | Use |
|---|---|---|---|---|
| TP1 | UART_TX | GPIO43 (U0TXD) | 14.4, 21.8 | Serial out (to adapter RX) |
| TP2 | UART_RX | GPIO44 (U0RXD) | 14.4, 23.8 | Serial in (to adapter TX) |
| TP3 | EN | CHIP_PU (reset) | 16.4, 17.2 | Short to GND = reset |
| TP4 | BTN | GPIO0 | 5.8, 21.5 | Short to GND at reset = download mode (same as holding the side button) |
| TP5 | 3V3 | module 3V3 | 13.0, 34.6 | Measure 3.3 V here |
| TP6 | VBAT | battery + | 25.0, 34.6 | Measure battery voltage |
| TP7 | GND | GND | 26.6, 37.6 | Ground for meter and adapter |

Other parts: **J1** USB-C (bottom centre), **J2** battery plug, **J3** screen connector (placeholder footprint, see
"Before ordering"), **SW1** power slide (top edge), **SW2** side button = GPIO0, **U5** the ESP32-S3 module.

## Firmware pin map

From `README.md` "Pin map". This board is **not** the Waveshare dev board: today's `src/main.cpp` uses different
pins and an ST7789 SPI screen, so it will run but show nothing on this panel.

| GPIO | Use | GPIO | Use |
|---|---|---|---|
| 0 | Side button / boot strap | 15 | Status LED data (WS2812B) |
| 1 | LED power FET (LED_PWR_N, low = on) | 16 | Charger CHG (charging) |
| 2 | SD D3 | 17 | Charger PGOOD (USB present) |
| 3 | I2C SCL (strap pin, fine with default eFuses) | 18 | I2C SDA (touch + fuel gauge) |
| 4 | Fuel gauge alert | 19 / 20 | USB D- / D+ |
| 5 | Touch INT | 21 | Screen reset |
| 6 | Touch RST | 38 | SD CMD |
| 7 | Screen power enable (pulled low = off) | 39 | SD CLK |
| 8 | Screen TE | 40 / 41 / 42 | SD D0 / D1 / D2 |
| 9-14 | Screen QSPI (9 D3, 10 CS, 11 D0, 12 CLK, 13 D1, 14 D2) | 43 / 44 | UART TX / RX (pads only) |

Not usable: GPIO26-37 (inside the module, flash/PSRAM). Spare: 45, 46. Changing any of these is a hardware change:
ask first (CLAUDE.md).

## Step 1: checks before any power

1. Look under light/magnification at U5, the USB-C pins and the charger/regulator chips for solder bridges.
2. Multimeter, resistance mode, nothing plugged in:
   - TP5 (3V3) to TP7 (GND): should **not** be near 0 Ω (a few hundred Ω upward is normal). Near 0 = short, stop.
   - TP6 (VBAT) to GND: same check.
   - USB-C VBUS to GND: same check.

## Step 2: first power (USB only, no battery, no screen)

1. Power slide SW1 to **on**. Plug USB-C into the PC.
2. TP5 should read **3.25-3.35 V**. Nothing should get warm (touch U5 and the regulator).
3. Windows should chime and show a new COM port named **"USB JTAG/serial debug unit"** (Device Manager → Ports).
   `pio device list` shows it too. The ESP32-S3 has USB built in, so no driver or USB chip is needed.
4. If no port appears: try another cable, then force download mode: hold the side button (or short TP4 to GND),
   flick the power slide off and on (or tap TP3 to GND), release the button. Still nothing → Step 5 (serial pads).

## Step 3: flash a test sketch first (not the real firmware)

Add a separate PlatformIO environment for this board so the dev-board one stays untouched. Draft, to check
against the module datasheet before use:

```ini
[env:the-box-v1-1u]
platform = espressif32@6.5.0
board = esp32-s3-devkitc-1
framework = arduino
upload_port = COM?            ; the new port from Step 2
monitor_port = COM?
monitor_speed = 115200
board_build.flash_size = 16MB
board_build.flash_mode = qio          ; N16 = QUAD flash on the 1U-N16R16VA
board_build.arduino.memory_type = qio_opi   ; quad flash + octal PSRAM
board_build.psram_type = opi
board_build.partitions = huge_app.csv
build_flags =
    -D ARDUINO_USB_CDC_ON_BOOT=1      ; Serial goes over USB-C (no USB-serial chip on this board)
    -D BOARD_HAS_PSRAM
```

Then flash:

```powershell
pio run -e the-box-v1-1u -t upload
```

```powershell
pio device monitor -e the-box-v1-1u
```

The test sketch should, one at a time, prove each part (this order catches the cheap problems first):

1. Print "hello" over serial every second. → USB, flash, boot work.
2. Print `ESP.getPsramSize()`: expect about **16 MB**. 0 = wrong memory setting.
3. Light the LED: drive GPIO1 **low** (LED power on), then send a colour on GPIO15.
4. Read the side button on GPIO0.
5. Read GPIO17 (USB present, expect active) and GPIO16 (charging, with battery fitted).
6. I2C scan on SDA 18 / SCL 3: the fuel gauge (MAX17048) answers at **0x36**; touch shows up only with a touch panel.
7. Mount the SD NAND (SDMMC on 38/39/40/41/42/2) and write + read a test file.
8. Only now: plug in the screen (power off first!), raise GPIO7, reset on GPIO21, then init the CO5300 over QSPI
   and fill the screen red/green/blue.
9. BLE: advertise and connect from the phone, check range with the case closed and the antenna fitted.

When all nine pass, port `src/main.cpp` to the new pins and screen driver (new display driver = big job; the BLE
side and the shared transitions core carry over).

## Step 4: battery

Power off. Plug the battery into J2 (check the red wire matches the + mark; JST PH polarity is **not** standard
between sellers). TP6 should show the battery voltage. With USB in, GPIO16 should report charging. Unplug USB:
the board should keep running from the battery.

## Step 5: recovery through the serial pads (if USB won't flash)

Use the 3.3 V USB-serial adapter. Keep the board powered from USB-C or the battery; **don't** connect the adapter's
own 3.3 V/5 V pin.

| Adapter | Board pad |
|---|---|
| GND | TP7 |
| RX | TP1 (UART_TX) |
| TX | TP2 (UART_RX) |

1. Short TP4 (GPIO0) to GND and keep it there.
2. Briefly short TP3 (EN) to GND, let go. The chip restarts in download mode.
3. Let go of TP4.
4. Flash with the adapter's COM port: `pio run -e the-box-v1-1u -t upload --upload-port COMx`. Logs from the ROM come
   out on TP1 at 115200 baud.

The adapter has no auto-reset, so repeat 1-3 before each upload.

## Before ordering (things this guide depends on)

- **J3 screen connector** is still a placeholder footprint with no part number: the screen won't plug in until it is
  the real connector.
- **Module voltage:** the "V" in N16R16VA usually means the module's PSRAM runs at 1.8 V. The board has a 10k
  pull-down on GPIO45 left over from the WROOM-2 design. Check the WROOM-1U-N16R16VA datasheet's strapping table
  that this pull-down is right for this module.
- U5 and U6 had 0 stock at JLCPCB (2026-11-26).
- Ask the assembler to fit the test pads uncovered (no solder mask, no conformal coat).

## Plan B board (STM32 + nRF54L15), for later

Not ordered and not ready (`concepts/plan-b/README.md`). Different tools: an ST-Link (or the STM32U5G9J-DK1 kit's
on-board one) on the STM32's SWD pins (SWDIO, SWCLK, NRST, GND, 3V3) and a Nordic/SEGGER J-Link on the nRF54L15's
SWD pins. Add the pads and the steps here when that board's design is final.
