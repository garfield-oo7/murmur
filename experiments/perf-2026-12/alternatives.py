#!/usr/bin/env python3
"""Idea b: Apple's alternative transcriptions of ONE pass, picked by confidence, vocabulary and the
user's word model. Each result's alternatives become extra voters. TUNE clips, five shifts."""
from rescore import *


def pieces(row, k):
    """The text with every settled result replaced by its k-th alternative, where it has one."""
    out = []
    for r in row["results"]:
        if r["final"]:
            alts = r.get("alts") or [r["runs"]]
            out.append({"final": True, "runs": alts[k] if k < len(alts) else alts[0]})
    return words({"results": out})


def slots_of(rec, slow, group, shifts=SHIFTS, depth=4):
    for shift in shifts:
        rows = source(rec + ("@" + shift + slow if shift + slow else ""))
        for c in group:
            yield (shift, c.id), network([pieces(rows[c.id], k) for k in range(depth)])


def ready(rec, slow, group, weight, below, vocabulary, shifts=SHIFTS):
    """Candidates only where Apple's own confidence is under `below`; an alternative that makes a
    vocabulary rule fire gets `vocabulary` nats."""
    items, texts = [], []
    for key, slots in slots_of(rec, slow, group, shifts):
        votes = [slot_votes(s, [1] + [weight] * 3, flat=0.3) for s in slots]
        votes = [v if 0 not in s or s[0][2] < below else {s[0][1]: 1.0} for s, v in zip(slots, votes)]
        top, cands = candidates(slots, votes)
        items.append((key, slots, top, cands, len(texts)))
        texts += [render(slots, [sw.get(n, k) for n, k in enumerate(top)]) for sw, _ in cands]
    typed = canonicalize(texts)
    if vocabulary:
        boosted = []
        for key, slots, top, cands, at in items:
            fires = lambda n: typed[at + n].lower() != tune.flatten(texts[at + n]).strip().lower()
            base = fires(0)
            boosted.append((key, slots, top, [(sw, c + (vocabulary if n and fires(n) and not base else 0)) for n, (sw, c) in enumerate(cands)], at))
        items = boosted
    return items, texts, typed


if __name__ == "__main__":
    model = lm.Trigrams(lm.corpus()[0])
    groups = {l: clips(l, "tune") for l in ("short", "long")}
    base = {l: per_clip(right(run([(US, "")], [1], g), g), g) for l, g in groups.items()}
    cache = {}
    for weight, below, vocabulary in ((.3, 1.1, 0), (.3, .8, 0), (.3, .5, 0), (.6, 1.1, 0), (.3, 1.1, 1.0), (.3, .8, 1.0)):
        r = {l: ready(US, "", g, weight, below, vocabulary) for l, g in groups.items()}
        for lw in (0.1, 0.2, 0.35, 0.6):
            cells = []
            for l, g in groups.items():
                s = right(choose(r[l], model, lw, cache), g)
                c = compare(base[l], per_clip(s, g), draws=500)
                cells.append(f"{pct(s):6} {c['points']:+.2f} [{c['low']:+.2f},{c['high']:+.2f}]")
            print(f"alt votes {weight} below {below} vocab {vocabulary} lm {lw:<5}" + "   ".join(cells), flush=True)
