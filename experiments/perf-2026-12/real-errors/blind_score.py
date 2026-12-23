"""How many true errors can a text-only judge see? Scores blind.json against the tune references.

Flagged words are located in the hypothesis; an error span counts as seen when a flag overlaps it (for
a pure deletion, when a flag touches a neighbouring word). Gives recall and precision per length.
"""
import collections
import json
import os

import data
import common
from data import tune
from align import align

flags = json.load(open(os.path.join(data.OUT, "blind.json")))
typed = json.load(open(os.path.join(data.OUT, "blind-hyps.json")))
out = {}
for length in ("short", "long"):
    c = collections.Counter()
    for clip in common.clips(length, "tune"):
        hyp = tune.score_words(typed[clip.id])
        marked = set()
        for heard, _ in flags.get(clip.id, []):
            w = tune.score_words(heard)
            at = next((i for i in range(len(hyp)) if hyp[i:i + len(w)] == w), None)
            if at is None:
                raise SystemExit(f"{clip.id}: flag not in text: {heard}")
            marked |= set(range(at, at + len(w)))
            c["flags"] += 1
        j, spans, cur = 0, [], None
        for op, _, h in align(typed[clip.id], clip.ref):
            c[op] += 1
            here = j
            if h is not None:
                j += 1
            if op == "=":
                cur = None
                continue
            if cur is None:
                cur = {"n": 0, "at": set()}
                spans.append(cur)
            cur["n"] += 1
            cur["at"] |= {here} if h is not None else {here - 1, here}
        wrong = set().union(*[s["at"] for s in spans]) if spans else set()
        c["error spans"] += len(spans)
        c["error words"] += sum(s["n"] for s in spans)
        c["seen spans"] += sum(bool(s["at"] & marked) for s in spans)
        c["seen words"] += sum(s["n"] for s in spans if s["at"] & marked)
        for heard, _ in flags.get(clip.id, []):
            w = tune.score_words(heard)
            at = next(i for i in range(len(hyp)) if hyp[i:i + len(w)] == w)
            c["true flags"] += bool(wrong & set(range(at, at + len(w))))
        c["reference words"] += len(tune.score_words(clip.ref))
    out[length] = dict(c, span_recall=round(c["seen spans"] / c["error spans"], 3),
                       word_recall=round(c["seen words"] / c["error words"], 3), precision=round(c["true flags"] / c["flags"], 3))
    print(length, out[length])
data.save("blind-score.json", out)
