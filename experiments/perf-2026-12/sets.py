#!/usr/bin/env python3
"""Sets of passes with the user's word model breaking ties. TUNE clips, five shifts."""
from rescore import *

FAST = "st:en-US:alt:fast"
SETS = {
    "US": [(US, "", 1)],
    "fast": [(FAST, "", 1)],
    "fast+US": [(FAST, "", 1), (US, "", .9)],
    "fast+US+mul": [(FAST, "", 1), (US, "", .9), (MUL, "", .8)],
    "fast+US+slow94": [(FAST, "", 1), (US, "", .8), (US, "slow94", .9)],
    "fast+slow94+mul": [(FAST, "", 1), (US, "slow94", .9), (MUL, "", .8)],
    "fast+slow94+DT": [(FAST, "", 1), (US, "slow94", .9), (DT, "", .6)],
    "fast+US+slow94+mul": [(FAST, "", 1), (US, "", .7), (US, "slow94", .8), (MUL, "", .8)],
    "fast+slow94+mul+DT": [(FAST, "", 1), (US, "slow94", .8), (MUL, "", .8), (DT, "", .5)],
    "US+slow94+mul+DT": [(US, "", 1), (US, "slow94", .8), (MUL, "", .8), (DT, "", .5)],
    "fast+fast94+mul": [(FAST, "", 1), (FAST, "slow94", .9), (MUL, "", .8)],
    "fast+fast94+mul+DT": [(FAST, "", 1), (FAST, "slow94", .8), (MUL, "", .8), (DT, "", .5)],
    "fast+slow94+mul+mul94": [(FAST, "", 1), (US, "slow94", .8), (MUL, "", .6), (MUL, "slow94", .5)],
    "fast+US+94+mul+DT": [(FAST, "", 1), (US, "", .7), (US, "slow94", .8), (MUL, "", .8), (DT, "", .5)],
    "fast+US+94+91+mul+DT": [(FAST, "", 1), (US, "", .7), (US, "slow94", .7), (US, "slow91", .7), (MUL, "", .8), (DT, "", .5)],
}


def evaluate(passes_, groups, model, lms, base, caches={}):
    sources, weights = [(r, s) for r, s, _ in passes_], [w for *_, w in passes_]
    out = {}
    for l, g in groups.items():
        ready = prepare(sources, weights, g)
        for weight in lms:
            s = right(choose(ready, model, weight, caches.setdefault("lp", {})), g)
            out[l, weight] = (pct(s), compare(base[l], per_clip(s, g), draws=1000), s)
    return out


if __name__ == "__main__":
    model = lm.Trigrams(lm.corpus()[0])
    groups = {l: clips(l, "tune") for l in ("short", "long")}
    base = {l: per_clip(right(run([(US, "")], [1], g), g), g) for l, g in groups.items()}
    for name, p in SETS.items():
        e = evaluate(p, groups, model, (0.1, 0.2), base)
        print(f"{name:24}" + "   ".join(f"{w}: {e['short', w][0]:6} {e['short', w][1]['points']:+.2f} [{e['short', w][1]['low']:+.2f},{e['short', w][1]['high']:+.2f}] | "
              f"{e['long', w][0]:6} {e['long', w][1]['points']:+.2f} [{e['long', w][1]['low']:+.2f},{e['long', w][1]['high']:+.2f}]" for w in (0.1, 0.2)), flush=True)
