"""Compares two txbench runs (base core vs changed core) and prints a per-transition table.

Usage: python compare.py base.txt head.txt
Fails (exit 1) if any run draws differently: transition drawn, frame count, step-by-step panel hash, virtual time,
whether it ends on the new picture. CPU columns may differ freely; they are reported for ranking.
"""
import sys
from collections import defaultdict

COLS = ["t", "seed", "speed", "drawn", "frames", "hash", "vms", "cpu", "worst", "px", "bm", "bmpx", "ends", "oob"]
DRAWING = ["drawn", "frames", "hash", "vms", "ends", "oob"]


def load(path):
    runs = {}
    with open(path) as f:
        for line in f:
            parts = line.split()
            if len(parts) != len(COLS):
                continue
            row = dict(zip(COLS, parts))
            runs[(row["t"], row["seed"], row["speed"])] = row
    return runs


def main():
    base, head = load(sys.argv[1]), load(sys.argv[2])
    bad = []
    if set(base) != set(head):
        bad.append(f"run sets differ: {len(base)} vs {len(head)}")
    for key in sorted(base, key=lambda k: (float(k[2]), int(k[0]), int(k[1]))):
        if key not in head:
            continue
        b, h = base[key], head[key]
        diff = [c for c in DRAWING if b[c] != h[c]]
        if diff:
            bad.append(f"transition {key[0]} seed {key[1]} speed {key[2]}: " +
                       ", ".join(f"{c} {b[c]} -> {h[c]}" for c in diff))
    # Per transition at speed 1, summed over seeds: host CPU and panel calls, before -> after.
    agg = defaultdict(lambda: [0, 0, 0, 0, 0, 0, 0])
    for key, b in base.items():
        if key[2] != "1.00" or key not in head:
            continue
        h = head[key]
        a = agg[int(key[0])]
        a[0] += int(b["cpu"]); a[1] += int(h["cpu"])
        a[2] = max(a[2], int(b["worst"])); a[3] = max(a[3], int(h["worst"]))
        a[4] += int(b["px"]); a[5] += int(h["px"])
        a[6] = int(b["vms"])
    print(f"{'t':>3} {'virt ms':>7} {'cpu us base':>11} {'cpu us now':>10} {'worst step base':>15} "
          f"{'worst now':>9} {'pixel calls base':>16} {'now':>8}")
    for t in sorted(agg):
        a = agg[t]
        print(f"{t:>3} {a[6]:>7} {a[0]:>11} {a[1]:>10} {a[2]:>15} {a[3]:>9} {a[4]:>16} {a[5]:>8}")
    # 52c1720 fixed a transition that was a duplicate of another. Two indices drawing the very same thing at every
    # step (same seed, speed 1) when neither is a retired slot drawing its twin: fail if this core has more than base.
    def dupes(runs):
        seen = defaultdict(set)
        for (t, seed, speed), r in runs.items():
            if speed == "1.00" and seed == "1" and r["drawn"] == t and 0 <= int(t):
                seen[r["hash"]].add(int(t))
        return sorted(sorted(v) for v in seen.values() if len(v) > 1)
    bd, hd = dupes(base), dupes(head)
    if hd:
        print("identical transitions (same frames at every step):", hd)
    if len(hd) > len(bd):
        bad.append(f"new duplicate transitions: {hd} (base had {bd})")
    not_new = sorted({int(k[0]) for k, r in head.items() if r["ends"] != "1"})
    if not_new:
        print("note: these indices do not end exactly on the new picture (as before, if base agrees):", not_new)
    if bad:
        print(f"\nFAIL: {len(bad)} run(s) draw differently from the base core:")
        for line in bad[:60]:
            print("  " + line)
        sys.exit(1)
    print(f"\nOK: all {len(head)} runs draw exactly as the base core (every step's panel hash matches).")


if __name__ == "__main__":
    main()
