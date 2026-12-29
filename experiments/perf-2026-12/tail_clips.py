#!/usr/bin/env python3
"""Idea d: what the audio around the end of speech is worth. Each TUNE clip is cut at a set time after
(or before) its last speech, as if the key came up then, and only the last three words are judged.
Only clips with at least 0.3 s of silence after the speech count, so every cut is a real one."""
import array
import math
import wave

from common import *


def level_end(path):
    """End of the last 50 ms within 14 dB of the clip's loud speech, in seconds, and the clip length.
    (Room noise sits 20-25 dB under speech here, so a lower bar just finds the end of the file.)"""
    with wave.open(path) as w:
        s = array.array("h", w.readframes(w.getnframes()))
    step, n = 160, 800
    db = [10 * math.log10(sum(x * x for x in s[i:i + n]) / n + 1) for i in range(0, len(s) - n + 1, step)]
    loud = sorted(db)[int(.95 * len(db))]
    return (max(i for i, d in enumerate(db) if d > loud - 14) * step + n) / 16000, len(s) / 16000


def last_words(typed, ref, n=3):
    """How many of the reference's last n words survive at the end of the typed text."""
    t, r = [[w.strip(".,!?;:").lower() for w in x.split()] for x in (typed, ref)]
    rows = align_tail(t, r)
    return sum(rows[-n:]), min(n, len(r))


def align_tail(t, r):
    d = [[i + j if not i * j else 0 for j in range(len(r) + 1)] for i in range(len(t) + 1)]
    for i in range(1, len(t) + 1):
        for j in range(1, len(r) + 1):
            d[i][j] = min(d[i-1][j] + 1, d[i][j-1] + 1, d[i-1][j-1] + (t[i-1] != r[j-1]))
    i, j, ok = len(t), len(r), [False] * len(r)
    while j:
        if i and d[i][j] == d[i-1][j-1] + (t[i-1] != r[j-1]): ok[j-1] = t[i-1] == r[j-1]; i -= 1; j -= 1
        elif d[i][j] == d[i][j-1] + 1: j -= 1
        else: i -= 1
    return ok


OFFSETS = (-300, -200, -100, -50, 0, 50, 100, 150, 200, 300, None)
if __name__ == "__main__":
    group = clips(part="tune")
    ends = {c.id: level_end(c.wav) for c in group}
    gaps = sorted(length - end for end, length in ends.values())
    print("silence after the last speech in the recordings, s: median %.2f, 10th pct %.2f, least %.2f" % (gaps[len(gaps)//2], gaps[len(gaps)//10], gaps[0]))
    group = [c for c in group if ends[c.id][1] - ends[c.id][0] >= 0.3]
    print(len(group), "clips with 0.3 s or more of silence at the end")
    out = os.path.join(WORK, "variants")
    for off in OFFSETS:
        name = "whole" if off is None else f"cut{off:+d}"
        os.makedirs(f"{out}/{name}", exist_ok=True)
        wavs = []
        for c in group:
            path = f"{out}/{name}/{c.id}.wav"
            if not os.path.exists(path):
                with wave.open(c.wav) as w:
                    p, data = w.getparams(), w.readframes(w.getnframes() if off is None else int(16000 * (ends[c.id][0] + off / 1000)))
                with wave.open(path, "wb") as w: w.setparams(p); w.writeframes(data)
            wavs.append(path)
        rows = recognize(["st:en-US:alt"], wavs=wavs, label=name)["st:en-US:alt"]
        typed = dict(zip(rows, canonicalize([r["heard"] for r in rows.values()])))
        got = [last_words(typed[c.id], c.ref) for c in group]
        s = {l: total(score(typed, [c for c in group if c.length == l])) for l in ("short", "long")}
        print(f"{name:9} last 3 words right {sum(a for a, _ in got)}/{sum(b for _, b in got)}   whole text short {s['short']['right']}/{s['short']['words']}  long {s['long']['right']}/{s['long']['words']}", flush=True)
