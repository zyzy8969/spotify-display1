"""Humanized layout of the V2 board schematic (same circuit as gen_schematic.py, drawn for people).

gen_schematic.py stays the netlist source of truth: this script imports its part list (refs, values,
footprints, pin -> net maps) and only decides *where things go and how they are drawn*:
functional blocks, local wires, power symbols on rails, and labels only between blocks.

Run from the repo root:
    python hardware/pcb/tools/gen_schematic_humanized.py [out.kicad_sch]
Variant (SPOTIFY_PCB_VARIANT = v1 | v2 | microsd, see gen_schematic.py) picks the storage block and the default
output: spotify_display.kicad_sch, spotify_display_v2.kicad_sch or spotify_display_microsd.kicad_sch.
Then prove the circuit did not change (see hardware/pcb/.pcba-workflow/02-humanized/README.md).

Power rails (GND, 3V3, VSYS, VBAT, VBUS) become KiCad power symbols, so their net names lose the
local-label "/" prefix ("/3V3" -> "3V3"). That is the only intended netlist difference.
"""
import copy
import importlib.util
import math
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("gen_schematic", os.path.join(HERE, "gen_schematic.py"))
g = importlib.util.module_from_spec(spec)
spec.loader.exec_module(g)          # defines the circuit (g.parts); build() is not run
Q, find, lib_symbol, uid, dump = g.Q, g.find, g.lib_symbol, g.uid, g.dump

OUT = sys.argv[1] if len(sys.argv) > 1 else os.path.join(g.PCB, g.PROJECT + ".kicad_sch")
POWER_LIB = {"GND": "power:GND", "3V3": "power:+3V3", "VBUS": "power:VBUS", "VSYS": "power:VCC", "VBAT": "power:VCC"}

NETS = {}          # (ref, pin) -> net
PARTS = {}
for ref, lib_id, value, fp, lcsc, x, y, nets, dnp in g.parts:
    PARTS[ref] = dict(lib_id=lib_id, value=value, fp=fp, lcsc=lcsc, nets=nets, dnp=dnp)
    for p, n in nets.items():
        NETS[(ref, p)] = n

U = 2.54


def rnd(v):
    return round(v + 0.0, 2)


# ---------------------------------------------------------------- placement + geometry

PLACE = {}        # ref -> dict(x, y, rot, mirror, text)


def at(ref, x, y, rot=0, mirror=None, text=None):
    """text: 'right' | 'left' | 'above' | 'below' | ((rx, ry, just), (vx, vy, just))"""
    assert ref in PARTS, ref
    PLACE[ref] = dict(x=x, y=y, rot=rot, mirror=mirror, text=text)


def _xf(ref, lx, ly):
    p = PLACE[ref]
    a = math.radians(p["rot"])
    rx = lx * math.cos(a) - ly * math.sin(a)
    ry = lx * math.sin(a) + ly * math.cos(a)
    if p["mirror"] == "y":
        rx = -rx
    elif p["mirror"] == "x":
        ry = -ry
    return rx, ry


_pins_cache = {}


def lib_pins(lib_id):
    """{num: (x, y, angle)} for unit 1 / style 1."""
    if lib_id not in _pins_cache:
        sym = lib_symbol(lib_id)
        pins = {}
        for sub in find(sym, "symbol"):
            m = re.search(r"_(\d+)_(\d+)$", sub[1])
            if int(m.group(1)) not in (0, 1) or int(m.group(2)) not in (0, 1):
                continue
            for pn in find(sub, "pin"):
                a = find(pn, "at")[0]
                pins[str(find(pn, "number")[0][1])] = (float(a[1]), float(a[2]), float(a[3]) if len(a) > 3 else 0.0)
        _pins_cache[lib_id] = pins
    return _pins_cache[lib_id]


def P(ref, num):
    """Absolute pin end (x, y) and outward unit direction (dx, dy) in sheet coordinates."""
    lx, ly, ang = lib_pins(PARTS[ref]["lib_id"])[num]
    rx, ry = _xf(ref, lx, ly)
    a = math.radians(ang + 180)
    dx, dy = _xf(ref, math.cos(a), math.sin(a))
    p = PLACE[ref]
    return (rnd(p["x"] + rx), rnd(p["y"] - ry)), (round(dx), round(-dy))


# ---------------------------------------------------------------- drawing primitives

WIRES = []        # ((x1, y1), (x2, y2))
LABELS = []       # (name, (x, y), dir)
PWRSYMS = []      # (net, (x, y), dir)
TEXTS = []        # (text, (x, y), size, bold)
RECTS = []        # ((x1, y1), (x2, y2))
HANDLED = set()   # (ref, pin)


def pt(token):
    if isinstance(token, tuple) and len(token) == 2 and isinstance(token[0], str):
        HANDLED.add(token)
        return P(*token)[0]
    return (rnd(token[0]), rnd(token[1]))


POLYLINES = []    # resolved at emit time, so a wire may name a part placed later


def W(*tokens):
    """Polyline through pins ('U2', '13') and points (x, y); segments must be orthogonal."""
    for t in tokens:
        if isinstance(t, tuple) and isinstance(t[0], str):
            HANDLED.add(t)
    POLYLINES.append(tokens)


def resolve_polylines():
    for tokens in POLYLINES:
        pts = [pt(t) for t in tokens]
        for a, b in zip(pts, pts[1:]):
            if a == b:
                continue
            assert a[0] == b[0] or a[1] == b[1], f"diagonal wire {a} -> {b} in {tokens}"
            WIRES.append((a, b))


def stub(ref, num, n=1):
    """Wire from the pin outward by n grid steps; returns the end point and direction."""
    (x, y), (dx, dy) = P(ref, num)
    HANDLED.add((ref, num))
    end = (rnd(x + dx * U * n), rnd(y + dy * U * n))
    WIRES.append(((x, y), end))
    return end, (dx, dy)


def PWR(net, where, d=None):
    """Power symbol at a point, or at the end of a pin stub when where = (ref, pin)."""
    if isinstance(where, tuple) and isinstance(where[0], str):
        end, dd = stub(where[0], where[1])
        PWRSYMS.append((net, end, d or dd))
    else:
        PWRSYMS.append((net, pt(where), d or ((0, 1) if net == "GND" else (0, -1))))


def LBL(name, where, d=None, n=1):
    if isinstance(where, tuple) and isinstance(where[0], str):
        end, dd = stub(where[0], where[1], n)
        LABELS.append((name, end, d or dd))
    else:
        LABELS.append((name, pt(where), d))


def NC(ref, num):
    HANDLED.add((ref, num))


def TXT(s, x, y, size=1.27, bold=False):
    TEXTS.append((s, (x, y), size, bold))


def BOX(title, x1, y1, x2, y2, notes=()):
    RECTS.append(((x1, y1), (x2, y2)))
    TXT(title, x1 + 1.27, y1 + 3.81, 2.54, True)
    for i, n in enumerate(notes):
        TXT(n, x1 + 1.27, y2 - 1.6 - 2.2 * (len(notes) - 1 - i), 1.27)


def NET(ref, num):
    return NETS.get((ref, num))


# ================================================================ the drawing
# Every coordinate is a multiple of 1.27 mm.

# ---------------------------------------------------------------- 1  USB-C input + ESD
BOX("1  USB-C in + ESD", 17.78, 20.32, 99.06, 113.03,
    ["[SPEC] USB 2.0 FS: D+/D- as a 90 ohm pair", "[TARGET] U1 within 5 mm of J1"])
at("J1", 40.64, 81.28, mirror="y", text=((33.02, 64.77, "center"), (33.02, 100.33, "center")))
for eh in ("1", "2", "3", "4"):
    stub("J1", eh)
W((26.67, 87.63), (26.67, 95.25), (26.67, 97.79))
PWR("GND", (26.67, 97.79))
PWR("GND", ("J1", "A1B12"), d=(1, 0))
W(("J1", "A4B9"), (54.61, 69.85), (54.61, 58.42), (71.12, 58.42))   # VBUS rail
PWR("VBUS", ("J1", "B4A9"), d=(1, 0))
PWR("GND", ("J1", "B1A12"), d=(1, 0))
NC("J1", "A8"); NC("J1", "B8")
at("R1", 55.88, 74.93, rot=90, text="above")
at("R2", 55.88, 90.17, rot=90, text=((64.77, 87.63, "left"), (64.77, 93.98, "left")))
W(("J1", "A5"), ("R1", "1")); PWR("GND", ("R1", "2"), d=(1, 0))
W(("J1", "B5"), ("R2", "1")); PWR("GND", ("R2", "2"), d=(1, 0))
# D-: both rows joined at x 49.53; D+: both rows joined at x 52.07
W(("J1", "B7"), (49.53, 77.47), (49.53, 82.55))
W(("J1", "A6"), (52.07, 80.01))
W(("J1", "B6"), (52.07, 85.09), (52.07, 80.01))
at("U1", 71.12, 80.01, text=((76.2, 72.39, "left"), (76.2, 92.71, "left")))
W((52.07, 80.01), ("U1", "1"))
W(("J1", "A7"), (49.53, 82.55), ("U1", "3"))
LABELS += [("CC1", (49.53, 74.93), (1, 0)), ("CC2", (49.53, 90.17), (1, 0)),
           ("USB_DP", (53.34, 80.01), (1, 0)), ("USB_DN", (53.34, 82.55), (1, 0))]
W(("U1", "5"), (71.12, 58.42))
PWR("GND", ("U1", "2"))
LBL("USB_DP", ("U1", "6"), n=2)
LBL("USB_DN", ("U1", "4"), n=2)
at("C1", 60.96, 62.23, text="right")
PWR("GND", ("C1", "2"))
pt(("C1", "1"))
at("#FLG01", 54.61, 58.42)
pt(("#FLG01", "1"))
PWRSYMS.append(("VBUS", (71.12, 58.42), (0, -1)))
W((71.12, 58.42), ("U2", "13"))                   # VBUS on to the charger

# ---------------------------------------------------------------- 2  Charger, battery, fuel gauge
BOX("2  Charger (power path) + battery + fuel gauge", 99.06, 20.32, 256.54, 132.08,
    ["[TARGET] U2 / U3 exposed pads: 4+ vias to the GND plane",
     "[TARGET] VBUS, VSYS, VBAT traces >= 0.4 mm (1 A)"])
at("U2", 132.08, 77.47, text=((132.08, 53.34, "center"), (132.08, 101.6, "center")))
for ref, pin, y in (("R3", "12", 63.5), ("R5", "15", 76.2), ("R4", "16", 81.28), ("R6", "1", 86.36)):
    at(ref, 107.95, y, rot=270, text="above1")
    W(("U2", pin), (ref, "1"))
    W((ref, "2"), (101.6, y))
    LABELS.append((NET("U2", pin), (111.76, y), (1, 0)))
W((101.6, 63.5), (101.6, 88.9))
PWR("GND", (101.6, 88.9))
W(("U2", "2"), (114.3, 93.98), (114.3, 96.52))
W(("U2", "3"), (114.3, 96.52), (114.3, 104.14))
at("J2", 124.46, 111.76, mirror="y", text=((124.46, 107.95, "center"), (124.46, 120.65, "center")))
W((106.68, 104.14), (114.3, 104.14), ("U3", "2"))      # VBAT rail
W(("J2", "1"), (134.62, 111.76), (134.62, 104.14))
W(("J2", "2"), (132.08, 114.3), (132.08, 116.84))
PWR("GND", (132.08, 116.84))
at("C3", 106.68, 107.95, text="right")
pt(("C3", "1")); PWR("GND", ("C3", "2"))
at("#FLG04", 114.3, 104.14)
pt(("#FLG04", "1"))
PWRSYMS.append(("VBAT", (106.68, 104.14), (0, -1)))
# right side
W(("U2", "10"), (149.86, 58.42))
W(("U2", "11"), (149.86, 60.96), (149.86, 35.56), (287.02, 35.56))   # VSYS rail
at("#FLG03", 149.86, 35.56)
pt(("#FLG03", "1"))
PWRSYMS.append(("VSYS", (287.02, 35.56), (0, -1)))
at("C2", 157.48, 39.37, text="right")
pt(("C2", "1")); PWR("GND", ("C2", "2"))
PWR("VSYS", ("U2", "6"), d=(1, 0))               # EN1 high = USB500
W(("U2", "5"), (152.4, 78.74), (152.4, 96.52))
W(("U2", "4"), (152.4, 88.9))
W(("U2", "17"), (152.4, 93.98))
W(("U2", "8"), (152.4, 96.52), (152.4, 99.06))
PWR("GND", (152.4, 99.06))
NC("U2", "14")
at("R7", 160.02, 62.23, text="left")
at("R8", 165.1, 58.42, text="right")
W(("U2", "9"), (172.72, 66.04))
pt(("R7", "2"))
PWR("3V3", ("R7", "1"))
W(("U2", "7"), (172.72, 71.12))
W(("R8", "2"), (165.1, 71.12))
PWR("3V3", ("R8", "1"))
LABELS.append(("CHG_N", (172.72, 66.04), (1, 0)))
LABELS.append(("PGOOD_N", (172.72, 71.12), (1, 0)))
# fuel gauge
at("U3", 198.12, 104.14, text=((198.12, 93.98, "center"), (198.12, 116.84, "center")))
W(("U3", "3"), (182.88, 106.68), (182.88, 104.14))
PWR("GND", ("U3", "1"), d=(-1, 0))
W(("U3", "4"), (180.34, 109.22), (180.34, 111.76))
PWR("GND", (180.34, 111.76))
at("C4", 175.26, 107.95, text="left")
pt(("C4", "1")); PWR("GND", ("C4", "2"))
PWR("GND", ("U3", "9"), d=(1, 0))
PWR("GND", ("U3", "6"), d=(1, 0))
W(("U3", "8"), (243.84, 101.6))
W(("U3", "7"), (243.84, 104.14))
W(("U3", "5"), (243.84, 109.22))
for ref, x, y in (("R10", 218.44, 101.6), ("R11", 228.6, 104.14), ("R9", 238.76, 109.22)):
    at(ref, x, 87.63, text="right")
    PWR("3V3", (ref, "1"))
    W((ref, "2"), (x, y))
LABELS.append(("I2C_SDA", (243.84, 101.6), (1, 0)))
LABELS.append(("I2C_SCL", (243.84, 104.14), (1, 0)))
LABELS.append(("FG_ALRT", (243.84, 109.22), (1, 0)))

# ---------------------------------------------------------------- 3  3V3 buck-boost + power switch
BOX("3  3V3 buck-boost + power switch", 276.86, 20.32, 363.22, 132.08,
    ["[SPEC] TI: C5, C6/C7 and L1 tight to U4", "[TARGET] FB divider away from L1"])
at("U4", 314.96, 76.2, rot=90, text=((326.39, 74.93, "left"), (326.39, 77.47, "left")))
at("L1", 314.96, 54.61, rot=90, text="above")
W(("U4", "9"), (312.42, 57.15), (311.15, 57.15), ("L1", "1"))
W(("U4", "7"), (317.5, 57.15), (318.77, 57.15), ("L1", "2"))
LABELS += [("SW1", (312.42, 63.5), (0, -1)), ("SW2", (317.5, 63.5), (0, -1))]
PWR("GND", ("U4", "8"), d=(0, -1))
W((287.02, 35.56), (287.02, 62.23), (309.88, 62.23), ("U4", "10"))
W((287.02, 62.23), ("SW1", "1"))
at("C5", 304.8, 66.04, text="left")
pt(("C5", "1")); PWR("GND", ("C5", "2"))
W(("U4", "6"), (320.04, 59.69), (353.06, 59.69))   # 3V3 rail
PWRSYMS.append(("3V3", (353.06, 59.69), (0, -1)))
at("#FLG05", 341.63, 59.69)
pt(("#FLG05", "1"))
for ref, x in (("C6", 325.12), ("C7", 332.74)):
    at(ref, x, 63.5, text="right")
    pt((ref, "1")); PWR("GND", (ref, "2"))
W(("U4", "2"), (312.42, 90.17), (314.96, 90.17))
W(("U4", "3"), (314.96, 90.17), (314.96, 92.71))
PWR("GND", (314.96, 92.71))
NC("U4", "5")
at("R12", 347.98, 87.63, text="right")
at("R13", 347.98, 99.06, text="right")
W(("R12", "1"), (347.98, 59.69))
W(("U4", "4"), (317.5, 95.25), (347.98, 95.25))
W(("R12", "2"), ("R13", "1"))
LABELS.append(("FB", (325.12, 95.25), (1, 0)))
PWR("GND", ("R13", "2"))
at("SW1", 294.64, 106.68, text=((289.56, 114.3, "center"), (289.56, 116.84, "center")))
W(("U4", "1"), (309.88, 97.79), (294.64, 97.79), ("SW1", "2"))
NC("SW1", "3")
at("R14", 304.8, 101.6, text="right")
pt(("R14", "1"))
PWR("GND", ("R14", "2"))
pt(("SW1", "4"))
LABELS.append(("BUCK_EN", (299.72, 97.79), (0, -1)))

# ---------------------------------------------------------------- 4  ESP32-S3 module
BOX("4  ESP32-S3-WROOM-2 (MCU + BLE)", 104.14, 142.24, 256.54, 228.6,
    ["[SPEC] Espressif: antenna end at the board edge, no copper under it",
     "[TARGET] 22 uF + 100 nF within 3 mm of the 3V3 pin"])
at("U5", 177.8, 190.5, text=((177.8, 160.02, "center"), (177.8, 220.98, "center")))
PWR("GND", ("U5", "1"), d=(-1, 0))
W(("U5", "2"), (158.75, 167.64), (158.75, 154.94), (116.84, 154.94))
PWRSYMS.append(("3V3", (116.84, 154.94), (0, -1)))
for ref, x in (("C9", 132.08), ("C10", 121.92)):
    at(ref, x, 158.75, text="right")
    pt((ref, "1")); PWR("GND", (ref, "2"))
at("R15", 144.78, 166.37, text="right")
at("C8", 139.7, 173.99, text="left")
W(("R15", "1"), (144.78, 154.94))
W(("U5", "3"), (139.7, 170.18))
pt(("R15", "2")); pt(("C8", "1"))
PWR("GND", ("C8", "2"))
LABELS.append(("EN", (154.94, 170.18), (0, -1)))
at("R27", 146.05, 195.58, rot=270, text="above")
at("R28", 133.35, 198.12, rot=270, text="below")
W(("U5", "13"), ("R27", "1"))
W(("U5", "14"), ("R28", "1"))
LABELS.append(("USB_DN_MCU", (163.83, 195.58), (-1, 0)))
LABELS.append(("USB_DP_MCU", (163.83, 198.12), (-1, 0)))
LBL("USB_DN", ("R27", "2"))
LBL("USB_DP", ("R28", "2"))
for pin in ("4", "5", "6", "7", "8", "9", "10", "11", "12", "15",
            "17", "18", "19", "20", "21", "22", "23", "31", "32", "33", "34", "35", "36", "37", "38", "39"):
    LBL(NET("U5", pin), ("U5", pin))
for pin in ("16", "24", "25", "26", "28", "29", "30"):
    NC("U5", pin)
PWR("GND", ("U5", "40"), d=(1, 0))
PWR("GND", ("U5", "41"), d=(1, 0))
at("R16", 210.82, 198.12, text="right")
at("SW2", 226.06, 204.47, mirror="y", text=((228.6, 196.85, "center"), (205.74, 219.71, "left")))
W(("U5", "27"), ("SW2", "1"))
pt(("R16", "2"))
PWR("3V3", ("R16", "1"))
W(("SW2", "3"), (215.9, 204.47), (215.9, 207.01))
PWR("GND", (215.9, 207.01))
for pin in ("2", "4", "5", "6", "7"):
    NC("SW2", pin)
LABELS.append(("BTN", (203.2, 201.93), (0, -1)))

# ---------------------------------------------------------------- 5  AMOLED panel FPC
BOX("5  AMOLED panel (FPC J3)", 33.02, 142.24, 101.6, 233.68,
    ["[TARGET] QSPI <= 30 mm, GND plane under", "the whole bus"])
at("J3", 50.8, 187.96, mirror="y", text=((48.26, 153.67, "center"), (48.26, 156.21, "center")))
for pin in ("2", "3", "4", "5", "6", "7", "8", "9", "17", "18", "19", "20"):
    LBL(NET("J3", pin), ("J3", pin))
for pin in ("10", "16", "21"):
    PWR("GND", ("J3", pin), d=(1, 0))
PWR("3V3", ("J3", "14"), d=(1, 0))
for pin in ("11", "12", "13", "24"):
    NC("J3", pin)
at("R24", 81.28, 163.83, text="right")
W(("J3", "1"), ("R24", "1"))
W((81.28, 160.02), (86.36, 160.02))
LABELS.append(("PANEL_EN", (86.36, 160.02), (1, 0)))
PWR("GND", ("R24", "2"))
at("C14", 78.74, 199.39, text="right")
W(("J3", "15"), (83.82, 195.58))
pt(("C14", "1")); PWR("GND", ("C14", "2"))
PWRSYMS.append(("VSYS", (83.82, 195.58), (0, -1)))
W(("J3", "22"), (60.96, 213.36), (76.2, 213.36))
W(("J3", "23"), (60.96, 215.9), (60.96, 213.36))
at("C15", 71.12, 217.17, text="right")
pt(("C15", "1")); PWR("GND", ("C15", "2"))
PWRSYMS.append(("3V3", (76.2, 213.36), (0, -1)))

# ---------------------------------------------------------------- 6  SD NAND
X6 = 15.24
if g.STORAGE in ("v1", "v2"):
    BOX("6  SD NAND storage (4-bit SDMMC)", 246.38 + X6, 160.02, 398.78, 205.74,
        ["[TARGET] SD bus <= 25 mm, short CLK", "[SPEC] one footprint fits 6x8 (512 MB) and 6.6x8 (2 GB)"])
    at("U6", 279.4 + X6, 187.96, text=((279.4 + X6, 179.07, "center"), (279.4 + X6, 196.85, "center")))
    for pin in ("1", "2", "3", "5", "6", "7"):
        LBL(NET("U6", pin), ("U6", pin))
    W(("U6", "4"), (262.89 + X6, 191.77), (262.89 + X6, 194.31))
    PWR("GND", (262.89 + X6, 194.31))
    W(("U6", "8"), (298.45 + X6, 184.15), (298.45 + X6, 176.53), (388.62, 176.53))
else:
    BOX("6  microSD card socket (4-bit SDMMC)", 246.38 + X6, 160.02, 398.78, 205.74,
        ["[TARGET] SD bus <= 25 mm, short CLK", "[MECH] card enters from the right board edge"])
    at("J4", 279.4 + X6, 187.96, text=((279.4 + X6, 170.18, "center"), (279.4 + X6, 172.72, "center")))
    for pin in ("1", "2", "3", "5", "7", "8"):
        LBL(NET("J4", pin), ("J4", pin))
    xp = 266.7                        # VDD / VSS wired out past the label text
    W(("J4", "4"), (xp, 185.42), (xp, 177.8))
    PWRSYMS.append(("3V3", (xp, 177.8), (0, -1)))
    W(("J4", "6"), (xp, 190.5), (xp, 196.85))
    PWR("GND", (xp, 196.85))
    xs = 309.88                       # shell tabs 10-13 tied together to GND
    W(("J4", "10"), (xs, 177.8), (xs, 180.34), (xs, 195.58), (xs, 198.12), (xs, 200.66))
    W(("J4", "11"), (xs, 180.34))
    W(("J4", "12"), (xs, 195.58))
    W(("J4", "13"), (xs, 198.12))
    PWR("GND", (xs, 200.66))
    W((306.07 + X6, 176.53), (388.62, 176.53))     # 3V3 rail for C11/C12 and the pull-ups
PWRSYMS.append(("3V3", (306.07 + X6, 176.53), (0, -1)))
for ref, x in (("C11", 314.96 + X6), ("C12", 325.12 + X6)):
    at(ref, x, 180.34, text="right")
    pt((ref, "1")); PWR("GND", (ref, "2"))
for i, ref in enumerate(("R17", "R18", "R19", "R20", "R21")):
    x = 347.98 + i * 10.16
    at(ref, x, 180.34, text="right")
    pt((ref, "1"))
    LBL(NET(ref, "2"), (ref, "2"))

# ---------------------------------------------------------------- 7  Status LED
BOX("7  Status LED (switched supply)", 33.02, 238.76, 106.68, 295.91,
    ["[TARGET] D1 at the left board edge, under the case window"])
at("Q1", 66.04, 260.35, mirror="x", text=((71.12, 259.08, "left"), (71.12, 261.62, "left")))
PWR("3V3", ("Q1", "2"))
at("R22", 55.88, 256.54, text="left")
PWR("3V3", ("R22", "1"))
W(("Q1", "1"), (50.8, 260.35))
pt(("R22", "2"))
LABELS.append(("LED_PWR_N", (50.8, 260.35), (-1, 0)))
at("D1", 81.28, 278.13, text=((88.9, 266.70, "left"), (88.9, 285.75, "left")))
W(("Q1", "3"), (68.58, 270.51), ("D1", "4"))
W(("D1", "4"), (91.44, 270.51))
at("C13", 91.44, 274.32, text="right")
pt(("C13", "1")); PWR("GND", ("C13", "2"))
PWR("GND", ("D1", "2"))
NC("D1", "1")
at("R23", 66.04, 278.13, rot=90, text="below")
W(("R23", "2"), ("D1", "3"))
LBL("LED_DIN_MCU", ("R23", "1"))
at("#FLG06", 68.58, 270.51)
pt(("#FLG06", "1"))
LABELS.append(("LED_VDD", (76.2, 270.51), (0, -1)))
LABELS.append(("LED_DIN", (71.12, 278.13), (0, -1)))

# ---------------------------------------------------------------- 8  Test pads + ground flag
BOX("8  Test pads (TX, RX, EN, BOOT, 3V3, VBAT, GND)", 111.76, 238.76, 241.3, 295.91)
for i in range(1, 8):
    ref = f"TP{i}"
    net = NET(ref, "1")
    x = 124.46 + (i - 1) * 15.24
    if net in ("3V3", "VBAT"):
        at(ref, x, 266.7, rot=180, text="right")
        PWR(net, (ref, "1"))
    elif net == "GND":
        at(ref, x, 256.54, text="right")
        PWR("GND", (ref, "1"))
    else:
        at(ref, x, 256.54, text="right")
        LBL(net, (ref, "1"), n=2)
at("#FLG02", 223.52, 274.32)
W(("#FLG02", "1"), (223.52, 276.86))
PWR("GND", (223.52, 276.86))


# ================================================================ emit

def all_pins():
    for ref in PLACE:
        for num in lib_pins(PARTS[ref]["lib_id"]):
            yield ref, num, P(ref, num)[0]


def check_all_pins():
    missing = []
    for ref, part in PARTS.items():
        if ref not in PLACE:
            missing.append(f"{ref} not placed")
            continue
        for num in lib_pins(part["lib_id"]):
            if (ref, num) not in HANDLED and num in part["nets"]:
                missing.append(f"{ref}.{num} ({part['nets'][num]}) not drawn")
    if missing:
        raise SystemExit("\n".join(missing))


def split_wires():
    """Split wires at every point another item touches, so every join is a wire endpoint."""
    points = set()
    for a, b in WIRES:
        points.update([a, b])
    points.update(p for _, _, p in all_pins())
    for _, p, _ in LABELS + PWRSYMS:
        points.add(p)
    out = set()
    for a, b in WIRES:
        cuts = [a, b]
        for p in points:
            if p in (a, b):
                continue
            if a[0] == b[0] == p[0] and min(a[1], b[1]) < p[1] < max(a[1], b[1]):
                cuts.append(p)
            elif a[1] == b[1] == p[1] and min(a[0], b[0]) < p[0] < max(a[0], b[0]):
                cuts.append(p)
        cuts = sorted(set(cuts))
        for s in zip(cuts, cuts[1:]):
            out.add(tuple(sorted(s)))
    return sorted(out)


def verify(wires):
    """Union-find over wires, pins, labels and power symbols; every pin must land on its own net."""
    parent = {}

    def f(x):
        parent.setdefault(x, x)
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    for a, b in wires:
        parent[f(a)] = f(b)
    names = {}
    for name, p, _ in LABELS + PWRSYMS:
        names.setdefault(f(p), set()).add(name)
    pin_at, errors = {}, []
    for ref, num, p in all_pins():
        if p in pin_at and pin_at[p][0] != ref:
            errors.append(f"two pins on one point {p}: {pin_at[p]} {(ref, num)}")
        pin_at[p] = (ref, num)
    groups = {}
    for p, rn in pin_at.items():
        groups.setdefault(f(p), []).append(rn)
    for root, pins in groups.items():
        want = {NETS.get(x) for x in pins}
        got = names.get(root, set())
        if len(want) > 1:
            errors.append(f"short: {pins} -> {want}")
            continue
        (w,) = want
        if w is None:
            if len(pins) > 1 or got:
                errors.append(f"NC pin joined: {pins} {got}")
        elif got != {w}:
            errors.append(f"{pins} named {got or 'nothing'}, want {w}")
    if errors:
        raise SystemExit("\n".join(errors))


def emit():
    resolve_polylines()
    check_all_pins()
    wires = split_wires()
    verify(wires)

    lib_syms, body = {}, []

    def embed(lib_id):
        if lib_id not in lib_syms:
            emb = copy.deepcopy(lib_symbol(lib_id))
            emb[1] = Q(lib_id)
            emb[:] = [c for c in emb if not (isinstance(c, list) and c[0] == "extends")]
            lib_syms[lib_id] = emb

    def prop(name, val, x, y, hide=False, just=None, angle=0):
        e = ["effects", ["font", ["size", "1.27", "1.27"]]]
        if just and just != "center":
            e.append(["justify", just])
        if hide:
            e.append(["hide", "yes"])
        return ["property", Q(name), Q(val), ["at", f"{x:.2f}", f"{y:.2f}", str(angle)], e]

    def text_pos(x, y, mode):
        if isinstance(mode, tuple):
            return mode
        if mode == "left":
            return (x - 2.03, y - 1.27, "right"), (x - 2.03, y + 1.27, "right")
        if mode == "above":
            return (x, y - 3.56, "center"), (x, y - 2.03, "center")
        if mode == "above1":
            return (x - 0.64, y - 2.03, "right"), (x + 0.64, y - 2.03, "left")
        if mode == "below":
            return (x, y + 2.29, "center"), (x, y + 3.81, "center")
        return (x + 2.03, y - 1.27, "left"), (x + 2.03, y + 1.27, "left")

    for ref, pl in PLACE.items():
        part = PARTS[ref]
        lib_id = part["lib_id"]
        embed(lib_id)
        x, y, rot, mir = pl["x"], pl["y"], pl["rot"], pl["mirror"]
        hidden = ref.startswith("#")
        (rx, ry, rj), (vx, vy, vj) = text_pos(x, y, pl["text"])
        fang = 90 if rot in (90, 270) else 0
        if mir == "y":
            flip = {"left": "right", "right": "left", "center": "center"}
            rj, vj = flip[rj], flip[vj]
        inst = ["symbol", ["lib_id", Q(lib_id)], ["at", f"{x:.2f}", f"{y:.2f}", str(rot)]]
        if mir:
            inst.append(["mirror", mir])
        inst += [["unit", "1"], ["exclude_from_sim", "no"], ["in_bom", "no" if hidden or ref.startswith("TP") else "yes"],
                 ["on_board", "no" if hidden else "yes"], ["dnp", "yes" if part["dnp"] else "no"], ["uuid", uid()],
                 prop("Reference", ref, rx, ry, hidden, rj, fang), prop("Value", part["value"], vx, vy, hidden, vj, fang),
                 prop("Footprint", part["fp"], x, y, True, None, fang), prop("Datasheet", "", x, y, True, None, fang)]
        mpn, mfr, lcsc_src, note = g.SOURCING.get(ref, ("", "", "", ""))
        for name, val in (("MPN", mpn), ("Manufacturer", mfr), ("LCSC", lcsc_src or part["lcsc"]), ("BOM Comments", note)):
            if val:
                inst.append(prop(name, val, x, y, True, None, fang))
        for num in lib_pins(lib_id):
            inst.append(["pin", Q(num), ["uuid", uid()]])
        inst.append(["instances", ["project", Q(g.PROJECT), ["path", Q("/" + g.ROOT), ["reference", Q(ref)], ["unit", "1"]]]])
        body.append(inst)
        for num in lib_pins(lib_id):
            if num not in part["nets"]:
                (px, py), _ = P(ref, num)
                body.append(["no_connect", ["at", f"{px:.2f}", f"{py:.2f}"], ["uuid", uid()]])

    for i, (net, (x, y), (dx, dy)) in enumerate(PWRSYMS, 1):
        lib_id = POWER_LIB[net]
        embed(lib_id)
        if net == "GND":
            rot = {(0, 1): 0, (1, 0): 90, (0, -1): 180, (-1, 0): 270}[(dx, dy)]
        else:
            rot = {(0, -1): 0, (-1, 0): 90, (0, 1): 180, (1, 0): 270}[(dx, dy)]
        if dy:
            tx, ty, tj = x, y + dy * 4.45, "center"
        else:
            tx, ty, tj = x + dx * 3.81, y - 1.27, ("left" if dx > 0 else "right")
        ref = f"#PWR{i:03d}"
        body.append(["symbol", ["lib_id", Q(lib_id)], ["at", f"{x:.2f}", f"{y:.2f}", str(rot)], ["unit", "1"],
                     ["exclude_from_sim", "no"], ["in_bom", "yes"], ["on_board", "yes"], ["dnp", "no"], ["uuid", uid()],
                     prop("Reference", ref, x, y, True),
                     prop("Value", net, tx, ty, net == "GND", tj, 90 if rot in (90, 270) else 0),
                     prop("Footprint", "", x, y, True), prop("Datasheet", "", x, y, True),
                     ["pin", Q("1"), ["uuid", uid()]],
                     ["instances", ["project", Q(g.PROJECT), ["path", Q("/" + g.ROOT), ["reference", Q(ref)], ["unit", "1"]]]]])

    for a, b in wires:
        body.append(["wire", ["pts", ["xy", f"{a[0]:.2f}", f"{a[1]:.2f}"], ["xy", f"{b[0]:.2f}", f"{b[1]:.2f}"]],
                     ["stroke", ["width", "0"], ["type", "default"]], ["uuid", uid()]])
    count = {}
    for a, b in wires:
        count[a] = count.get(a, 0) + 1
        count[b] = count.get(b, 0) + 1
    pin_pts = {p for _, _, p in all_pins()}
    for p, c in count.items():
        if c + (1 if p in pin_pts else 0) >= 3:
            body.append(["junction", ["at", f"{p[0]:.2f}", f"{p[1]:.2f}"], ["diameter", "0"],
                         ["color", "0", "0", "0", "0"], ["uuid", uid()]])
    for name, (x, y), d in LABELS:
        ang, just = {(1, 0): (0, "left"), (-1, 0): (180, "right"), (0, -1): (90, "left"), (0, 1): (270, "right")}[d]
        body.append(["label", Q(name), ["at", f"{x:.2f}", f"{y:.2f}", str(ang)],
                     ["effects", ["font", ["size", "1.27", "1.27"]], ["justify", just, "bottom"]], ["uuid", uid()]])
    for s, (x, y), size, bold in TEXTS:
        font = ["font", ["size", f"{size}", f"{size}"]] + ([["bold", "yes"]] if bold else [])
        body.append(["text", Q(s), ["exclude_from_sim", "no"], ["at", f"{x:.2f}", f"{y:.2f}", "0"],
                     ["effects", font, ["justify", "left", "bottom"]], ["uuid", uid()]])
    for (x1, y1), (x2, y2) in RECTS:
        body.append(["rectangle", ["start", f"{x1:.2f}", f"{y1:.2f}"], ["end", f"{x2:.2f}", f"{y2:.2f}"],
                     ["stroke", ["width", "0.254"], ["type", "dash"]], ["fill", ["type", "none"]], ["uuid", uid()]])

    sch = ["kicad_sch", ["version", "20231120"], ["generator", Q("eeschema")], ["generator_version", Q("8.0")],
           ["uuid", Q(g.ROOT)], ["paper", Q("A2")],
           ["title_block", ["title", Q("Spotify Display V2 board")], ["rev", Q("0.2 humanized")],
            ["comment", "1", Q("Drawn by tools/gen_schematic_humanized.py from the gen_schematic.py netlist")],
            ["comment", "2", Q("Power flows left to right on the top row; MCU, panel, storage and LED below")],
            ["comment", "3", Q("Variant: " + g.VARIANT_TITLE)]],
           ["lib_symbols"] + list(lib_syms.values())] + body + [
           ["sheet_instances", ["path", Q("/"), ["page", Q("1")]]]]
    with open(OUT, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(dump(sch) + "\n")
    print(f"wrote {OUT}: {len(PLACE)} symbols, {len(wires)} wires, {len(LABELS)} labels, {len(PWRSYMS)} power symbols")


if __name__ == "__main__":
    emit()
