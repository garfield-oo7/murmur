#!/usr/bin/env python3
"""Can the word model learn from what the app itself holds (typed text in History.jsonl), not the
sent messages the tuning script collects? TUNE clips, five shifts."""
from sets import *


def from_history():
    banned = set().union(*(lm.grams(lm.tokens(c.ref), 5) for c in clips()))
    whole, out = {tuple(lm.tokens(c.ref)) for c in clips()}, []
    for line in open(os.path.join(os.path.dirname(TUNING), "History.jsonl"), encoding="utf-8"):
        d = json.loads(line)
        for s in lm.re.split(r"(?<=[.?!])\s+|\n", d.get("text") or d.get("typed") or ""):
            t = lm.tokens(s)
            if t and not lm.grams(t, 5) & banned and tuple(t) not in whole: out.append(t)
    return out


if __name__ == "__main__":
    if "--write" in sys.argv:  # for the app's --word-model
        path = os.path.join(WORK, "word-model.txt")
        with open(path, "w", encoding="utf-8") as f: f.write("\n".join(" ".join(t) for t in from_history()))
        os.chmod(path, 0o600)
        sys.exit()
    groups = {l: clips(l, "tune") for l in ("short", "long")}
    base = {l: per_clip(right(run([(US, "")], [1], g), g), g) for l, g in groups.items()}
    for name, s in {"sent messages": lm.corpus()[0], "app history": from_history(), "none": []}.items():
        model = lm.Trigrams(s)
        e = evaluate(SETS["fast+slow94+DT"], groups, model, (0.1,), base, {})
        print(f"{name:15} {sum(map(len, s)):6} words   " + "   ".join(f"{l} {e[l, .1][0]} {e[l, .1][1]['points']:+.2f}" for l in groups), flush=True)
