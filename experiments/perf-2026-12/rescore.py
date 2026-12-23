#!/usr/bin/env python3
"""Voting plus the user's own word model: every slot where the passes disagree offers its other words,
each is typed out through the vocabulary rules, and a swap is kept when votes and word model
together prefer it. TUNE clips, five shifts."""
import itertools
import math
import sys

import lm
from ensemble import *
from vote import network, render, slot_votes

MUL, IN, GB, DT = "st:mul-IN:alt", "st:en-IN:alt", "st:en-GB:alt", "dt:en-US:hints:alt"


def sentence_logp(model, text):
    """(log probability, words): the word count lets a bonus undo the model's taste for short text."""
    t = ["<s>", "<s>"] + lm.tokens(text) + ["</s>"]
    return sum(model.logp(t[i - 2], t[i - 1], t[i]) for i in range(2, len(t))), len(t) - 3


def candidates(slots, votes):
    """[(choices)] the voted text first, then one swap at a time, neighbours swapped together too."""
    top = [max(v, key=v.get) for v in votes]
    open_slots = {i: [k for k in v if k != top[i]] for i, v in enumerate(votes) if len(v) > 1}
    out = [({}, 0.0)]
    def cost(i, k): return math.log(votes[i][k] / votes[i][top[i]])
    for i, others in open_slots.items():
        out += [({i: k}, cost(i, k)) for k in others]
        if i + 1 in open_slots:
            out += [({i: a, i + 1: b}, cost(i, a) + cost(i + 1, b)) for a in others for b in open_slots[i + 1]]
    return top, out


def prepare(sources, weights, group, shifts=SHIFTS, **kw):
    """Every candidate typed out once, so weights of the word model can be swept cheaply."""
    ids = [c.id for c in group]
    items, texts = [], []
    for shift in shifts:
        got = [passes(rec, shift, slow, ids) for rec, slow in sources]
        for i in ids:
            slots = network([g[i] for g in got])
            votes = [slot_votes(s, weights, **kw) for s in slots]
            top, cands = candidates(slots, votes)
            raw = [render(slots, [swap.get(n, k) for n, k in enumerate(top)]) for swap, _ in cands]
            items.append(((shift, i), slots, top, cands, len(texts)))
            texts += raw
    typed = canonicalize(texts)
    return items, texts, typed


def choose(prepared, model, weight, cache, bonus=0.0):
    out, items = {}, prepared
    for key, slots, top, cands, at in items[0]:
        def lp(n):
            t = items[2][at + n]
            if t not in cache: cache[t] = sentence_logp(model, t)
            return cache[t][0] + bonus * cache[t][1]
        base = lp(0)
        gains = sorted(((cost + weight * (lp(n) - base), swap) for n, (swap, cost) in enumerate(cands) if n), key=lambda x: -x[0])
        taken = {}
        for gain, swap in gains:
            if gain <= 0: break
            # Swaps next to each other were tried as a pair; don't combine untested neighbours.
            if any(abs(i - j) <= 1 for i in swap for j in taken): continue
            taken |= swap
        out[key] = render(slots, [taken.get(n, k) for n, k in enumerate(top)])
    return out


def per_clip(scores, group, shifts=SHIFTS):
    return {c.id: tuple(map(sum, zip(*(scores[sh, c.id] for sh in shifts)))) for c in group}


if __name__ == "__main__":
    model = lm.Trigrams(lm.corpus()[0])
    P4 = ([(US, ""), (MUL, ""), (US, "slow94"), (DT, "")], [1, .8, .8, .5])
    P6 = ([(US, ""), (MUL, ""), (US, "slow94"), (US, "slow91"), (US, "slow88"), (DT, "")], [1, .8, .8, .8, .8, .5])
    groups = {l: clips(l, "tune") for l in ("short", "long")}
    base = {l: per_clip(right(run([(US, "")], [1], g), g), g) for l, g in groups.items()}
    for name, (sources, weights) in {"4 passes": P4, "6 passes": P6}.items():
        ready = {l: prepare(sources, weights, g) for l, g in groups.items()}
        cache = {}
        for bonus in (0, 3, 5, 7):
            for weight in (0.1, 0.2, 0.3, 0.45):
                cells = []
                for l, g in groups.items():
                    s = right(choose(ready[l], model, weight, cache, bonus), g)
                    c = compare(base[l], per_clip(s, g), draws=500)
                    cells.append(f"{pct(s):6} {c['points']:+.2f} [{c['low']:+.2f},{c['high']:+.2f}]")
                print(f"{name:10} bonus {bonus} lm {weight:<5}" + "   ".join(cells), flush=True)
