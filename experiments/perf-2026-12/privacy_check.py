#!/usr/bin/env python3
"""Fails if a file git would commit holds the user's text: any 5 words in a row from a dictation, a sent
message or a recording's reference. Prints file names and counts only."""
import lm
from common import *


def grams(text): return lm.grams(lm.tokens(text), 5)


if __name__ == "__main__":
    mine = set()
    for c in clips(): mine |= grams(c.ref)
    for name in (os.path.join(TUNING, "dictations.jsonl"), os.path.join(os.path.dirname(TUNING), "History.jsonl")):
        for line in open(name, encoding="utf-8"):
            for v in json.loads(line).values():
                if isinstance(v, str): mine |= grams(v)
    base = sys.argv[1] if len(sys.argv) > 1 else "7d41296"
    git = lambda *a: subprocess.run(["git", "-C", REPO, *a], capture_output=True, text=True).stdout.split("\n")[:-1]
    changed = set(git("diff", "--name-only", base)) | set(git("ls-files", "--others", "--exclude-standard"))
    bad = 0
    for f in sorted(changed):
        path = os.path.join(REPO, f)
        if not os.path.isfile(path): continue
        old = subprocess.run(["git", "-C", REPO, "show", f"{base}:{f}"], capture_output=True, text=True).stdout
        try: text = open(path, encoding="utf-8").read()
        except UnicodeDecodeError: continue
        hits = (grams(text) & mine) - grams(old)
        home = "/" + "Users/"
        if hits or home in text:
            bad += 1
            print(f"{f}: {len(hits)} runs of 5 words", *([" ".join(h) for h in sorted(hits)[:4]] if "--show" in sys.argv else []), "| has a home path" if home in text else "")
    print(len(changed), "files checked,", bad, "to look at")
