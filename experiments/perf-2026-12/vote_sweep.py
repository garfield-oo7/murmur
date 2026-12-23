#!/usr/bin/env python3
"""Which sets of passes are worth voting between. TUNE clips, five audio shifts each."""
import sys, time
from ensemble import *

MUL, IN, GB, DT = "st:mul-IN:alt", "st:en-IN:alt", "st:en-GB:alt", "dt:en-US:hints:alt"
SETS = {
    "today (1 pass)": ([(US, "")], [1]),
    "US + slow94": ([(US, ""), (US, "slow94")], [1, .9]),
    "US + slow94 + slow91": ([(US, ""), (US, "slow94"), (US, "slow91")], [1, .9, .9]),
    "US + slow94 + slow88": ([(US, ""), (US, "slow94"), (US, "slow88")], [1, .9, .9]),
    "US + slow94,91,88": ([(US, ""), (US, "slow94"), (US, "slow91"), (US, "slow88")], [1, .8, .8, .8]),
    "US + mul": ([(US, ""), (MUL, "")], [1, .9]),
    "US + mul + slow94": ([(US, ""), (MUL, ""), (US, "slow94")], [1, .8, .9]),
    "US + mul + slow91": ([(US, ""), (MUL, ""), (US, "slow91")], [1, .8, .9]),
    "US + mul + GB": ([(US, ""), (MUL, ""), (GB, "")], [1, .8, .7]),
    "US + DT": ([(US, ""), (DT, "")], [1, .8]),
    "US + mul + DT": ([(US, ""), (MUL, ""), (DT, "")], [1, .9, .7]),
    "US + slow94 + DT": ([(US, ""), (US, "slow94"), (DT, "")], [1, .9, .7]),
    "US + mul + slow94 + DT": ([(US, ""), (MUL, ""), (US, "slow94"), (DT, "")], [1, .8, .8, .5]),
    "US + mul + slow94,91": ([(US, ""), (MUL, ""), (US, "slow94"), (US, "slow91")], [1, .8, .8, .8]),
    "US + mul + slow94,91 + DT": ([(US, ""), (MUL, ""), (US, "slow94"), (US, "slow91"), (DT, "")], [1, .8, .8, .8, .5]),
    "US + mul + slow94,91,88 + DT": ([(US, ""), (MUL, ""), (US, "slow94"), (US, "slow91"), (US, "slow88"), (DT, "")], [1, .8, .8, .8, .8, .5]),
}

if __name__ == "__main__":
    base = {}
    print(f"{'passes':32}{'short':>8}{'long':>8}   gain short [95%]          gain long [95%]")
    for name, (sources, weights) in SETS.items():
        row = []
        for length in ("short", "long"):
            g = clips(length, "tune")
            s = right(run(sources, weights, g), g)
            # One value per clip (errors summed over the shifts), so the interval resamples clips.
            per = {c.id: tuple(map(sum, zip(*(s[sh, c.id] for sh in SHIFTS)))) for c in g}
            base.setdefault(length, per)
            row.append((pct(s), compare(base[length], per, draws=2000)))
        print(f"{name:32}{row[0][0]:>8}{row[1][0]:>8}   " + "   ".join(f"{c['points']:+.2f} [{c['low']:+.2f},{c['high']:+.2f}]" for _, c in row), flush=True)
