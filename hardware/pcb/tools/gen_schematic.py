"""Generate the first-draft schematic for the V2 board (hardware/pcb/spotify_display.kicad_sch).

Every pin is joined by net labels placed on its end, not by drawn wires, so the netlist below is
the single source of truth for this draft. Once the schematic is edited by hand in KiCad, do NOT
re-run this script: it overwrites the file.

Run from the repo root:  python hardware/pcb/tools/gen_schematic.py
Then check:              kicad-cli sch erc hardware/pcb/spotify_display.kicad_sch

Board variants (environment variable SPOTIFY_PCB_VARIANT, default v1). Only the storage block differs:
    v1       512 MB SD NAND, CSNP4GCR01-AMW (6 x 8 mm)       -> spotify_display.kicad_sch
    v2       2 GB SD NAND, MKDV16GCL-STP (6.6 x 8 mm)        -> spotify_display_v2.kicad_sch
             v1 and v2 share one board: U6 uses a footprint whose pads fit both packages.
    microsd  HRO TF-06A push-pull microSD socket (J4) in place of U6 -> spotify_display_microsd.kicad_sch
"""
import copy
import os
import random
import re
import uuid

KICAD = r"C:\Program Files\KiCad\10.0\share\kicad\symbols"
HERE = os.path.dirname(os.path.abspath(__file__))
PCB = os.path.dirname(HERE)
LIBS = {
    "spotify_display": os.path.join(PCB, "lib", "spotify_display.kicad_sym"),
    "Device": os.path.join(KICAD, "Device.kicad_sym"),
    "Connector_Generic": os.path.join(KICAD, "Connector_Generic.kicad_sym"),
    "Connector": os.path.join(KICAD, "Connector.kicad_sym"),
    "power": os.path.join(KICAD, "power.kicad_sym"),
    "LED": os.path.join(KICAD, "LED.kicad_sym"),
    "Power_Protection": os.path.join(KICAD, "Power_Protection.kicad_sym"),
    "Transistor_FET": os.path.join(KICAD, "Transistor_FET.kicad_sym"),
}
# The project schematic is now drawn by gen_schematic_humanized.py (same netlist, readable layout).
# This script keeps the netlist and writes the label-only draft beside it for comparison.
VARIANTS = {"v1": "spotify_display", "v2": "spotify_display_v2", "microsd": "spotify_display_microsd",
            "v1-1u": "spotify_display_1u"}
VARIANT = os.environ.get("SPOTIFY_PCB_VARIANT", "v1")
if VARIANT not in VARIANTS:
    raise SystemExit(f"SPOTIFY_PCB_VARIANT={VARIANT!r}: use one of {sorted(VARIANTS)}")
PROJECT = VARIANTS[VARIANT]
VARIANT_TITLE = {"v1": "v1 prototype, 512 MB SD NAND", "v2": "v2 prototype, 2 GB SD NAND",
                 "microsd": "microSD card socket",
                 "v1-1u": "v1 + WROOM-1U-N16R16VA, external stub antenna"}[VARIANT]
# v1-1u: v1's storage with the external-antenna module (owner, 2026-11-26: "make a build with the n16r16va through jlc")
STORAGE = "v1" if VARIANT == "v1-1u" else VARIANT
MODULE_1U = VARIANT == "v1-1u"
OUT = os.path.join(PCB, ".pcba-workflow", "01-netlist-like", PROJECT + "_netlist_like.kicad_sch")

# ---------------------------------------------------------------- S-expression helpers


class Q(str):
    """A quoted string token."""


def parse(text):
    toks = re.findall(r'\(|\)|"(?:\\.|[^"\\])*"|[^\s()"]+', text)
    stack = [[]]
    for t in toks:
        if t == "(":
            stack.append([])
        elif t == ")":
            x = stack.pop()
            stack[-1].append(x)
        elif t.startswith('"'):
            stack[-1].append(Q(t[1:-1].replace('\\"', '"').replace("\\\\", "\\")))
        else:
            stack[-1].append(t)
    return stack[0][0]


def dump(node, ind=0):
    if not isinstance(node, list):
        if isinstance(node, Q):
            return '"' + node.replace("\\", "\\\\").replace('"', '\\"') + '"'
        return str(node)
    simple = all(not isinstance(c, list) for c in node)
    if simple:
        return "(" + " ".join(dump(c) for c in node) + ")"
    pad = "\t" * (ind + 1)
    head = [dump(c) for c in node if not isinstance(c, list)]
    body = [pad + dump(c, ind + 1) for c in node if isinstance(c, list)]
    return "(" + " ".join(head) + "\n" + "\n".join(body) + "\n" + "\t" * ind + ")"


def find(node, key):
    return [c for c in node if isinstance(c, list) and c and c[0] == key]


_lib_cache = {}


def lib_symbol(lib_id):
    lib, name = lib_id.split(":")
    if lib not in _lib_cache:
        with open(LIBS[lib], encoding="utf-8") as f:
            _lib_cache[lib] = {s[1]: s for s in find(parse(f.read()), "symbol")}
    syms = _lib_cache[lib]
    sym = copy.deepcopy(syms[name])
    ext = find(sym, "extends")
    if ext:  # flatten: parent's drawing and pins, child's properties
        parent = copy.deepcopy(syms[ext[0][1]])
        child_props = {p[1]: p for p in find(sym, "property")}
        out = [parent[0], Q(name)]
        for c in parent[2:]:
            if isinstance(c, list) and c[0] == "property" and c[1] in child_props:
                out.append(child_props.pop(c[1]))
            elif isinstance(c, list) and c[0] == "symbol":
                c[1] = Q(c[1].replace(ext[0][1], name, 1))
                out.append(c)
            else:
                out.append(c)
        out.extend(child_props.values())
        sym = out
    return sym


def pins_of(sym):
    """{pin_number: (x, y)} for unit 1, body style 1 (unit-0 pins are shared)."""
    pins = {}
    for sub in find(sym, "symbol"):
        m = re.search(r"_(\d+)_(\d+)$", sub[1])
        unit, style = int(m.group(1)), int(m.group(2))
        if unit not in (0, 1) or style not in (0, 1):
            continue
        for p in find(sub, "pin"):
            at = find(p, "at")[0]
            pins[str(find(p, "number")[0][1])] = (float(at[1]), float(at[2]))
    return pins


# Seeded per variant: re-running a generator gives the same UUIDs, so the board's links to the schematic survive.
_rng = random.Random("spotify_display/" + VARIANT)


def uid():
    return Q(str(uuid.UUID(int=_rng.getrandbits(128), version=4)))


def eff(hide=False, justify=None):
    e = ["effects", ["font", ["size", "1.27", "1.27"]]]
    if justify:
        e.append(["justify"] + justify)
    if hide:
        e.append(["hide", "yes"])
    return e


# ---------------------------------------------------------------- schematic model

ROOT = str(uid())
parts = []      # (ref, lib_id, value, footprint, lcsc, x, y, {pin: net})


def part(ref, lib_id, value, fp, x, y, nets, lcsc="", dnp=False):
    parts.append((ref, lib_id, value, fp, lcsc, x, y, nets, dnp))


R0402 = "Resistor_SMD:R_0402_1005Metric"
C0402 = "Capacitor_SMD:C_0402_1005Metric"
C0603 = "Capacitor_SMD:C_0603_1608Metric"


def R(ref, val, a, b, x, y):
    part(ref, "Device:R", val, R0402, x, y, {"1": a, "2": b})


def C(ref, val, a, b, x, y, fp=C0402):
    part(ref, "Device:C", val, fp, x, y, {"1": a, "2": b})


def Lind(ref, val, a, b, x, y, fp="Inductor_SMD:L_0402_1005Metric"):
    part(ref, "Device:L", val, fp, x, y, {"1": a, "2": b})


flags = [0]


def flag(net, x, y):
    flags[0] += 1
    part(f"#FLG0{flags[0]}", "power:PWR_FLAG", "PWR_FLAG", "", x, y, {"1": net})


def tp(ref, net, x, y):
    part(ref, "Connector:TestPoint", net, "TestPoint:TestPoint_Pad_D1.0mm", x, y, {"1": net})


def row(x0, y, items, step=10.16):
    """Place passives in a row: items are (fn, args...) without x/y."""
    for i, (fn, *args) in enumerate(items):
        fn(*args[:4], x0 + i * step, y, *args[4:])   # (ref, value, net_a, net_b, x, y[, footprint])


# ---------------------------------------------------------------- the circuit

# --- USB-C input + ESD -------------------------------------------------------
part("J1", "spotify_display:TYPE-C-31-M-12", "TYPE-C-31-M-12", "spotify_display:USB-C_SMD-TYPE-C-31-M-12_1",
     38.1, 50.8, {"A1B12": "GND", "B1A12": "GND", "A4B9": "VBUS", "B4A9": "VBUS",
                  "A5": "CC1", "B5": "CC2", "A6": "USB_DP", "B6": "USB_DP", "A7": "USB_DN", "B7": "USB_DN",
                  "1": "GND", "2": "GND", "3": "GND", "4": "GND"}, lcsc="C165948")
part("U1", "Power_Protection:USBLC6-2SC6", "USBLC6-2SC6", "Package_TO_SOT_SMD:SOT-23-6",
     81.28, 50.8, {"1": "USB_DP", "6": "USB_DP", "3": "USB_DN", "4": "USB_DN", "5": "VBUS", "2": "GND"},
     lcsc="C7519")
row(25.4, 81.28, [(R, "R1", "5.1k", "CC1", "GND"), (R, "R2", "5.1k", "CC2", "GND"),
                  (C, "C1", "4.7uF", "VBUS", "GND", C0603)])
flag("VBUS", 66.04, 81.28)
flag("GND", 76.2, 81.28)

# --- Charger: BQ24074, USB500 mode, 250 mA charge, ~25 mA termination ---------
part("U2", "spotify_display:BQ24074RGTR", "BQ24074RGTR", "spotify_display:QFN-16_L3.0-W3.0-P0.50-TL-EP1.7",
     139.7, 50.8, {"13": "VBUS", "10": "VSYS", "11": "VSYS", "2": "VBAT", "3": "VBAT",
                   "8": "GND", "17": "GND", "4": "GND",       # /CE low = charging on
                   "6": "VSYS", "5": "GND",                    # EN1=1, EN2=0: USB500
                   "12": "ILIM", "16": "ISET", "15": "ITERM", "1": "TS",
                   "9": "CHG_N", "7": "PGOOD_N"}, lcsc="C54313")   # pin 14 TMR open = default timers
row(119.38, 86.36, [(R, "R3", "1.5k", "ILIM", "GND"),      # input ceiling ~1 A (USB500 mode limits to 500 mA)
                    (R, "R4", "3.57k", "ISET", "GND"),     # 890 / 3570 = ~250 mA fast charge
                    (R, "R5", "3k", "ITERM", "GND"),       # 0.03 * 3000 / 3570 = ~25 mA termination
                    (R, "R6", "10k", "TS", "GND"),         # no thermistor: 10k fixed
                    (R, "R7", "10k", "3V3", "CHG_N"),
                    (R, "R8", "10k", "3V3", "PGOOD_N"),
                    (C, "C2", "4.7uF", "VSYS", "GND", C0603),
                    (C, "C3", "4.7uF", "VBAT", "GND", C0603)])
flag("VSYS", 203.2, 86.36)
flag("VBAT", 213.36, 86.36)

# JST PH 2.0 to match off-the-shelf cells (PKCELL LP503035 etc.). CHECK the cell's polarity:
# many hobby LiPos are wired the other way round.
part("J2", "Connector_Generic:Conn_01x02", "Battery S2B-PH-SM4-TB (JST PH 2.0)",
     "Connector_JST:JST_PH_S2B-PH-SM4-TB_1x02-1MP_P2.00mm_Horizontal", 177.8, 50.8,
     {"1": "VBAT", "2": "GND"})

# --- Fuel gauge: MAX17048 ------------------------------------------------------
part("U3", "spotify_display:MAX17048G+T10", "MAX17048G+T10", "spotify_display:TDFN-8_L2.0-W2.0-P0.50-BL-EP1.2",
     246.38, 50.8, {"1": "GND", "2": "VBAT", "3": "VBAT", "4": "GND", "9": "GND", "6": "GND",
                    "5": "FG_ALRT", "7": "I2C_SCL", "8": "I2C_SDA"}, lcsc="C2682616")
row(233.68, 76.2, [(C, "C4", "1uF", "VBAT", "GND"),
                   (R, "R9", "10k", "3V3", "FG_ALRT"),
                   (R, "R10", "4.7k", "3V3", "I2C_SDA"),
                   (R, "R11", "4.7k", "3V3", "I2C_SCL")])

# --- 3V3: TPS63802 buck-boost, enabled by the slide switch --------------------
part("U4", "spotify_display:TPS63802DLAR", "TPS63802DLAR", "spotify_display:VSON-10_L3.0-W2.0-P0.50-TL",
     38.1, 127.0, {"10": "VSYS", "9": "SW1", "7": "SW2", "6": "3V3", "8": "GND", "3": "GND",
                   "1": "BUCK_EN", "2": "GND",              # MODE low = power save at light load
                   "4": "FB"}, lcsc="C2845237")            # pin 5 PG unused
part("L1", "Device:L", "0.47uH", "Inductor_SMD:L_1008_2520Metric", 76.2, 127.0, {"1": "SW1", "2": "SW2"})
row(25.4, 157.48, [(R, "R12", "511k", "3V3", "FB"), (R, "R13", "91k", "FB", "GND"),
                   (C, "C5", "10uF", "VSYS", "GND", C0603),
                   (C, "C6", "22uF", "3V3", "GND", C0603), (C, "C7", "22uF", "3V3", "GND", C0603),
                   (R, "R14", "1M", "BUCK_EN", "GND")])
flag("3V3", 91.44, 157.48)
# MSK12C02: pin 2 assumed common (CHECK datasheet); 1 = VSYS (on), 3 = open (off, R14 pulls EN low)
part("SW1", "spotify_display:MSK12C02", "Power (top edge)", "spotify_display:SW-TH_MSK12C02",
     114.3, 127.0, {"1": "VSYS", "2": "BUCK_EN", "4": "GND"}, lcsc="C431540")

# --- ESP32-S3-WROOM-2-N32R16V module (owner's choice 2026-11-25, "option 2") ---------
# Pre-certified module: 32 MB octal flash + 16 MB octal PSRAM (1.8 V inside the module).
# Built-in PCB antenna placed at the PCB's top edge, under the screen's edge, plastic wall beside
# it and a ~1.5 mm gap behind the panel. Antenna left exactly as certified (no tuning parts).
# GPIO47/48 run at 1.8 V on this module, so I2C moved to GPIO18 (SDA) / GPIO3 (SCL).
# GPIO35-37 (pins 28-30) are used inside the module by the octal flash/PSRAM.
# v1-1u: ESP32-S3-WROOM-1U-N16R16VA (16 MB quad flash + 16 MB octal PSRAM, VDD_SPI 1.8 V like the WROOM-2, so
# the same GPIO limits apply: IO35-37 used inside, IO47/48 at 1.8 V). U.FL connector for an external stub antenna
# (pre-certified module; the antenna must match the type/gain in Espressif's certification). Same pin numbers;
# Its library symbol is a copy of the WROOM-2 one (same pins, 28-30 NC) so the drawn schematic is unchanged.
U5_PART = (("spotify_display:ESP32-S3-WROOM-1U-N16R16VA", "ESP32-S3-WROOM-1U-N16R16VA",
            "spotify_display:WIRELM-SMD_ESP32-S3-WROOM-1U", "C50033030") if MODULE_1U else
           ("spotify_display:ESP32-S3-WROOM-2-N32R16V", "ESP32-S3-WROOM-2-N32R16V",
            "spotify_display:WIRELM-SMD_L25.5-W18.0-P1.27_ESP32-S3-WROOM-2-N32R16V", "C42417293"))
part("U5", U5_PART[0], U5_PART[1], U5_PART[2],
     177.8, 139.7, {
         "1": "GND", "40": "GND", "41": "GND", "2": "3V3", "3": "EN",
         "4": "FG_ALRT", "5": "CTP_INT", "6": "CTP_RST", "7": "PANEL_EN",
         "8": "LED_DIN_MCU", "9": "CHG_N", "10": "PGOOD_N", "11": "I2C_SDA", "12": "LCD_TE",
         "13": "USB_DN_MCU", "14": "USB_DP_MCU", "15": "I2C_SCL",
         "17": "QSPI_D3", "18": "QSPI_CS", "19": "QSPI_D0", "20": "QSPI_CLK", "21": "QSPI_D1", "22": "QSPI_D2",
         "23": "LCD_RST",
         "27": "BTN", "31": "SD_CMD", "32": "SD_CLK", "33": "SD_D0", "34": "SD_D1", "35": "SD_D2",
         "36": "UART_RX", "37": "UART_TX", "38": "SD_D3", "39": "LED_PWR_N",
     }, lcsc=U5_PART[3])   # spare: IO45 (26), IO46 (16), IO47/48 (24/25, 1.8 V)
row(152.4, 190.5, [(R, "R15", "10k", "3V3", "EN"), (C, "C8", "1uF", "EN", "GND"),       # EN RC
                   (C, "C9", "22uF", "3V3", "GND", C0603), (C, "C10", "100nF", "3V3", "GND"),
                   (R, "R16", "10k", "3V3", "BTN"),                                      # GPIO0 pull-up
                   (R, "R27", "22", "USB_DN_MCU", "USB_DN"), (R, "R28", "22", "USB_DP_MCU", "USB_DP")])

# Side-push (right-angle) switch; the case gives it a square cap. Pads 1/3 assumed to be the
# switched pair (pin map not confirmed from E-Switch's drawing): VERIFY before layout.
part("SW2", "spotify_display:TL3340AF160QG", "TL3340AF160QG side button (left edge)", "spotify_display:SW-SMD_E-SWITCH_TL3340",
     254.0, 190.5, {"1": "BTN", "3": "GND"}, lcsc="C2886925")

# --- Storage, wired for 4-bit SDMMC (same nets and pull-ups in every variant) --------
# All three SD NAND candidates share one pinout (checked on each datasheet 2026-11-26: CSNP4GCR01-AMW p.2,
# MKDV16GCL-STP p.6/p.20, CSNP32GCR01-BOW p.2): 1 DAT2, 2 CD/DAT3, 3 CLK, 4 VSS, 5 CMD, 6 DAT0, 7 DAT1, 8 VCC.
SDNAND_NETS = {"1": "SD_D2", "2": "SD_D3", "3": "SD_CLK", "4": "GND",
               "5": "SD_CMD", "6": "SD_D0", "7": "SD_D1", "8": "3V3"}
SDNAND_FP = "spotify_display:LGA-8_SDNAND_6.0x8.0_6.6x8.0_P1.27"   # pads fit both 6x8 and 6.6x8 packages
if STORAGE == "v1":    # PROTOTYPE v1: 512 MB (owner, 2026-11-25)
    part("U6", "spotify_display:CSNP4GCR01-AMW", "CSNP4GCR01-AMW 512MB", SDNAND_FP,
         264.16, 127.0, SDNAND_NETS, lcsc="C2691596")
elif STORAGE == "v2":  # PROTOTYPE v2: 2 GB, -25..85 C (the 4 GB CSNP32GCR01-BOW is 0..70 C and a different land)
    part("U6", "spotify_display:MKDV16GCL-STP", "MKDV16GCL-STP 2GB", SDNAND_FP,
         264.16, 127.0, SDNAND_NETS, lcsc="C19192127")
else:                  # microSD socket: standard microSD pinout (HRO TF-06A drawing). CD switch (G) unused.
    part("J4", "spotify_display:TF-06A", "TF-06A microSD (push-pull)", "spotify_display:TF-SMD_TF-06A",
         264.16, 127.0, {"1": "SD_D2", "2": "SD_D3", "3": "SD_CMD", "4": "3V3", "5": "SD_CLK", "6": "GND",
                         "7": "SD_D0", "8": "SD_D1", "10": "GND", "11": "GND", "12": "GND", "13": "GND"},
         lcsc="C693844")
row(241.3, 152.4, [(R, "R17", "10k", "3V3", "SD_CMD"), (R, "R18", "10k", "3V3", "SD_D0"),
                   (R, "R19", "10k", "3V3", "SD_D1"), (R, "R20", "10k", "3V3", "SD_D2"),
                   (R, "R21", "10k", "3V3", "SD_D3"), (C, "C11", "100nF", "3V3", "GND"),
                   (C, "C12", "10uF", "3V3", "GND", C0603)])

# --- Status LED with switched supply ------------------------------------------
# Small status dot: placed at the board edge right beside the side button; the case shows it
# through a ~2 mm window (clear insert or thin wall) in the same side wall.
part("Q1", "Transistor_FET:AO3401A", "AO3401A", "Package_TO_SOT_SMD:SOT-23", 38.1, 215.9,
     {"1": "LED_PWR_N", "2": "3V3", "3": "LED_VDD"}, lcsc="C15127")
part("D1", "LED:WS2812B-2020", "WS2812B-2020", "LED_SMD:LED_WS2812B-2020_PLCC4_2.0x2.0mm", 76.2, 215.9,
     {"4": "LED_VDD", "2": "GND", "3": "LED_DIN"}, lcsc="C965555")
row(25.4, 241.3, [(R, "R22", "100k", "3V3", "LED_PWR_N"), (R, "R23", "33", "LED_DIN_MCU", "LED_DIN"),
                  (C, "C13", "100nF", "LED_VDD", "GND")])
flag("LED_VDD", 55.88, 241.3)

# --- AMOLED panel FPC (OSPTEK AM200Q460460LK pin table) -------------------------
panel = {"1": "PANEL_EN", "2": "QSPI_D3", "3": "QSPI_D2", "4": "QSPI_D1", "5": "QSPI_D0", "6": "QSPI_CLK",
         "7": "QSPI_CS", "8": "LCD_RST", "9": "LCD_TE", "10": "GND", "14": "3V3", "15": "VSYS",
         "16": "GND", "17": "CTP_INT", "18": "CTP_RST", "19": "I2C_SCL", "20": "I2C_SDA", "21": "GND",
         "22": "3V3", "23": "3V3"}   # 11, 12, 13, 24 are NC on the panel
part("J3", "Connector_Generic:Conn_01x24", "AMOLED FPC 24p 0.3mm ZIF (part TBD)",
     "spotify_display:FPC-24P_P0.30mm_ZIF_PLACEHOLDER", 127.0, 228.6, panel)   # panel drawing: tail 7.30 mm wide for 24 pins = 0.3 mm pitch; match the demo kit's connector
row(144.78, 241.3, [(R, "R24", "100k", "PANEL_EN", "GND"),     # panel power off until firmware enables it
                    (C, "C14", "10uF", "VSYS", "GND", C0603), (C, "C15", "1uF", "3V3", "GND")])

# --- Test pads ------------------------------------------------------------------
for i, net in enumerate(["UART_TX", "UART_RX", "EN", "BTN", "3V3", "VBAT", "GND"]):
    tp(f"TP{i + 1}", net, 200.66 + i * 10.16, 228.6)

# --- Sourcing (v1 prototype BOM, 2026-11-26) -------------------------------------
# ref -> (MPN, Manufacturer, LCSC, BOM comment). Stock checked on LCSC/JLC the same day.
# Passives are JLC "basic" parts where one exists (no feeder fee). Values above stay the design
# intent; these pin each line to one orderable part. J3 stays empty until the connector is known.
SAMSUNG, UNIROYAL = "Samsung Electro-Mechanics", "UNI-ROYAL"
_line = {
    ("C1", "C2", "C3"): ("CL10A475KA8NQNC", SAMSUNG, "C69335", "25 V X5R: VBUS input must survive a bad charger (U2 IN is rated 28 V)"),
    ("C4", "C8", "C15"): ("CL05A105KA5NQNC", SAMSUNG, "C52923", ""),
    ("C5", "C12", "C14"): ("CL10A106KP8NNNC", SAMSUNG, "C19702", ""),
    ("C6", "C7", "C9"): ("CL10A226MQ8NRNC", SAMSUNG, "C59461", "0603 22 uF keeps ~40% at 3.3 V DC bias; consider 0805 next revision"),
    ("C10", "C11", "C13"): ("CL05B104KO5NNNC", SAMSUNG, "C1525", ""),
    ("D1",): ("WS2812B-2020-V6", "Worldsemi", "C52917434", "WS2812B-2020 (C965555) is out of stock; V6 is the same 2020 package. Check VDD min vs 3.3 V"),
    ("J1",): ("TYPE-C-31-M-12", "Korean Hroparts Elec", "C165948", ""),
    ("J2",): ("S2B-PH-SM4-TB(LF)(SN)", "JST", "C295747", "Check the cell's lead polarity against pin 1 = VBAT before plugging in"),
    ("J3",): ("", "", "", "TBD: copy the 24-pin 0.3 mm FPC connector on the OSPTEK demo kit board"),
    ("L1",): ("WIP252012P-R47ML", SAMSUNG, "C964119", "0.47 uH 1008, Isat 4.6 A, 21 mOhm (TPS63802 needs >= 3 A)"),
    ("Q1",): ("AO3401A", "Alpha & Omega Semiconductor", "C15127", ""),
    ("R1", "R2"): ("0402WGF5101TCE", UNIROYAL, "C25905", ""),
    ("R3",): ("0402WGF1501TCE", UNIROYAL, "C25867", ""),
    ("R4",): ("AC0402FR-073K57L", "YAGEO", "C227040", "UNI-ROYAL 3.57k is out of stock"),
    ("R5",): ("0402WGF3001TCE", UNIROYAL, "C25784", ""),
    ("R6", "R7", "R8", "R9", "R15", "R16", "R17", "R18", "R19", "R20", "R21"): ("0402WGF1002TCE", UNIROYAL, "C25744", ""),
    ("R10", "R11"): ("0402WGF4701TCE", UNIROYAL, "C25900", ""),
    ("R12",): ("0402WGF5113TCE", UNIROYAL, "C64042", ""),
    ("R13",): ("0402WGF9102TCE", UNIROYAL, "C4147", ""),
    ("R14",): ("0402WGF1004TCE", UNIROYAL, "C26083", ""),
    ("R22", "R24"): ("0402WGF1003TCE", UNIROYAL, "C25741", ""),
    ("R23",): ("0402WGF330JTCE", UNIROYAL, "C25105", ""),
    ("R27", "R28"): ("0402WGF220JTCE", UNIROYAL, "C25092", ""),
    ("SW1",): ("MSK12C02", "SHOU HAN", "C431540", "SMD slide switch; confirm which of pins 1-3 is common"),
    ("SW2",): ("TL3340AF160QG", "E-Switch", "C2886925", "Low LCSC stock (801); confirm switched pads 1/3 and actuator side"),
    ("U1",): ("USBLC6-2SC6", "STMicroelectronics", "C7519", ""),
    ("U2",): ("BQ24074RGTR", "Texas Instruments", "C54313", ""),
    ("U3",): ("MAX17048G+T10", "Analog Devices (Maxim)", "C2682616", "Low LCSC stock (595)"),
    ("U4",): ("TPS63802DLAR", "Texas Instruments", "C2845237", ""),
    ("U5",): ("ESP32-S3-WROOM-2-N32R16V", "Espressif", "C42417293", "Low LCSC stock (302); also at DigiKey"),
}
_line[("U6",)] = {
    "v1": ("CSNP4GCR01-AMW", "CS Semiconductor", "C2691596", "v1 512 MB: 0 stock at LCSC on 2026-11-26; source separately and consign to PCBWay"),
    "v2": ("MKDV16GCL-STP", "MK", "C19192127", "v2 2 GB (1850 MB usable), -25..85 C; 437 at LCSC 2026-11-26"),
    "microsd": None,
}[STORAGE]
if MODULE_1U:
    _line[("U5",)] = ("ESP32-S3-WROOM-1U-N16R16VA", "Espressif", "C50033030",
                      "JLCPCB pre-order, 0 stock 2026-11-26 (Espressif custom part; quote requested). U.FL: external stub antenna not on the board BOM")
if VARIANT == "microsd":
    del _line[("U6",)]
    _line[("J4",)] = ("TF-06A", "Korean Hroparts Elec", "C693844", "Push-pull microSD socket, 1.5 mm; card enters from the right board edge, case needs a slot + finger notch")
SOURCING = {ref: v for refs, v in _line.items() for ref in refs}


# ---------------------------------------------------------------- emit

def build():
    lib_syms = {}
    body = []
    pin_positions = []
    for ref, lib_id, value, fp, lcsc, x, y, nets, dnp in parts:
        sym = lib_symbol(lib_id)
        pins = pins_of(sym)
        missing = set(nets) - set(pins)
        if missing:
            raise SystemExit(f"{ref} ({lib_id}): no pins {sorted(missing)}; has {sorted(pins)}")
        if lib_id not in lib_syms:
            emb = copy.deepcopy(sym)
            emb[1] = Q(lib_id)
            emb[:] = [c for c in emb if not (isinstance(c, list) and c[0] == "extends")]
            lib_syms[lib_id] = emb
        hidden_ref = ref.startswith("#")
        inst = ["symbol", ["lib_id", Q(lib_id)], ["at", f"{x:.2f}", f"{y:.2f}", "0"], ["unit", "1"],
                ["exclude_from_sim", "no"], ["in_bom", "no" if hidden_ref else "yes"],
                ["on_board", "no" if hidden_ref else "yes"], ["dnp", "yes" if dnp else "no"], ["uuid", uid()],
                ["property", Q("Reference"), Q(ref), ["at", f"{x:.2f}", f"{y - 2.54:.2f}", "0"], eff(hidden_ref)],
                ["property", Q("Value"), Q(value), ["at", f"{x:.2f}", f"{y + 2.54:.2f}", "0"], eff(hidden_ref)],
                ["property", Q("Footprint"), Q(fp), ["at", f"{x:.2f}", f"{y:.2f}", "0"], eff(True)],
                ["property", Q("Datasheet"), Q(""), ["at", f"{x:.2f}", f"{y:.2f}", "0"], eff(True)]]
        mpn, mfr, lcsc_src, note = SOURCING.get(ref, ("", "", "", ""))
        lcsc = lcsc_src or lcsc
        for name, val in (("MPN", mpn), ("Manufacturer", mfr), ("LCSC", lcsc), ("BOM Comments", note)):
            if val:
                inst.append(["property", Q(name), Q(val), ["at", f"{x:.2f}", f"{y:.2f}", "0"], eff(True)])
        for num in pins:
            inst.append(["pin", Q(num), ["uuid", uid()]])
        inst.append(["instances", ["project", Q(PROJECT), ["path", Q("/" + ROOT), ["reference", Q(ref)], ["unit", "1"]]]])
        body.append(inst)
        for num, (px, py) in pins.items():
            ax, ay = round(x + px, 2), round(y - py, 2)
            pin_positions.append((ax, ay, ref, num))
            net = nets.get(num)
            if net is None:
                body.append(["no_connect", ["at", f"{ax:.2f}", f"{ay:.2f}"], ["uuid", uid()]])
            else:
                body.append(["label", Q(net), ["at", f"{ax:.2f}", f"{ay:.2f}", "0"],
                             eff(justify=["left", "bottom"]), ["uuid", uid()]])
    # two different pins on one point would silently short
    seen = {}
    for ax, ay, ref, num in pin_positions:
        key = (ax, ay)
        if key in seen and seen[key][0] != ref:
            raise SystemExit(f"pin overlap at {key}: {seen[key]} and {(ref, num)}")
        seen[key] = (ref, num)
    sch = ["kicad_sch", ["version", "20231120"], ["generator", Q("eeschema")], ["generator_version", Q("8.0")],
           ["uuid", Q(ROOT)], ["paper", Q("A2")],
           ["title_block", ["title", Q("Spotify Display V2 board")], ["rev", Q("0.1 draft")],
            ["comment", "1", Q("Generated by tools/gen_schematic.py - first draft, not reviewed")],
            ["comment", "2", Q("Variant: " + VARIANT_TITLE)]],
           ["lib_symbols"] + list(lib_syms.values())] + body + [
           ["sheet_instances", ["path", Q("/"), ["page", Q("1")]]]]
    with open(OUT, "w", encoding="utf-8", newline="\n") as f:
        f.write(dump(sch) + "\n")
    print(f"wrote {OUT}: {len([p for p in parts if not p[0].startswith('#')])} parts")


if __name__ == "__main__":
    build()
