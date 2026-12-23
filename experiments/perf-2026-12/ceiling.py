#!/usr/bin/env python3
"""Best possible picker: for the slots where passes disagree, choose whatever scores best against the
reference (greedy). An upper bound for any chooser (vote, word model, Apple's language model)."""
from rescore import *
from sets import FAST

SETS = {"US+slow94+mul+DT": [(US, ""), (US, "slow94"), (MUL, ""), (DT, "")],
        "fast+slow94+mul+DT": [(FAST, ""), (US, "slow94"), (MUL, ""), (DT, "")]}
W = [1, .8, .8, .5]
if __name__ == "__main__":
    model = lm.Trigrams(lm.corpus()[0])
    for name, sources in SETS.items():
        for l in ("short", "long"):
            g = clips(l, "tune")
            refs = {c.id: c.ref for c in g}
            p = prepare(sources, W, g)
            best, open_slots, swaps = {}, 0, 0
            for key, slots, top, cands, at in p[0]:
                e = [tune.word_errors(p[2][at + n], refs[key[1]])[0] for n in range(len(cands))]
                gains = sorted(((e[0] - e[n], n) for n in range(1, len(cands)) if e[n] < e[0]), key=lambda x: -x[0])
                taken = {}
                for _, n in gains:
                    sw = cands[n][0]
                    if any(abs(i - j) <= 1 for i in sw for j in taken): continue
                    taken |= sw
                swaps += len(taken); open_slots += sum(len(slot) > 0 and len(c) == 1 for c, _ in cands[1:] for slot in [c])
                best[key] = render(slots, [taken.get(n, k) for n, k in enumerate(top)])
            print(f"{name:20} {l:5} voted {pct(right(run(sources, W, g), g)):6}  +words {pct(right(choose(p, model, .1, {}), g)):6}  "
                  f"perfect picker {pct(right(best, g)):6}  alternatives on offer per clip {open_slots / len(p[0]):.1f}  useful swaps per clip {swaps / len(p[0]):.2f}", flush=True)
