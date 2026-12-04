"""Build the V2 board (hardware/pcb/spotify_display.kicad_pcb) from the schematic netlist.

Run with KiCad's own Python (it has the pcbnew module), from hardware/pcb:
    "C:\\Program Files\\KiCad\\10.0\\bin\\python.exe" tools/gen_pcb.py

Placement follows the owner's Layout E (README "Mechanical") and the stage-03 architecture
(.pcba-workflow/03-arch-layout/architecture.svg). Coordinates below are in mm from the board's
top-left corner; the board is 38 x 39 mm, 4 layers, 0.8 mm.

Stack: F.Cu parts + signals (faces the battery) / In1 GND plane / In2 3V3 plane / B.Cu signals +
GND pour (faces the panel). No copper in the antenna corner on any layer.
Routing is done afterwards by Freerouting (tools/route_pcb.py); this script only places.

Variants (SPOTIFY_PCB_VARIANT, see gen_schematic.py): v1 and v2 share one board (the routed v1 copper; v2 is
made with tools/relink_pcb.py, not here). microsd re-places the right side around the J4 card socket (PLACE_MICROSD)
and writes spotify_display_microsd.kicad_pcb from .pcba-workflow/06-variants/microsd/after.xml.
"""
import os
import sys
import xml.etree.ElementTree as ET

import pcbnew

HERE = os.path.dirname(os.path.abspath(__file__))
PCB = os.path.dirname(HERE)
VARIANT = os.environ.get("SPOTIFY_PCB_VARIANT", "v1")
PROJECT = {"v1": "spotify_display", "v2": "spotify_display_v2", "microsd": "spotify_display_microsd",
           "antenna-out": "spotify_display_antenna_out", "v1-1u": "spotify_display_1u"}[VARIANT]
# antenna-out has v1's schematic unchanged, so it reads v1's netlist
NETLIST = os.path.join(PCB, ".pcba-workflow", "06-variants", "v1" if VARIANT == "antenna-out" else VARIANT,
                       "after.xml")
OUT = sys.argv[1] if len(sys.argv) > 1 else os.path.join(PCB, PROJECT + ".kicad_pcb")
KICAD_FP = r"C:\Program Files\KiCad\10.0\share\kicad\footprints"
OX, OY = 100.0, 100.0          # board top-left in KiCad sheet coordinates
W, H = 38.0, 39.0

# ref: (x, y, rotation_deg). F.Cu side for everything (single-sided assembly).
PLACE = {
    # ESP32-S3-WROOM-2: antenna end flush with the top edge, top-left corner (Layout E)
    "U5": (13.2, 16.4, 0),
    # module support in the 3.7 mm strip left of the module
    "C9": (2.0, 9.0, 90), "C10": (2.0, 11.5, 90), "R15": (2.0, 13.5, 90), "C8": (2.0, 15.5, 90),
    "TP3": (2.0, 17.8, 0), "R27": (2.0, 22.4, 0), "R28": (2.0, 24.0, 0),
    # left edge, below the module: side button then status LED (README: LED just below the button)
    "SW2": (2.4, 29.0, 270), "R16": (5.6, 28.4, 90), "TP4": (5.8, 31.0, 0),
    "D1": (1.7, 34.6, 0), "C13": (1.6, 37.2, 0), "Q1": (6.4, 35.0, 0), "R22": (6.4, 37.8, 0),
    "R23": (3.6, 32.6, 0),
    # bottom centre: USB-C at the edge, ESD beside it, panel FPC just above it
    "J1": (19.0, 34.6, 0), "U1": (10.2, 34.6, 90), "C1": (12.6, 37.6, 0),
    "R1": (10.0, 31.6, 0), "R2": (26.4, 32.4, 90),
    "J3": (19.0, 29.0, 0), "R24": (11.8, 29.6, 90), "C14": (9.2, 27.2, 0), "C15": (25.9, 25.6, 0),
    # SD NAND right of the module, next to its SD pins (GPIO38-42, GPIO2)
    "U6": (26.6, 15.6, 90), "C11": (24.2, 9.6, 0), "C12": (26.6, 9.6, 0),
    "R17": (30.6, 13.8, 90), "R18": (31.8, 13.8, 90), "R19": (33.0, 13.8, 90), "R20": (34.2, 13.8, 90),
    "R21": (35.4, 13.8, 90),
    # power switch on the top edge, right (Layout E); buck-boost right under it
    "SW1": (31.6, 2.6, 180), "R14": (26.4, 5.2, 90),
    "U4": (32.4, 8.6, 0), "L1": (35.8, 8.6, 90), "C5": (29.6, 8.6, 90),
    "C6": (31.8, 11.4, 0), "C7": (35.0, 11.4, 0), "R12": (37.2, 12.6, 90), "R13": (37.2, 14.8, 90),
    # charger + its set resistors, right side
    "U2": (34.0, 21.4, 0), "R3": (36.9, 18.2, 90), "R4": (37.0, 22.0, 90), "R5": (37.0, 24.2, 90),
    "R6": (34.6, 18.2, 0), "C2": (31.0, 20.4, 90), "C3": (31.0, 23.4, 90),
    "R7": (33.0, 24.8, 0), "R8": (34.6, 26.0, 0),
    # fuel gauge + battery connector, bottom right (battery sits offset to that side)
    "U3": (27.0, 27.8, 0), "C4": (27.0, 30.2, 0), "R9": (33.0, 16.6, 90), "R10": (30.6, 16.6, 90),
    "R11": (31.8, 16.6, 90),
    "J2": (33.2, 33.5, 0),
    # test pads
    "TP1": (23.6, 21.8, 0), "TP2": (23.6, 23.8, 0), "TP5": (37.0, 27.0, 0), "TP6": (25.0, 34.6, 0),
    "TP7": (26.6, 37.6, 0),
}

# microSD variant: HRO TF-06A at the right edge, card inserted from the right (J4 rot 90: mouth faces +x).
# The card overhangs the socket mouth by ~9 mm; J4's courtyard covers that zone, so the right side is re-packed:
# buck-boost + charger in the top-right block, SD pull-ups/decoupling between the module and the buck, fuel gauge
# beside the battery plug. Test pads TP1/TP2/TP5 move to the back (B.Cu, bare pads: no assembly) under the card.
# Entries: (x, y, rot) on F.Cu, or (x, y, rot, "B") on B.Cu.
PLACE_MICROSD = {
    "J4": (26.7, 20.7, 90),          # card end ~1.1 mm past the board edge, inside the case wall
    "R14": (26.4, 5.2, 90), "C5": (29.4, 6.8, 90), "U4": (32.2, 6.8, 0), "L1": (35.7, 6.8, 90),
    "C6": (31.4, 9.8, 0), "C7": (34.6, 9.8, 0), "R12": (37.3, 9.9, 90), "R13": (37.3, 12.0, 90),
    "U2": (32.5, 12.75, 0), "C2": (28.9, 11.6, 0), "C3": (28.9, 13.6, 0),
    "R3": (35.6, 11.3, 0), "R4": (35.6, 12.4, 0), "R5": (35.6, 13.5, 0),
    "C15": (27.0, 27.5, 0), "R8": (29.6, 27.5, 0), "R6": (31.8, 27.5, 0), "R7": (34.0, 27.5, 0),
    "C11": (24.1, 8.0, 0), "C12": (26.9, 8.0, 0),
    "R17": (23.5, 10.2, 90), "R18": (24.6, 10.2, 90), "R19": (25.7, 10.2, 90), "R20": (26.8, 10.2, 90),
    "R21": (23.5, 12.5, 90), "R9": (24.6, 12.5, 90), "R10": (25.7, 12.5, 90), "R11": (26.8, 12.5, 90),
    "U3": (27.0, 29.8, 0), "C4": (27.0, 32.0, 0), "R2": (24.6, 32.4, 90),
    "TP1": (31.5, 18.0, 0, "B"), "TP2": (34.0, 18.0, 0, "B"), "TP5": (36.5, 18.0, 0, "B"),
}
if VARIANT == "microsd":
    PLACE = {k: v for k, v in PLACE.items() if k != "U6"}
    PLACE.update(PLACE_MICROSD)

ANTENNA_KEEPOUT = (0.0, 0.0, 23.0, 7.2)      # x1, y1, x2, y2: module antenna end, all layers

# antenna-out: U5 moves up 6.55 mm so the antenna end (the module's top 7.05 mm, above pad 1) hangs past the
# top edge, clear of the board and the panel above it (Espressif's preferred placement). Pads 1/40 then sit
# 0.5 mm from the edge (rule: >= 0.3 mm copper-to-edge). The module-support strip on the left moves up with
# the pins it serves. The keepout shrinks to the strip along the top edge beside and under the overhang.
ANTENNA_OUT_SHIFT = 6.55
if VARIANT == "antenna-out":
    PLACE["U5"] = (13.2, 16.4 - ANTENNA_OUT_SHIFT, 0)
    PLACE.update({"C9": (2.0, 2.6, 90), "C10": (2.0, 5.0, 90), "R15": (2.0, 7.0, 90), "C8": (2.0, 9.0, 90),
                  "TP3": (2.0, 11.3, 0)})
    # beside the overhang only (left of pad 1, right of pad 40); under the module is its own GND area
    ANTENNA_KEEPOUT = [(0.0, 0.0, 3.5, 1.0), (22.9, 0.0, 26.0, 1.0)]

# v1-1u: ESP32-S3-WROOM-1U-N16R16VA (U.FL, external stub antenna; JLCPCB build). Its pads match the WROOM-2's exactly,
# so U5 keeps its place and every other part stays put; the module body is 6.3 mm shorter (no antenna section), which
# frees the strip above it. No printed antenna, so no copper keepout: instead a no-parts zone at the top-left, where the
# stub's mount (bulkhead or pigtail grommet through the case's top wall) and the U.FL cable sit inside the case.
STUB_MOUNT = None
NOTCH = None
if VARIANT == "v1-1u":
    ANTENNA_KEEPOUT = []
    # Owner, 2026-11-26: antenna closer to the top-left corner -> U5 rotated 90 deg CCW into that corner, so its U.FL
    # socket sits ~3 mm from the left edge and ~4 mm from the top, right under the stub's hole in the case top wall.
    # Pads 27/40 end 0.5 mm from the top edge. The module's old left-strip support parts move under its new bottom
    # edge beside the 3V3/EN pins (2, 3), and R27/R28 beside the USB pins (13, 14), which are on that edge now.
    PLACE.update({"U5": (10.7, 10.0, 90),
                  "C9": (3.4, 21.3, 0), "C10": (5.8, 21.3, 0), "R15": (7.8, 21.3, 0), "C8": (9.8, 21.3, 0),
                  "TP3": (12.2, 21.5, 0), "R27": (16.6, 21.3, 90), "R28": (18.3, 21.3, 90)})
    # Owner, 2026-11-26: antenna on the LEFT seen from the screen. F.Cu (this view) faces the battery, so KiCad's view is
    # the back of the keychain and every earlier layout was left-right mirrored against Layout E. Mirror x for this
    # variant: edge parts keep facing their edge (J1 USB-C, J3 panel FPC, SW1 power switch, J2 battery plug keep their
    # rotation; SW2 side button turns 180 to face the other edge); the rest get 180-rot so x-aligned pins keep their
    # neighbours. U5 then goes in the KiCad top-right corner unrotated, which puts its U.FL at that corner (front top-left);
    # its 3V3/EN and USB pins face left, so their parts sit in the strip between U5 and U6.
    _orig = dict(PLACE)
    _keep = {"J1", "J3", "SW1", "J2"}
    PLACE = {r: (W - v[0], v[1], v[2] if r in _keep else (v[2] + 180) % 360 if r == "SW2" else (180 - v[2]) % 360)
             + tuple(v[3:]) for r, v in PLACE.items()}
    # Owner, 2026-11-26: screw-on antenna with only the black rubber showing. An RP-SMA bulkhead (U.FL pigtail, LSR
    # 080-0013) is held by the case in a pocket at the front top-left; the antenna's nut sinks into that pocket. The
    # bulkhead's back end needs a NOTCH in the board corner (KiCad top-right), so U5 and its support parts move 6.2 mm
    # down into the free strip above J3/SW2 (U5's bottom pads end ~0.5 mm above J3's); SW2 nudges 0.4 mm down.
    PLACE.update({"U5": (28.0, 16.7, 0),
                  "C9": (16.6, 8.4, 90), "C10": (16.6, 11.2, 90), "R15": (16.6, 13.2, 90), "C8": (16.6, 15.2, 90),
                  "TP3": (16.4, 17.2, 0), "R27": (16.6, 21.8, 0), "R28": (16.6, 23.4, 0),
                  "SW2": (W - 2.4, 29.4, PLACE["SW2"][2])})
    # Owner, 2026-11-26: side button + status LED on the RIGHT edge seen from the screen (KiCad left edge). The bottom
    # band goes back to v1's original (un-mirrored) spots: SW2/D1 and their parts on the KiCad left edge, USB ESD/CC
    # parts left of J1, battery plug J2 + fuel gauge on the KiCad right; TP5 (3V3) moves into the gap left of J1.
    PLACE.update({r: _orig[r] for r in ("SW2", "R16", "TP4", "D1", "C13", "Q1", "R22", "R23", "U1", "C1", "R1",
                                         "R2", "R24", "C14", "U3", "C4", "J2", "TP6", "TP7")})
    PLACE["TP5"] = (13.0, 34.6, 0)
    PLACE["SW2"] = (_orig["SW2"][0], _orig["SW2"][1] + 0.5, _orig["SW2"][2])   # peg hole clear of R8
    # Owner, 2026-11-27: button + LED higher up the right edge (seen from the screen). Swap the button/LED group with
    # the charger block above it on the KiCad left edge: button group up 9.5 mm (SW2 centred ~mid-edge, LED just
    # below), charger (U2 + its R/C) down 11.8 mm into the old button spot; C14 steps right to clear Q1.
    for r in ("SW2", "R16", "TP4", "R23", "D1", "Q1", "C13", "R22"):
        x, y, rot = PLACE[r][:3]
        PLACE[r] = (x, y - 9.5, rot)
    for r in ("U2", "C2", "C3", "R3", "R4", "R5", "R6", "R7", "R8"):
        x, y, rot = PLACE[r][:3]
        PLACE[r] = (x, y + 11.8, rot)
    PLACE["C14"] = (10.0, 27.4, _orig["C14"][2])
    NOTCH = (W - 10.0, 0.0, W, 6.3)            # x1, y1, x2, y2 cut out of the board (bulkhead + antenna nut pocket)


def mm(v):
    return pcbnew.FromMM(v)


def vec(x, y):
    return pcbnew.VECTOR2I(mm(OX + x), mm(OY + y))


def load_netlist():
    root = ET.parse(NETLIST).getroot()
    comps = {}
    for c in root.find("components"):
        fields = {f.get("name"): (f.text or "") for f in c.find("fields")} if c.find("fields") is not None else {}
        comps[c.get("ref")] = dict(value=c.findtext("value"), footprint=c.findtext("footprint"),
                                   uuid=c.findtext("tstamps"),
                                   fields={k: fields.get(k, "") for k in ("MPN", "Manufacturer", "LCSC", "BOM Comments")})
    pins = {}
    for n in root.find("nets"):
        name = n.get("name")
        for node in n.findall("node"):
            pins[(node.get("ref"), node.get("pin"))] = name
    return comps, pins


def load_fp(libref):
    lib, name = libref.split(":")
    path = os.path.join(PCB, "lib", "spotify_display.pretty") if lib == "spotify_display" \
        else os.path.join(KICAD_FP, lib + ".pretty")
    fp = pcbnew.FootprintLoad(path, name)
    if fp is None:
        raise SystemExit(f"footprint not found: {libref}")
    fp.SetFPID(pcbnew.LIB_ID(lib, name))
    return fp


def rect_poly(zone_outline, x1, y1, x2, y2):
    zone_outline.NewOutline()
    for x, y in ((x1, y1), (x2, y1), (x2, y2), (x1, y2)):
        zone_outline.Append(mm(OX + x), mm(OY + y))


def add_zone(board, layer, net, x1, y1, x2, y2, priority=0):
    z = pcbnew.ZONE(board)
    z.SetLayer(layer)
    z.SetNetCode(net.GetNetCode())
    z.SetAssignedPriority(priority)
    z.SetLocalClearance(mm(0.2))
    z.SetMinThickness(mm(0.15))
    z.SetPadConnection(pcbnew.ZONE_CONNECTION_THERMAL)
    z.SetThermalReliefGap(mm(0.2))
    z.SetThermalReliefSpokeWidth(mm(0.25))
    rect_poly(z.Outline(), x1, y1, x2, y2)
    board.Add(z)
    return z


def main():
    comps, pins = load_netlist()
    missing = set(comps) - set(PLACE)
    extra = set(PLACE) - set(comps)
    if missing or extra:
        raise SystemExit(f"placement table mismatch: missing {sorted(missing)} extra {sorted(extra)}")

    board = pcbnew.NewBoard(OUT)
    board.SetCopperLayerCount(4)
    # In1 is the solid GND reference under every top-side signal: a power-plane layer, so the
    # router never cuts it with traces. In2 stays a signal layer with a 3V3 pour around routes.
    board.SetLayerType(pcbnew.In1_Cu, pcbnew.LT_POWER)
    ds = board.GetDesignSettings()
    ds.SetBoardThickness(mm(0.8))

    nets = {}

    def net(name):
        if name not in nets:
            n = pcbnew.NETINFO_ITEM(board, name)
            board.Add(n)
            nets[name] = n
        return nets[name]

    for ref, c in sorted(comps.items()):
        fp = load_fp(c["footprint"])
        fp.SetReference(ref)
        fp.SetValue(c["value"])
        fp.SetPath(pcbnew.KIID_PATH("/" + c["uuid"]))       # link to the schematic symbol
        fp.SetSheetname("/")
        fp.SetSheetfile(PROJECT + ".kicad_sch")
        for name, val in c["fields"].items():          # sourcing fields, for BOM/CPL exports
            if val:
                f = pcbnew.PCB_FIELD(fp, fp.GetNextFieldOrdinal(), name)
                f.SetText(val)
                f.SetVisible(False)
                f.SetLayer(pcbnew.F_Fab)
                fp.Add(f)
        x, y, rot = PLACE[ref][:3]
        board.Add(fp)
        fp.SetPosition(vec(x, y))
        fp.SetOrientationDegrees(rot)
        if PLACE[ref][3:] == ("B",):
            fp.Flip(fp.GetPosition(), pcbnew.FLIP_DIRECTION_TOP_BOTTOM)
        for pad in fp.Pads():
            name = pins.get((ref, pad.GetNumber()))
            if name:
                pad.SetNet(net(name))
        # silkscreen: at 38 x 39 mm designators can't sit next to their parts at a legible 0.8 mm,
        # and the JLC footprints' default label offsets land on neighbouring parts. Designators live
        # on the assembly (F.Fab) layer; silk keeps pin-1 / polarity marks and outlines.
        fp.Reference().SetVisible(False)

    # outline
    pts = [(0, 0), (W, 0), (W, H), (0, H)]
    if NOTCH:                                   # notch at the top-right corner of this view
        nx1, _, _, ny2 = NOTCH
        pts = [(0, 0), (nx1, 0), (nx1, ny2), (W, ny2), (W, H), (0, H)]
    for (x1, y1), (x2, y2) in zip(pts, pts[1:] + pts[:1]):
        s = pcbnew.PCB_SHAPE(board)
        s.SetShape(pcbnew.SHAPE_T_SEGMENT)
        s.SetLayer(pcbnew.Edge_Cuts)
        s.SetWidth(mm(0.1))
        s.SetStart(vec(x1, y1))
        s.SetEnd(vec(x2, y2))
        board.Add(s)

    # planes: In1 GND, In2 3V3, F/B GND pours (filled after routing)
    add_zone(board, pcbnew.In1_Cu, net("GND"), 0, 0, W, H)
    add_zone(board, pcbnew.In2_Cu, net("3V3"), 0, 0, W, H)
    add_zone(board, pcbnew.B_Cu, net("GND"), 0, 0, W, H)
    add_zone(board, pcbnew.F_Cu, net("GND"), 0, 0, W, H)

    # antenna keepout: no copper, vias, tracks or parts under the module antenna, any layer
    if STUB_MOUNT:
        m = pcbnew.ZONE(board)
        m.SetIsRuleArea(True)
        m.SetLayerSet(pcbnew.LSET.AllCuMask())
        m.SetDoNotAllowTracks(False)
        m.SetDoNotAllowVias(False)
        m.SetDoNotAllowZoneFills(False)
        m.SetDoNotAllowPads(True)
        m.SetDoNotAllowFootprints(True)
        m.SetZoneName("STUB_ANTENNA_MOUNT")
        rect_poly(m.Outline(), *STUB_MOUNT)
        board.Add(m)
    keepouts = ANTENNA_KEEPOUT if isinstance(ANTENNA_KEEPOUT, list) else [ANTENNA_KEEPOUT]
    for i, rect in enumerate(keepouts):
        k = pcbnew.ZONE(board)
        k.SetIsRuleArea(True)
        k.SetLayerSet(pcbnew.LSET.AllCuMask())
        k.SetDoNotAllowTracks(True)
        k.SetDoNotAllowVias(True)
        k.SetDoNotAllowZoneFills(True)
        k.SetDoNotAllowPads(False)
        k.SetDoNotAllowFootprints(False)
        k.SetZoneName("ANTENNA_KEEPOUT" if len(keepouts) == 1 else f"ANTENNA_KEEPOUT_{i}")
        rect_poly(k.Outline(), *rect)
        board.Add(k)

    # 0.35 mm no-track/no-via ring inside the outline: Freerouting can't see the 0.3 mm
    # copper-to-edge rule, but it does respect rule areas exported in the DSN.
    e = 0.35
    rings = [(0, 0, W, e), (0, H - e, W, H), (0, 0, e, H), (W - e, 0, W, H)]
    if NOTCH:                                   # same ring along the notch's two edges
        nx1, _, _, ny2 = NOTCH
        rings += [(nx1 - e, 0, nx1, ny2 + e), (nx1 - e, ny2, W, ny2 + e)]
    for i, (x1, y1, x2, y2) in enumerate(rings):
        r = pcbnew.ZONE(board)
        r.SetIsRuleArea(True)
        r.SetLayerSet(pcbnew.LSET.AllCuMask())
        r.SetDoNotAllowTracks(True)
        r.SetDoNotAllowVias(True)
        r.SetDoNotAllowZoneFills(False)
        r.SetDoNotAllowPads(False)
        r.SetDoNotAllowFootprints(False)
        r.SetZoneName(f"EDGE_KEEPOUT_{i}")
        rect_poly(r.Outline(), x1, y1, x2, y2)
        board.Add(r)

    # board name on the empty panel-side silkscreen
    t = pcbnew.PCB_TEXT(board)
    t.SetLayer(pcbnew.B_SilkS)
    t.SetText("SPOTIFY DISPLAY V2  rev 0.1")
    t.SetTextSize(pcbnew.VECTOR2I(mm(1.0), mm(1.0)))
    t.SetTextThickness(mm(0.15))
    t.SetMirrored(True)
    t.SetPosition(vec(W / 2, 24.0))
    board.Add(t)

    pcbnew.SaveBoard(OUT, board)
    print(f"wrote {OUT}: {len(comps)} footprints, {len(nets)} nets")


if __name__ == "__main__":
    main()
