#!/usr/bin/env python3
"""How much "I heard nothing here" may count in the vote. Too much drops real words, which are harder to
notice than wrong ones. As built, without ordinals; TUNE clips."""
import align
from simple_vote import *
from as_built import built
from history_model import from_history


def dropped(typed, ref):
    return sum(op == "D" for op, *_ in align.align(typed, ref))


if __name__ == "__main__":
    model, cache = lm.Trigrams(from_history()), {}
    mid = joined("tune"); load_mid(mid, "tune")
    for name, g, shifts in (("mid", mid, SOME), ("long", clips("long", "tune"), SHIFTS), ("short", clips("short", "tune"), SHIFTS)):
        refs = {c.id: c.ref for c in g}
        def judge(t):
            keys = list(t); typed = canonicalize([t[k] for k in keys])
            return per_clip({k: tune.word_errors(x, refs[k[1]]) for k, x in zip(keys, typed)}, g, shifts), sum(dropped(x, refs[k[1]]) for k, x in zip(keys, typed))
        base, drops = judge(run([(US, "")], [1], g, shifts))
        print(f"{name}: today drops {drops}")
        for nothing in (.5, .4, .3, .2):
            t = built(g, model, shifts, nothing, cache)
            per, drops = judge(t)
            print(f"   nothing {nothing}: {t_interval(base, per)[0]:+.2f} t [{t_interval(base, per)[1]:+.2f}, {t_interval(base, per)[2]:+.2f}]  drops {drops}", flush=True)
