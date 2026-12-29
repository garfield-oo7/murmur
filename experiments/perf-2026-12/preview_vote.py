#!/usr/bin/env python3
"""Can the live preview Murmur already runs (no hints, frequent settling) be the third voter as it is?
TUNE clips, five shifts."""
from sets import *
from ordinals import spell
VOTERS = {"no dictation model": None, "with hints (as scored)": DT, "today's live preview": "dt:en-US:vol:freq"}
if __name__ == "__main__":
    model = lm.Trigrams(lm.corpus()[0])
    groups = {l: clips(l, "tune") for l in ("short", "long")}
    base = {l: per_clip(right(run([(US, "")], [1], g), g), g) for l, g in groups.items()}
    for name, dt in VOTERS.items():
        p = [(FAST, "", 1), (US, "slow94", .9)] + ([(dt, "", .6)] if dt else [])
        e = evaluate(p, groups, model, (0.1,), base)
        print(f"{name:26}" + "   ".join(f"{l} {e[l, .1][0]} {e[l, .1][1]['points']:+.2f} [{e[l, .1][1]['low']:+.2f},{e[l, .1][1]['high']:+.2f}]" for l in groups), flush=True)
