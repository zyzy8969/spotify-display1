"""Autoroute the placed V2 board with Freerouting, then fill the copper zones.

Run with KiCad's own Python from hardware/pcb, after tools/gen_pcb.py:
    "C:\\Program Files\\KiCad\\10.0\\bin\\python.exe" tools/route_pcb.py [passes]

Flow: drop the F/B GND pours (they would block the router), export Specctra DSN, run Freerouting
headless with analytics off, import the session, put the pours back, fill every zone, save.
The inner planes (In1 GND, In2 3V3) stay in the DSN so the router drops vias into them.
"""
import os
import json
import subprocess
import sys

import pcbnew

HERE = os.path.dirname(os.path.abspath(__file__))
PCB = os.path.dirname(HERE)
# SPOTIFY_PCB_VARIANT=microsd routes spotify_display_microsd.kicad_pcb (v1/v2 share the already-routed v1 board)
VARIANT = os.environ.get("SPOTIFY_PCB_VARIANT", "v1")
BOARD = os.path.join(PCB, {"v1": "spotify_display", "v2": "spotify_display_v2",
                           "microsd": "spotify_display_microsd",
                           "antenna-out": "spotify_display_antenna_out",
                           "v1-1u": "spotify_display_1u"}[VARIANT] + ".kicad_pcb")
WORK = os.path.join(PCB, ".pcba-workflow", "03-arch-layout", "routing") if VARIANT == "v1"     else os.path.join(PCB, ".pcba-workflow", "06-variants", VARIANT, "routing")
FR = r"C:\Users\Zyan\tools\freerouting"
PASSES = sys.argv[1] if len(sys.argv) > 1 else "60"
# SPOTIFY_ROUTE_3V3=1 also lifts the In2 3V3 pour before routing, so Freerouting wires every 3V3 pin with real
# tracks instead of trusting the plane (its own In2 tracks can cut the plane into islands and leave a 3V3 pin
# unconnected). The pour is put back afterwards on top of those tracks.
STRIP_LAYERS = (pcbnew.F_Cu, pcbnew.B_Cu) + ((pcbnew.In2_Cu,) if os.environ.get("SPOTIFY_ROUTE_3V3") else ())


def java():
    jre = os.path.join(FR, "jre")
    sub = [d for d in os.listdir(jre) if os.path.isdir(os.path.join(jre, d))][0]
    return os.path.join(jre, sub, "bin", "java.exe")


def main():
    os.makedirs(WORK, exist_ok=True)
    board = pcbnew.LoadBoard(BOARD)

    # remember and remove the outer-layer pours
    outer = []
    for z in list(board.Zones()):
        if not z.GetIsRuleArea() and z.GetLayer() in STRIP_LAYERS:
            o = z.Outline().Outline(0)
            outer.append(dict(layer=z.GetLayer(), net=z.GetNetname(),
                              pts=[(o.CPoint(k).x, o.CPoint(k).y) for k in range(o.PointCount())]))
            board.Remove(z)

    dsn = os.path.join(WORK, "board.dsn")
    ses = os.path.join(WORK, "board.ses")
    if os.path.exists(ses):
        os.remove(ses)
    if not pcbnew.ExportSpecctraDSN(board, dsn):
        raise SystemExit("DSN export failed")

    env = dict(os.environ, FREEROUTING__USAGE_AND_DIAGNOSTIC_DATA__DISABLE_ANALYTICS="true",
               FREEROUTING__GUI__ENABLED="false")
    cmd = [java(), "-jar", os.path.join(FR, "freerouting-2.6.0.jar"), "-de", dsn, "-do", ses, "-mp", PASSES,
           "--gui.enabled=false", "--usage_and_diagnostic_data.disable_analytics=true"]
    print(" ".join(cmd))
    with open(os.path.join(WORK, "freerouting.log"), "w", encoding="utf-8") as log:
        r = subprocess.run(cmd, stdout=log, stderr=subprocess.STDOUT, env=env, timeout=1800)
    if r.returncode != 0 or not os.path.exists(ses):
        raise SystemExit(f"freerouting failed ({r.returncode}); see {WORK}/freerouting.log")

    finish(board, ses, outer)


def finish(board, ses, outer):
    """Import the routed session and save; post-processing runs in a fresh process because
    KiCad 10's Python cannot reload a board in the process that just imported a session."""
    if not pcbnew.ImportSpecctraSES(board, ses):
        raise SystemExit("SES import failed")
    pcbnew.SaveBoard(BOARD, board)
    with open(os.path.join(WORK, "outer_zones.json"), "w") as fh:
        json.dump(outer, fh)
    r = subprocess.run([sys.executable, os.path.abspath(__file__), "-", "--post"])
    if r.returncode:
        raise SystemExit("post-processing failed")


def post():
    """Widen necked traces, restore the F/B GND pours, fill every zone, save."""
    board = pcbnew.LoadBoard(BOARD)
    # Freerouting necks traces down to 0.075 mm into the 0.3 mm-pitch FPC pads; the fab minimum
    # is 0.1 mm and the pads leave room for it, so widen any such segment (DRC re-checks clearance).
    for t in board.GetTracks():
        if t.Type() != pcbnew.PCB_VIA_T and t.GetWidth() < pcbnew.FromMM(0.1):
            t.SetWidth(pcbnew.FromMM(0.1))
    with open(os.path.join(WORK, "outer_zones.json")) as fh:
        outer = json.load(fh)
    for z in outer:
        nz = pcbnew.ZONE(board)
        nz.SetLayer(z["layer"])
        nz.SetNetCode(board.GetNetcodeFromNetname(z["net"]))
        nz.SetLocalClearance(pcbnew.FromMM(0.2))
        nz.SetMinThickness(pcbnew.FromMM(0.15))
        nz.SetThermalReliefGap(pcbnew.FromMM(0.2))
        nz.SetThermalReliefSpokeWidth(pcbnew.FromMM(0.25))
        nz.Outline().NewOutline()
        for x, y in z["pts"]:
            nz.Outline().Append(int(x), int(y))
        board.Add(nz)
    pcbnew.ZONE_FILLER(board).Fill(board.Zones())
    pcbnew.SaveBoard(BOARD, board)
    print(f"routed and filled; saved {BOARD}")

if __name__ == "__main__":
    if len(sys.argv) > 2 and sys.argv[2] == "--post":
        post()
    elif len(sys.argv) > 2 and sys.argv[2] == "--import-only":
        # reuse an existing session (e.g. after a crash) without re-routing
        b = pcbnew.LoadBoard(BOARD)
        keep = []
        for z in list(b.Zones()):
            if not z.GetIsRuleArea() and z.GetLayer() in (pcbnew.F_Cu, pcbnew.B_Cu):
                o = z.Outline().Outline(0)
                keep.append(dict(layer=z.GetLayer(), net=z.GetNetname(),
                                 pts=[(o.CPoint(k).x, o.CPoint(k).y) for k in range(o.PointCount())]))
                b.Remove(z)
        finish(b, os.path.join(WORK, "board.ses"), keep)
    else:
        main()
