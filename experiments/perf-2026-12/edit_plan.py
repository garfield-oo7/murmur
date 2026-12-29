#!/usr/bin/env python3
"""Characters deleted and typed at release, live words into final text, by editing approach. From saved
whole sessions (app_eval.py), TUNE clips. Sleeps follow today's code: 2 ms a delete, 5 ms per 20 typed,
10 ms between, 80 ms at the end if anything was deleted."""
import difflib
import statistics
from common import *


def shared_start(a, b):
    k = 0
    while k < min(len(a), len(b)) and a[k] == b[k]: k += 1
    return [(k, len(a), k, len(b))]


def one_middle(a, b):
    k = shared_start(a, b)[0][0]
    n = 0
    while n < min(len(a), len(b)) - k and a[-1 - n] == b[-1 - n]: n += 1
    return [(k, len(a) - n, k, len(b) - n)]


def word_spans(a, b, join=12):
    """Each changed run of words on its own; runs closer than `join` characters become one."""
    A, B = (__import__("re").findall(r"\s*\S+", t) for t in (a, b))
    pa, pb = ([0] + list(__import__("itertools").accumulate(map(len, x))) for x in (A, B))
    out = []
    for op, i, j, k, l in difflib.SequenceMatcher(None, A, B, autojunk=False).get_opcodes():
        if op == "equal": continue
        if out and pa[i] - out[-1][1] < join: out[-1] = (out[-1][0], pa[j], out[-1][2], pb[l])
        else: out.append((pa[i], pa[j], pb[k], pb[l]))
    return out


if __name__ == "__main__":
    for engine in ("today", "voted"):
        for length in ("short", "long"):
            rows = {}
            for shift in ("pad0", "pad20", ""):
                for e in ((engine, "transcription") if engine == "today" else (engine,)):
                    p = os.path.join(WORK, "app", f"{e}-live-tune-{length}{'-' + shift if shift else ''}-0.json")
                    if os.path.exists(p): rows.update({(shift, k): v for k, v in json.load(open(p)).items()})
            pairs = []
            for r in rows.values():
                settled, pending = r["captionAtRelease"]
                pairs.append(((settled + " " + pending).strip(), r["text"]))
            if engine == "voted" and "--write" in __import__("sys").argv:
                out = os.path.join(WORK, "t3-typing/voted-edits.json")
                was = json.load(open(out)) if length == "long" else []
                json.dump(was + [{"from": a, "to": b} for a, b in pairs if a != b and (length == "long" or len(a) % 4 == 0)], open(out, "w"))
            for name, plan in (("today: all after the first change", shared_start), ("one middle piece", one_middle), ("each changed run of words", word_spans)):
                spans = [plan(a, b) for a, b in pairs]
                gone = [sum(j - i for i, j, *_ in s) for s in spans]
                typed = [sum(l - k for *_, k, l in s) for s in spans]
                q = lambda x: f"{statistics.median(x):.0f} / {sorted(x)[int(.9 * len(x))]}"
                print(f"{engine:6}{length:6} n {len(pairs):3}  {name:34} deleted {q(gone):>10}   typed {q(typed):>10}   pieces {q([len([x for x in s if x[0] != x[1] or x[2] != x[3]]) for s in spans]):>7}   (median / p90)")
