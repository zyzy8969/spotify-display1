"""Re-link a placed/routed board to a (re)generated schematic netlist without touching the copper.

Run with KiCad's own Python from hardware/pcb:
    "C:\\Program Files\\KiCad\\10.0\\bin\\python.exe" tools/relink_pcb.py BOARD_IN NETLIST.xml BOARD_OUT

For every footprint, by reference: set the schematic link (symbol UUID), value and sourcing fields from the
netlist; if the netlist names a different footprint, swap it in place (same position/rotation, pad nets from the
netlist). Use it when the schematic is regenerated (new UUIDs) or for a BOM-only variant of a routed board, e.g.
v2 (2 GB SD NAND) = the v1 board with U6 re-linked to the v2 schematic. Zones are refilled; tracks are kept.
U6 on the shared SD NAND footprint carries both 3D models; the one matching the part is shown.
"""
import os
import sys
import xml.etree.ElementTree as ET

import pcbnew

HERE = os.path.dirname(os.path.abspath(__file__))
PCB = os.path.dirname(HERE)
KICAD_FP = r"C:\Program Files\KiCad\10.0\share\kicad\footprints"
FIELDS = ("MPN", "Manufacturer", "LCSC", "BOM Comments")


def load_netlist(path):
    root = ET.parse(path).getroot()
    comps, pins = {}, {}
    for c in root.find("components"):
        fl = c.find("fields")
        fields = {f.get("name"): (f.text or "") for f in fl} if fl is not None else {}
        comps[c.get("ref")] = dict(value=c.findtext("value"), footprint=c.findtext("footprint"),
                                   uuid=c.findtext("tstamps"), fields={k: fields.get(k, "") for k in FIELDS})
    for n in root.find("nets"):
        for node in n.findall("node"):
            pins[(node.get("ref"), node.get("pin"))] = n.get("name")
    sheetfile = os.path.basename(root.find("design").findtext("source") or "")
    return comps, pins, sheetfile


def load_fp(libref):
    lib, name = libref.split(":")
    path = os.path.join(PCB, "lib", "spotify_display.pretty") if lib == "spotify_display" \
        else os.path.join(KICAD_FP, lib + ".pretty")
    fp = pcbnew.FootprintLoad(path, name)
    if fp is None:
        raise SystemExit(f"footprint not found: {libref}")
    fp.SetFPID(pcbnew.LIB_ID(lib, name))
    return fp


def set_fields(fp, c):
    fp.SetValue(c["value"])
    fp.SetPath(pcbnew.KIID_PATH("/" + c["uuid"]))
    for name, val in c["fields"].items():
        f = next((x for x in fp.GetFields() if x.GetName() == name), None)
        if f is None and val:
            f = pcbnew.PCB_FIELD(fp, fp.GetNextFieldOrdinal(), name)
            f.SetVisible(False)
            f.SetLayer(pcbnew.F_Fab)
            fp.Add(f)
        if f is not None:
            f.SetText(val)


def show_model(fp, value):
    """Shared SD NAND footprint: show the 3D model of the fitted part."""
    models = fp.Models()            # SWIG vector: write each element back, iterating gives copies
    if len(models) < 2:
        return
    want = "MKDV16GCL" if "MKDV" in value else "LGA-8_L6.0-W8.0"
    for i in range(len(models)):
        m = models[i]
        m.m_Show = want in m.m_Filename
        models[i] = m


def main(board_in, netlist, board_out):
    comps, pins, sheetfile = load_netlist(netlist)
    board = pcbnew.LoadBoard(board_in)
    nets = {n.GetNetname(): n for n in board.GetNetsByName().values()}
    on_board = {fp.GetReference(): fp for fp in board.GetFootprints()}
    missing = sorted(set(comps) - set(on_board))
    extra = sorted(set(on_board) - set(comps))
    if missing or extra:
        raise SystemExit(f"board/netlist mismatch: not placed {missing}, not in schematic {extra}")
    swapped = []
    for ref, fp in on_board.items():
        c = comps[ref]
        if fp.GetFPIDAsString() != c["footprint"]:
            new = load_fp(c["footprint"])
            new.SetReference(ref)
            new.Reference().SetVisible(fp.Reference().IsVisible())
            new.SetSheetname(fp.GetSheetname())
            new.SetSheetfile(fp.GetSheetfile())
            board.Add(new)
            new.SetPosition(fp.GetPosition())
            new.SetOrientation(fp.GetOrientation())
            board.Remove(fp)
            fp = new
            swapped.append(ref)
        set_fields(fp, c)
        fp.SetSheetfile(sheetfile)
        for pad in fp.Pads():
            name = pins.get((ref, pad.GetNumber()))
            if name and not name.startswith("unconnected-"):
                if name not in nets:
                    n = pcbnew.NETINFO_ITEM(board, name)
                    board.Add(n)
                    nets[name] = n
                pad.SetNet(nets[name])
        if ref == "U6":
            show_model(fp, c["value"])
    pcbnew.ZONE_FILLER(board).Fill(board.Zones())
    pcbnew.SaveBoard(board_out, board)
    print(f"relinked {len(comps)} footprints to {os.path.basename(netlist)}; swapped {swapped or 'none'}; saved {board_out}")


if __name__ == "__main__":
    if len(sys.argv) != 4:
        raise SystemExit(__doc__)
    main(*sys.argv[1:])
