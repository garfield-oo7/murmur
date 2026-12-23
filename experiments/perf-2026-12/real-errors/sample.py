"""Prints a fixed random sample of current-era dictations for reading: what was typed, what Murmur's rules
changed, and how the sent message differs. Labels are left out on purpose, so the reading stays blind.
usage: sample.py [first] [last]"""
import random
import sys

import data
from data import tune


def sample(n=130, seed=20261224):
    rows = [r for r in data.rows() if r["era"] == "current"]
    return sorted(random.Random(seed).sample(rows, n), key=lambda r: r["date"])


if __name__ == "__main__":
    first, last = (int(a) for a in (sys.argv[1:3] or (0, 130)))
    for i, r in list(enumerate(sample()))[first:last]:
        flag = "" if r["outcome"] == "inserted" else " NOT-INSERTED"
        print(f"#{i}{flag} {r['heldSeconds']:.0f}s {'' if r.get('sent') else '(no sent)'}\n{tune.flatten(r['text'])}")
        rules = [f"{a!r}>{b!r}" for a, b in tune.changed_spans(r["heard"], r["text"])]
        if rules:
            print("  RULES", "; ".join(rules))
        if r.get("sent"):
            diff = [f"{a!r}>{b!r}" for a, b in tune.changed_spans(r["text"], r["sent"])]
            if diff:
                print("  SENT", "; ".join(diff))
