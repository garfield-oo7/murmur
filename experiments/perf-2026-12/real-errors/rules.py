"""What the vocabulary rules did to real dictations. Writes rules.json.

1. Every rewrite Murmur really made (raw heard vs typed), with hand verdicts. verdicts.json (private) lists
   the numbers of the wrong and the neutral rewrites, judged in context; the rest were judged right.
2. Batch by batch: today's Murmur with the vocabulary as it was before and after each weekly batch, on the
   dictations before and after the day the batch was added. Prints the later firings for reading.
"""
import collections
import difflib
import json
import os
import re
import tempfile


import data
import common
from align import align
from data import tune


def spans(before, after):
    a, b = before.split(), after.split()
    return [(" ".join(a[i:j]), " ".join(b[k:l]), " ".join(a[max(0, i - 4):i]), " ".join(a[j:j + 4]))
            for tag, i, j, k, l in difflib.SequenceMatcher(None, a, b, autojunk=False).get_opcodes() if tag != "equal"]


def typed(texts, vocabulary):
    with tempfile.NamedTemporaryFile("w", suffix=".txt", encoding="utf-8") as f:
        f.write(vocabulary)
        f.flush()
        return common.canonicalize(texts, f.name)


rows, out = data.rows(), {}
verdicts = json.load(open(os.path.join(data.OUT, "verdicts.json")))
made, i = collections.defaultdict(collections.Counter), 0
for r in rows:
    made[r["era"]]["words"] += len(data.words(r["heard"]))
    for old, new, _, _ in spans(r["heard"], r["text"]):
        n = made[r["era"]]
        verdict = "wrong" if i in verdicts["wrong"] else "neutral" if i in verdicts["neutral"] else "right"
        n["rewrites"] += 1
        n[verdict] += 1
        if verdict == "right":
            only_form = tune.letters(old) == tune.letters(new)
            n["right, capitals or spacing only"] += only_form
            n["right, words changed"] += not only_form
            n["error words fixed"] += sum(op != "=" for op, _, _ in align(old, new))
        i += 1
for era, n in made.items():
    n["rewrites per 1000 words"] = round(1000 * n["rewrites"] / n["words"], 2)
    n["error words fixed per 1000 words"] = round(1000 * n["error words fixed"] / n["words"], 2)
    print(era, dict(n))
out["made"] = {k: dict(v) for k, v in made.items()}

text = open(common.USER_VOCABULARY, encoding="utf-8").read()
parts = re.split(r"(?m)^(?=## (?:Weekly tune|Review) )", text)
heard = [r["heard"] for r in rows]
previous, out["batches"] = typed(heard, parts[0]), []
bundled = typed(heard, "")
print("before any batch, personal rules changed", sum(a != b for a, b in zip(bundled, previous)), "dictations")
for k, part in enumerate(parts[1:], 1):
    day, now = re.search(r"\d{4}-\d\d-\d\d", part).group(), typed(heard, "".join(parts[:k + 1]))
    c = collections.Counter()
    for r, a, b in zip(rows, previous, now):
        side = "after" if r["date"][:10] >= day else "before"
        c[f"words {side}"] += len(data.words(r["heard"]))
        if a != b:
            c[f"dictations {side}"] += 1
            for old, new, left, right in spans(a, b):
                c[f"rewrites {side}"] += 1
                if side == "after":
                    print(f"   {day} fired {r['date'][:10]}: {left} [{old} => {new}] {right}")
    c["rules"] = len(tune.vocabulary_lines(part))
    out["batches"].append({"day": day, **c})
    print(day, dict(c))
    previous = now

strong = {}
for line in tune.vocabulary_lines(open(common.BUNDLED_VOCABULARY, encoding="utf-8").read()):
    for alias in line.split("|")[1:]:
        gate, core, cues = tune.parse_alias(alias)
        strong[core.lower()] = (tune.normalized_gate(gate, core, cues), tune.rule_term(line))
out["shadowed"] = []
for line in tune.vocabulary_lines(text):
    for alias in line.split("|")[1:]:
        gate, core, cues = tune.parse_alias(alias)
        mine, theirs = tune.normalized_gate(gate, core, cues), strong.get(core.lower())
        if theirs and theirs[0] != mine:
            out["shadowed"].append([core, mine[0], theirs[0][0]])
            print("personal alias overrides a bundled one with another gate:", core, mine, theirs)
data.save("rules.json", out)
