#!/usr/bin/env python3
"""Live settling at speaking speed: how much audio is unsettled at release, and what nudging the
recognizer to settle earlier does to accuracy. Long TUNE clips, all at once (so finish times here are
only indicative; see timing.py)."""
import statistics
import sys
from common import *

RUNS = {
    "today": ("st:en-US", []),
    "guesses on": ("st:en-US:vol", []),
    "fast results": ("st:en-US:vol:fast", []),
    "nudge 2 s": ("st:en-US", ["--nudge", "2"]),
    "nudge 4 s": ("st:en-US", ["--nudge", "4"]),
}
if __name__ == "__main__":
    g = clips("long", "tune")
    import concurrent.futures as cf
    def one(item):
        name, (rec, extra) = item
        return name, recognize([rec], wavs=[c.wav for c in g], mode="stream", extra=extra, shards=2, fresh="--fresh" in sys.argv)[rec]
    with cf.ThreadPoolExecutor(1) as pool:
        for name, rows in pool.map(one, RUNS.items()):
            typed = dict(zip(rows, canonicalize([r["heard"] for r in rows.values()])))
            finals = [r2["at"] / 1000 - r2["e"] for r in rows.values() for r2 in r["results"] if r2["final"]]
            print(f"{name:14} words right {total(score(typed, g))['right']}/{total(score(typed, g))['words']}  unsettled at release "
                  f"{sorted(round(r['tailSeconds'], 1) for r in rows.values())}  finish ms {sorted(round(r['finishMs']) for r in rows.values())}  "
                  f"median lag of settled text {statistics.median(finals):.1f}s", flush=True)
