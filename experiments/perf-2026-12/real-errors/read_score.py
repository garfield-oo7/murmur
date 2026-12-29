"""Scores the hand reading of 130 random current-era dictations (read.json, private) and checks the
automatic categories against it. Writes read-score.json.

The reader had already seen the labels of this era as a bare list of phrases, so agreement with the labels
is too high and is not an independent check. The true-error estimate multiplies the reader's marked words
by the ratio (true error words / marked words) the same reader got on the tune clips, whose references
were not seen (blind_score.py).
"""
import collections
import json
import os
import random

import data
import common
from align import align
from budget import FORMAT, interval, locate, mangled, usable
from data import tune
from sample import sample

read = json.load(open(os.path.join(data.OUT, "read.json")))
hand = json.load(open(os.path.join(data.OUT, "hand-categories.json")))
labels, rows = data.labels(), sample()
n, pairs, zones, table = collections.Counter(), [], collections.defaultdict(list), collections.Counter()
auto_end, auto_live = set(), set()
UNFINISHED = {"um", "uh", "and", "or", "so", "but", "because", "if", "then", "the", "a", "an", "is", "very", "maybe"}
for i, r in enumerate(rows):
    marks = [(locate(r["text"], p), kind) for p, _, kind in read.get(str(i), [])]
    wrong, form = set(), set()
    for at, kind in marks:
        (wrong if kind == "W" else form).update(at)
    size = len(data.words(r["text"]))
    pairs.append((len(wrong), size))
    n["words"] += size
    n["wrong words"] += len(wrong)
    n["format words"] += len(form - wrong)
    n["marked words"] += len(wrong | form)
    n["dictations with a wrong word"] += bool(wrong)
    n["dictations with only format errors"] += bool(form) and not wrong
    n["dictations with either"] += bool(wrong | form)
    if size >= 12:
        for z, s in (("first 3", range(3)), ("middle", range(3, size - 3)), ("last 3", range(size - 3, size))):
            zones[z].append((len(wrong & set(s)), len(s)))
    end = tune.norm_word(data.words(r["text"])[-1])
    if end in UNFINISHED or r["text"].rstrip().endswith("...") or r["text"].rstrip()[-1] not in ".?!\"')":
        auto_end.add(i)
    if usable(r) and sum(mangled(a, b) for a, b in tune.changed_spans(r["text"], r["sent"])):
        auto_live.add(i)
    if r["date"] <= data.LABELLED_TO:
        n["wrong spans, labelled part"] += sum(k == "W" for _, k in marks)
        n["of those also labelled"] += sum(k == "W" and any(set(at) & set(locate(r["text"], l["heard"]) or ()) for l in labels[r["date"]]) for at, k in marks)
        for l in labels[r["date"]]:
            at = set(locate(r["text"], l["heard"]) or ())
            kinds = {k for m, k in marks if at & set(m)}
            auto = "format" if l["kind"] in FORMAT else "wrong word"
            table[(auto, "wrong word" if "W" in kinds else "format" if "F" in kinds else "not marked")] += 1
true, seen, clips = 0, 0, []
flags, typed = (json.load(open(os.path.join(data.OUT, f))) for f in ("blind.json", "blind-hyps.json"))
for c in common.clips(part="tune"):
    e = sum(op != "=" for op, _, _ in align(typed[c.id], c.ref))
    m = len(set().union(*[set(locate(typed[c.id], h) or ()) for h, _ in flags.get(c.id, [])] or [set()]))
    clips.append((c.length, e, m, len(tune.score_words(c.ref))))
out = dict(n)
for which in ("short", "long", "both"):
    part = [c for c in clips if which in ("both", c[0])]
    rng, est = random.Random(1), []
    point = sum(c[1] for c in part) / sum(c[2] for c in part) * 1000 * n["marked words"] / n["words"]
    both = [(len(set().union(*[set(locate(r["text"], p)) for p, _, _ in read.get(str(i), [])] or [set()])), len(data.words(r["text"]))) for i, r in enumerate(rows)]
    for _ in range(4000):
        a, b = rng.choices(part, k=len(part)), rng.choices(both, k=len(both))
        if sum(c[2] for c in a):
            est.append(sum(c[1] for c in a) / sum(c[2] for c in a) * 1000 * sum(x for x, _ in b) / sum(x for _, x in b))
    est.sort()
    out[f"estimated true error words per 1000 ({which} clips ratio)"] = [round(point, 1), [round(est[int(.025 * len(est))], 1), round(est[int(.975 * len(est))], 1)]]
    out[f"clips {which}: true error words, marked words, words"] = [sum(c[k] for c in part) for k in (1, 2, 3)]
out.update({"wrong words per 1000": round(1000 * n["wrong words"] / n["words"], 1), "interval": interval(pairs),
            "format words per 1000": round(1000 * n["format words"] / n["words"], 1),
            "by place": {z: [round(1000 * sum(e for e, _ in p) / sum(w for _, w in p), 1), interval(p)] for z, p in zones.items()},
            "label category vs reader": {f"{a} -> {b}": k for (a, b), k in table.items()}})
for name, auto, truth in (("unfinished ending", auto_end, set(hand["unfinished"])), ("mangled by live typing", auto_live, set(hand["live damage"]))):
    out[name] = {"auto": len(auto), "reader": len(truth), "both": len(auto & truth), "auto only": sorted(auto - truth), "reader only": sorted(truth - auto)}
for k, v in out.items():
    print(k, v)
data.save("read-score.json", out)
