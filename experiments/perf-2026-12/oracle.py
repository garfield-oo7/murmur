#!/usr/bin/env python3
"""Ceilings on the TUNE clips: what a perfect picker would score, before building any picker.

"any-word": a reference word counts as right if any source has it at that place (upper bound for
word-by-word fusion; insertions are ignored, so it is generous). "n-best": the best whole
alternative per segment, chosen with the answer in hand."""
import itertools
import sys
from align import align
from common import *


def segments(row):
    """[[alternative text, ...] per final result]"""
    out = []
    for r in row["results"]:
        if r["final"]:
            out.append(["".join(x["w"] for x in a) for a in r["alts"]] if "alts" in r else [r["text"]])
    return out


def nbest(row, limit=400):
    """Whole-clip candidates from per-segment alternatives, the recognizer's own choice first."""
    out = [""]
    for alternatives in segments(row):
        out = [a + b for a in out for b in alternatives][:limit]
    return list(dict.fromkeys(out))


def right_words(typed, ref):
    out, k = set(), 0
    for op, r, _ in align(typed, ref):
        if r is not None:
            if op == "=": out.add(k)
            k += 1
    return out, k


if __name__ == "__main__":
    base = "st:en-US:alt"
    recs = [base, "st:en-GB:alt", "st:en-SG:alt", "st:en-AU:alt", "st:en-IN:alt", "st:mul-IN:alt", "dt:en-US:hints:alt"]
    got = recognize(recs)
    for length in ("short", "long"):
        g = clips(length, "tune")
        words = sum(len(tune.score_words(c.ref)) for c in g)
        cands = {(rec, c.id): nbest(got[rec][c.id]) for rec in recs for c in g}
        flat = [t for v in cands.values() for t in v]
        typed = dict(zip(flat, canonicalize(flat)))
        one = {c.id: typed[cands[base, c.id][0]] for c in g}
        print(f"\n{length} tune: {words} words; today {total(score(one, g))['right']}  mean n-best size {sum(len(cands[base, c.id]) for c in g)/len(g):.1f}")
        best = {}
        for rec in recs:
            pick = {c.id: min((typed[t] for t in cands[rec, c.id]), key=lambda t: tune.word_errors(t, c.ref)[0]) for c in g}
            best[rec] = pick
            print(f"  n-best oracle {rec:20} {total(score(pick, g))['right']}")
        def anyword(sources):
            return sum(len(set().union(*(right_words(typed[t], c.ref)[0] for rec in sources for t in cands[rec, c.id][:1]))) for c in g)
        def anyword_nbest(sources):
            return sum(len(set().union(*(right_words(typed[t], c.ref)[0] for rec in sources for t in cands[rec, c.id][:60]))) for c in g)
        for name, sources in (("US+DT", [base, recs[6]]), ("US+mul", [base, recs[5]]), ("US+GB+SG+AU+IN", recs[:5]), ("all 7", recs)):
            print(f"  any-word 1-best {name:16} {anyword(sources)}    with n-best {anyword_nbest(sources)}")
        print(f"  any-word US n-best only {anyword_nbest([base])}")
