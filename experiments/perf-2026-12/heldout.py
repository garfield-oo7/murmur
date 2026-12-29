#!/usr/bin/env python3
"""The finalists, fixed on TUNE clips, on every group of recordings over five audio shifts. Held-out
clips were scored ONCE with this, after the finalists were written down; the saved answer is printed
on later runs unless --again (used to check the number, never to choose)."""
from sets import *
from ordinals import spell

FINALISTS = {
    "F0 today": (None, False),
    "F1 fast, one pass": ([(FAST, "", 1)], True),
    "F2 three passes + word model": (SETS["fast+slow94+DT"], True),
    "F3 four passes + word model": (SETS["fast+slow94+mul+DT"], True),
}
SAVED = os.path.join(WORK, "heldout.json")


def texts(spec, group, model):
    if spec is None: return run([(US, "")], [1], group)
    if len(spec) == 1: return run([spec[0][:2]], [1], group)
    return choose(prepare([p[:2] for p in spec], [p[2] for p in spec], group), model, 0.1, {})


def main():
    model, out = lm.Trigrams(lm.corpus()[0]), {}
    for length, part in GROUPS:
        g = clips(length, part)
        refs, base = {c.id: c.ref for c in g}, None
        for name, (spec, ordinals) in FINALISTS.items():
            t = texts(spec, g, model)
            keys = list(t)
            typed = canonicalize([t[k] for k in keys])
            s = {k: tune.word_errors(spell(x) if ordinals else x, refs[k[1]]) for k, x in zip(keys, typed)}
            per = per_clip(s, g)
            base = base or per
            out[f"{length}/{part}/{name}"] = {"pct": pct(s), "per_shift": [total({i: v for (sh, i), v in s.items() if sh == shift})["right"] for shift in SHIFTS],
                                              "words": sum(n for _, n in per.values()) // len(SHIFTS), **{"gain_" + k: v for k, v in compare(base, per).items()}}
    return out


if __name__ == "__main__":
    if os.path.exists(SAVED) and "--again" not in sys.argv:
        out = json.load(open(SAVED))
    else:
        out = main()
        if not os.path.exists(SAVED):
            json.dump(out, open(SAVED, "w"), indent=1)
    for k, v in out.items():
        print(f"{k:48} {v['pct']:6}%  {v['gain_points']:+.2f} [{v['gain_low']:+.2f}, {v['gain_high']:+.2f}]  clips better {v['gain_better']} worse {v['gain_worse']}  right per shift {v['per_shift']} of {v['words']}")
