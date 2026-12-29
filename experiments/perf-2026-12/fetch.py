#!/usr/bin/env python3
"""Fills the recognition cache for a list of recognizer@variant sources."""
import sys
import time
import variants
from common import *


def source(name, **kw):
    """{clip id: probe row} for "st:en-US:alt" or "st:en-US:alt@slow94"."""
    rec, _, variant = name.partition("@")
    if not variant:
        return recognize([rec], **kw)[rec]
    return recognize([rec], wavs=variants.make(variant), label=variant, **kw)[rec]


if __name__ == "__main__":
    for name in sys.argv[1:]:
        t = time.time()
        got = source(name, shards=2)
        ids = list(got)
        typed = dict(zip(ids, canonicalize([got[i]["heard"] for i in ids])))
        print(f"{name:28}", *(f"{l} {total(score(typed, clips(l, 'tune')))['right']:>5}" for l in ("short", "long")),
              f"{time.time() - t:.0f}s", flush=True)
