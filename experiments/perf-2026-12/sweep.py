#!/usr/bin/env python3
"""Accuracy of single recognizers, before and after Murmur's vocabulary rules. TUNE recordings only
unless --heldout is given."""
import sys
from common import *

heldout = "--heldout" in sys.argv
recs = [a for a in sys.argv[1:] if not a.startswith("--")]
groups = [g for g in GROUPS if heldout or g[1] == "tune"]
got = recognize(recs)
print(f"{'recognizer':34}" + "".join(f"{l+' '+p:>24}" for l, p in groups))
for rec in recs:
    heard = {i: r["heard"] for i, r in got[rec].items()}
    ids = list(heard)
    typed = dict(zip(ids, canonicalize([heard[i] for i in ids])))
    cells = []
    for l, p in groups:
        g = clips(l, p)
        cells.append(f"{total(score(heard, g))['pct']:>9} → {total(score(typed, g))['pct']:<6} {total(score(typed, g))['right']:>4}")
    print(f"{rec:34}" + "".join(f"{c:>24}" for c in cells))
