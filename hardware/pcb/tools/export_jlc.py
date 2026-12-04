"""Export a JLCPCB fabrication + assembly package for one board variant.

Run with KiCad's own Python from hardware/pcb, after the board is routed and passes DRC:
    set SPOTIFY_PCB_VARIANT=v1-1u
    "C:\\Program Files\\KiCad\\10.0\\bin\\python.exe" tools/export_jlc.py

Writes into fab/<variant>-jlc/:
  gerbers/ (+ Excellon drill) and <project>-gerbers.zip  -> upload the zip on the JLCPCB quote page
  <project>-bom-jlc.csv   Comment, Designator, Footprint, LCSC Part #  (JLCPCB's column names)
  <project>-cpl-jlc.csv   Designator, Mid X, Mid Y, Layer, Rotation    (mm, top side)
BOM and CPL come from the same footprints, so their designators always match. Bare test pads (TPx) have no
LCSC number and nothing to place, so they are left out of both. Rotations are KiCad's; JLCPCB's placement
review may ask for offsets (check U1-U6, Q1, D1, J1-J3 there).
"""
import csv
import os
import re
import shutil
import subprocess
import sys
from collections import defaultdict

import pcbnew

HERE = os.path.dirname(os.path.abspath(__file__))
PCB = os.path.dirname(HERE)
VARIANT = os.environ.get("SPOTIFY_PCB_VARIANT", "v1")
PROJECT = {"v1": "spotify_display", "v2": "spotify_display_v2", "microsd": "spotify_display_microsd",
           "antenna-out": "spotify_display_antenna_out", "v1-1u": "spotify_display_1u"}[VARIANT]
BOARD = os.path.join(PCB, PROJECT + ".kicad_pcb")
OUT = os.path.join(PCB, "fab", VARIANT + "-jlc")
CLI = os.path.join(os.path.dirname(sys.executable), "kicad-cli.exe")


def field(fp, name):
    for f in fp.GetFields():
        if f.GetName() == name:
            return f.GetText().strip()
    return ""


def refkey(ref):
    m = re.match(r"([A-Z]+)(\d+)", ref)
    return (m.group(1), int(m.group(2))) if m else (ref, 0)


def main():
    gdir = os.path.join(OUT, "gerbers")
    shutil.rmtree(gdir, ignore_errors=True)
    os.makedirs(gdir)
    subprocess.run([CLI, "pcb", "export", "gerbers", "--board-plot-params", "-o", gdir + os.sep, BOARD], check=True)
    subprocess.run([CLI, "pcb", "export", "drill", "--format", "excellon", "--excellon-separate-th",
                    "-o", gdir + os.sep, BOARD], check=True)
    shutil.make_archive(os.path.join(OUT, PROJECT + "-gerbers"), "zip", gdir)

    board = pcbnew.LoadBoard(BOARD)
    org = board.GetDesignSettings().GetAuxOrigin()
    groups = defaultdict(list)
    cpl, skipped, problems = [], [], []
    for fp in board.GetFootprints():
        ref = fp.GetReference()
        lcsc = field(fp, "LCSC")
        if not lcsc:
            (skipped if ref.startswith("TP") else problems).append(ref)
            continue
        if fp.GetLayer() != pcbnew.F_Cu:
            problems.append(ref + " (bottom side)")
        groups[(fp.GetValue(), fp.GetFPID().GetUniStringLibItemName(), lcsc)].append(ref)
        p = fp.GetPosition()
        cpl.append([ref, f"{pcbnew.ToMM(p.x - org.x):.4f}mm", f"{-pcbnew.ToMM(p.y - org.y):.4f}mm",
                    "Top", f"{fp.GetOrientationDegrees() % 360:.0f}"])

    with open(os.path.join(OUT, PROJECT + "-bom-jlc.csv"), "w", newline="", encoding="utf-8") as fh:
        w = csv.writer(fh)
        w.writerow(["Comment", "Designator", "Footprint", "LCSC Part #"])
        for (val, fpn, lcsc), refs in sorted(groups.items(), key=lambda kv: refkey(min(kv[1], key=refkey))):
            w.writerow([val, ",".join(sorted(refs, key=refkey)), fpn, lcsc])
    with open(os.path.join(OUT, PROJECT + "-cpl-jlc.csv"), "w", newline="", encoding="utf-8") as fh:
        w = csv.writer(fh)
        w.writerow(["Designator", "Mid X", "Mid Y", "Layer", "Rotation"])
        w.writerows(sorted(cpl, key=lambda r: refkey(r[0])))
    print(f"wrote {OUT}: {len(cpl)} placed parts in {len(groups)} BOM lines")
    print("left out (bare test pads):", ",".join(sorted(skipped, key=refkey)) or "none")
    if problems:
        raise SystemExit("parts without an LCSC number or not on top: " + ", ".join(sorted(problems)))


if __name__ == "__main__":
    main()
