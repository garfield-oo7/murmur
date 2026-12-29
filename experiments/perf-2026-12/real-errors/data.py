"""Loads real dictations (stored copy + newer history rows), the sent text for each, and the labels.

`sent` for rows newer than the last weekly tune is matched by fetch_sent.py with tune.py's own match().
Eras (by commit date and by the change in the raw text's style):
  dictation   Apple DictationTranscriber                      up to 5 Dec
  speech      SpeechTranscriber, no live typing               12 Dec to 14 Dec 18:34Z
  current     SpeechTranscriber en-US with live typing on     from 14 Dec 18:34Z
"""
import collections
import json
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from common import WORK, TUNING, tune  # noqa: E402

OUT = os.path.join(WORK, "real-errors")
HISTORY = os.path.join(os.path.dirname(TUNING), "History.jsonl")
EXTRA = os.path.join(OUT, "sent-extra.jsonl")
LIVE_FROM = "2026-12-14T18:34:00Z"
SPEECH_FROM = "2026-12-12T00:00:00Z"
LABELLED_TO = "2026-12-19T20:05:53Z"


def era(date):
    return "current" if date >= LIVE_FROM else "speech" if date >= SPEECH_FROM else "dictation"


def rows():
    merged = {r["date"]: r for r in tune.read_jsonl(HISTORY)}
    merged.update({r["date"]: r for r in tune.read_jsonl(os.path.join(TUNING, "dictations.jsonl"))})
    for r in tune.read_jsonl(EXTRA):
        if r["date"] in merged and not merged[r["date"]].get("sent"):
            merged[r["date"]].update(r)
    out = [merged[k] for k in sorted(merged)]
    for r in out:
        r["era"] = era(r["date"])
    return out


def labels():
    by = collections.defaultdict(list)
    for l in tune.read_jsonl(os.path.join(TUNING, "labels.jsonl")):
        by[l["date"]].append(l)
    return by


def words(text):
    return [w for w in (text or "").split() if tune.norm_word(w)]


def save(name, value):
    os.makedirs(OUT, exist_ok=True)
    with open(os.path.join(OUT, name), "w", encoding="utf-8") as f:
        json.dump(value, f, ensure_ascii=False, indent=1)
