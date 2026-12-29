#!/usr/bin/env python3
"""Marks of the macOS double-space full stop in messages where Murmur's final text wasn't applied: ". " over a
letter Murmur never followed with a stop, or a hole of exactly 20 characters (one swallowed key event).
Counts only. Needs real-errors/fetch_sent.py's sent-extra.jsonl for messages newer than the labels."""
import collections, difflib, json, os, re
work = os.environ.get("MURMUR_PERF_DIR", os.path.expanduser("~/scratch/murmur-perf-2026-12-24"))
read = lambda p: [json.loads(l) for l in open(os.path.join(work, p), encoding="utf-8")]
FIXED = "2026-12-20"  # the fix that lets the caret check survive a slow app
words = lambda t: re.findall(r"[a-z0-9']+", t.lower())


def marks(typed, sent):
    blocks = [m for m in difflib.SequenceMatcher(None, typed, sent, autojunk=False).get_matching_blocks() if m.size >= 6]
    out = set()
    for p, q in zip(blocks, blocks[1:]):
        i, j, new = p.a + p.size, q.a, sent[p.b + p.size:q.b]
        if new.startswith(". ") and j - i <= 2 and "." not in typed[i:j]: out.add("full stop over a letter")
        if j - i - len(new) == 20 and new.strip() in ("", "."): out.add("20 characters missing")
    return out


if __name__ == "__main__":
    sent = {r["date"]: r.get("sent") for f in ("data/Tuning/dictations.jsonl", "real-errors/sent-extra.jsonl") for r in read(f)}
    history = read("data/History.jsonl")
    failed = [h for h in history if h["outcome"] == "notInserted" and "field changed" in (h.get("error") or "")]
    since = min(h["date"] for h in failed)
    fine = [h for h in history if h["outcome"] == "inserted" and h["date"] >= since]
    for name, group in (("final text not applied", failed), ("  of those since the 20 December fix", [h for h in failed if h["date"] >= FIXED]), ("applied as usual", fine)):
        seen, usable = collections.Counter(), 0
        for h in group:
            s = sent.get(h["date"])
            if not s or not words(h["text"]) or len(set(words(h["text"])) & set(words(s))) / len(set(words(h["text"]))) < .5: continue
            usable += 1
            found = marks(h["text"], s)
            seen.update(found)
            seen["either"] += bool(found)
        print(f"{name}: {len(group)}, with a usable sent message {usable}, damaged that way {seen['either']} {dict(seen)}")
