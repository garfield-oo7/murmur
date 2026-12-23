#!/usr/bin/env python3
"""How much of the live text does the final edit retype when nothing had settled by release?

    python3 experiments/perf-2026-12/delay-logs/edit_size.py

The final edit keeps the shared beginning, deletes the rest and types the rest. With nothing settled the
field holds only the live recognizer's words (DictationTranscriber) and the target is SpeechTranscriber's.
Compares cached recognizer outputs on the "tune" clips. Writes edit_size.json; no accuracy is scored.
"""
import json
import os
import statistics
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import common  # noqa: E402
from budget import OUT, edit_ms  # noqa: E402

ids = {c.id: c.length for c in common.clips(part="tune")}
raw = common.recognize(["dt:en-US", "st:en-US"])
order = sorted(ids)
live = common.canonicalize([raw["dt:en-US"][i]["heard"] for i in order])
final = common.canonicalize([raw["st:en-US"][i]["heard"] for i in order])
out = {}
for length in ("short", "long"):
    share, model = [], []
    for i, a, b in zip(order, live, final):
        if ids[i] != length or not a:
            continue
        a = a[0].upper() + a[1:]
        kept = len(os.path.commonprefix([a, b]))
        share.append((len(a) - kept) / len(a))
        model.append(edit_ms(len(a) - kept, len(b) - kept))
    out[length] = {"clips": len(share), "median_share_deleted": round(statistics.median(share), 2),
                   "mean_share_deleted": round(statistics.fmean(share), 2),
                   "identical": sum(s == 0 for s in share), "median_sleep_ms": round(statistics.median(model))}
with open(os.path.join(OUT, "edit_size.json"), "w") as f:
    json.dump(out, f, indent=1)
print(json.dumps(out, indent=1))
