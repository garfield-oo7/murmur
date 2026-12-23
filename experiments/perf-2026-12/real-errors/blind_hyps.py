"""Prints what Murmur types for the tune clips, WITHOUT the references, for a blind text-only reading.

The reading (blind.json: {clip id: [[wrong words copied from the hypothesis, intended words], ...]}) is
then scored by blind_score.py, to learn how many true errors a text-only judge can see at all.
"""
import data  # noqa: F401
import common
import json
import sys

group = [c for c in common.clips(part="tune")]
wavs = [c.wav for c in common.clips()]
raw = common.recognize([sys.argv[1] if len(sys.argv) > 1 else "st:en-US"], wavs=wavs)
rows = next(iter(raw.values()))
key = "text" if "text" in next(iter(rows.values())) else "heard"
typed = dict(zip([c.id for c in group], common.canonicalize([rows[c.id][key] for c in group])))
data.save("blind-hyps.json", typed)
for c in group:
    print(c.id, "|", typed[c.id])
