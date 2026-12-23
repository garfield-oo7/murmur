#!/usr/bin/env python3
"""Writing "first" where Apple writes "1st" (never next to a month or a number). TUNE clips, five shifts."""
import re
from sets import *

WORD = dict(zip("1st 2nd 3rd 4th 5th 6th 7th 8th 9th 10th".split(), "first second third fourth fifth sixth seventh eighth ninth tenth".split()))
MONTH = r"(?:jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*"


def spell(text):
    def one(m):
        before, after = text[:m.start()].rstrip().split(" ")[-1].lower(), text[m.end():].lstrip().lower()
        if re.fullmatch(MONTH, before.strip(".,")) or re.match(rf"(?:of )?{MONTH}\b", after) or re.fullmatch(r"\d+", before):
            return m[0]
        w = WORD[m[0].lower()]
        start = not text[:m.start()].strip() or text[:m.start()].rstrip()[-1] in ".!?"
        return w.capitalize() if start else w
    return re.sub(r"\b(?:1st|2nd|3rd|[4-9]th|10th)\b", one, text, flags=re.I)


if __name__ == "__main__":
    model = lm.Trigrams(lm.corpus()[0])
    for l in ("short", "long"):
        g = clips(l, "tune"); ids = [c.id for c in g]; refs = {c.id: c.ref for c in g}
        for name, p in (("one pass", None), ("fast+slow94+DT", SETS["fast+slow94+DT"])):
            t = run([(US, "")], [1], g) if p is None else choose(prepare([x[:2] for x in p], [x[2] for x in p], g), model, .1, {})
            keys = list(t); typed = dict(zip(keys, canonicalize([t[k] for k in keys])))
            a = {k: tune.word_errors(typed[k], refs[k[1]]) for k in keys}
            b = {k: tune.word_errors(spell(typed[k]), refs[k[1]]) for k in keys}
            c = compare(per_clip(a, g), per_clip(b, g), draws=1000)
            print(l, name, pct(a), "->", pct(b), c, "rewrites", sum(spell(typed[k]) != typed[k] for k in keys), flush=True)
