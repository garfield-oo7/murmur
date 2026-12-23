#!/usr/bin/env python3
"""Sound-alike vocabulary terms as extra candidates where the recognizers are unsure, on top of
voting and the word model. TUNE clips, five shifts."""
import sys
from rescore import *
import sound


def terms():
    out = []
    for path in (BUNDLED_VOCABULARY, USER_VOCABULARY):
        with open(path, encoding="utf-8") as f:
            out += tune.vocabulary_terms(f.read())
    return [t for t in dict.fromkeys(out) if len(sound.sounds(t)) >= 3 and len(t.split()) <= 3]


def unsure(slot, votes, limit):
    """The passes disagree, or the main one had doubts."""
    return len(votes) > 1 or (0 in slot and slot[0][2] < limit)


def prepare_with_terms(sources, weights, group, near, scale, limit=0.8, shifts=SHIFTS, known=None):
    ids = [c.id for c in group]
    known = known or terms()
    items, texts = [], []
    for shift in shifts:
        got = [passes(rec, shift, slow, ids) for rec, slow in sources]
        for i in ids:
            slots = network([g[i] for g in got])
            votes = [slot_votes(s, weights) for s in slots]
            top, cands = candidates(slots, votes)
            doubt = [unsure(s, v, limit) for s, v in zip(slots, votes)]
            for at in range(len(slots)):
                for size in (1, 2, 3, 4):
                    span = range(at, at + size)
                    if at + size > len(slots) or not (doubt[at] and doubt[at + size - 1]): continue
                    if sum(doubt[k] for k in span) < size - 1: continue
                    heard = {" ".join(slots[k][n][1] for k in span if n in slots[k]) for n in range(len(sources))} - {""}
                    for term in known:
                        d = min(sound.distance(h, term) for h in heard)
                        if d <= near:
                            swap = {k: None for k in span}
                            swap[at] = ("term", term)
                            cands.append((swap, -scale * d - 0.3))
            raw = []
            for swap, _ in cands:
                raw.append(render_terms(slots, [swap.get(n, k) for n, k in enumerate(top)]))
            items.append(((shift, i), slots, top, cands, len(texts)))
            texts += raw
    return items, texts, canonicalize(texts)


def render_terms(slots, chosen):
    """render(), where a choice may also be a vocabulary term to write as it is spelled."""
    fake = [dict(s) for s in slots]
    for n, k in enumerate(chosen):
        if isinstance(k, tuple):
            fake[n] = {**fake[n], 99: (k[1], k, 1.0)}
    return render(fake, chosen)


def choose_terms(prepared, model, weight, cache):
    import rescore
    keep, rescore.render = rescore.render, render_terms
    try:
        return choose(prepared, model, weight, cache)
    finally:
        rescore.render = keep


if __name__ == "__main__":
    model = lm.Trigrams(lm.corpus()[0])
    P4 = ([(US, ""), (MUL, ""), (US, "slow94"), (DT, "")], [1, .8, .8, .5])
    groups = {l: clips(l, "tune") for l in ("short", "long")}
    base = {l: per_clip(right(run([(US, "")], [1], g), g), g) for l, g in groups.items()}
    for name, sets in (("1 pass", ([(US, "")], [1])), ("4 passes", P4)):
        for near, scale in ((0.0, 5), (0.15, 5), (0.25, 5), (0.25, 10), (0.33, 10)):
            ready = {l: prepare_with_terms(*sets, g, near, scale) for l, g in groups.items()}
            cache = {}
            for weight in (0.1, 0.15, 0.25, 0.4):
                cells = []
                for l, g in groups.items():
                    s = right(choose_terms(ready[l], model, weight, cache), g)
                    c = compare(base[l], per_clip(s, g), draws=500)
                    plain = [k for k in g if k.id[0] == "P"]
                    cells.append(f"{pct(s):6} {c['points']:+.2f} [{c['low']:+.2f},{c['high']:+.2f}]" + (f" plain {pct({k: v for k, v in s.items() if k[1][0] == 'P'})}" if plain else ""))
                print(f"{name:9} near {near:<5} scale {scale:<3} lm {weight:<5}" + "   ".join(cells), flush=True)
