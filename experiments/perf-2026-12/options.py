#!/usr/bin/env python3
"""Every option on one scale: points gained over today's Murmur on the TUNE clips, five audio shifts, for
the report's chart. Saves options.json. Ordinals are left out unless named, so each row is one change."""
from as_built import *
from rescore import IN, MUL


def gain(texts_, group, base, ordinals=False):
    refs, keys = {c.id: c.ref for c in group}, list(texts_)
    s = {k: tune.word_errors(spell(x) if ordinals else x, refs[k[1]]) for k, x in zip(keys, canonicalize([texts_[k] for k in keys]))}
    return pct(s), compare(base, per_clip(s, group))


def options():
    yield "Today", None, False
    yield "Ordinals spelled out", [(US, "", 1)], True
    yield "Faster results, one pass", [(FAST, "", 1)], False
    yield "Indian English", [(IN, "", 1)], False
    yield "Multilingual model", [(MUL, "", 1)], False
    yield "Live preview alone", [(PREVIEW, "", 1)], False
    yield "Two passes and word model", SECOND, False
    yield "Four passes and word model", SETS["fast+slow94+mul+DT"], True


if __name__ == "__main__":
    out, model = [], lm.Trigrams(from_history())
    for length in ("short", "long"):
        g = clips(length, "tune")
        base = per_clip(right(run([(US, "")], [1], g), g), g)
        rows = [(n, texts(s, g, model) if s else run([(US, "")], [1], g), o) for n, s, o in options()]
        voted = {}
        for spec, some in ((SECOND + [(PREVIEW, "", .6)], [c for c in g if seconds(c) <= 8]), (SECOND, [c for c in g if seconds(c) > 8])):
            if some: voted.update(texts(spec, some, model))
        rows.append(("Voting, as built", voted, True))
        for name, t, o in rows:
            p, c = gain(t, g, base, o)
            out.append({"length": length, "name": name, "pct": p, **{k: c[k] for k in ("points", "low", "high", "better", "worse")}})
            print(f"{length:5} {name:28} {p:6}%  {c['points']:+.2f} [{c['low']:+.2f}, {c['high']:+.2f}]  clips better {c['better']} worse {c['worse']}", flush=True)
    json.dump(out, open(os.path.join(WORK, "options.json"), "w"), indent=1)
