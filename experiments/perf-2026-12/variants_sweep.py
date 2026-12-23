#!/usr/bin/env python3
"""TUNE accuracy of the main recognizer on altered copies of the recordings."""
import sys
import time
import variants
from common import *

for name in sys.argv[1:] or variants.FILTERS:
    t = time.time()
    got = recognize(["st:en-US:alt"], wavs=variants.make(name), label=name, shards=6)["st:en-US:alt"]
    ids = list(got)
    typed = dict(zip(ids, canonicalize([got[i]["heard"] for i in ids])))
    print(f"{name:10}", *(f"{l} {p} {total(score(typed, clips(l, p)))['right']:>5}" for l, p in GROUPS if p == "tune"),
          f"{time.time() - t:.0f}s", flush=True)
