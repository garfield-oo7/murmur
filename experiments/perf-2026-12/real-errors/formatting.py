"""How often the recognizer writes a form the speaker may not want, and what the sent message did to it.
"kept" is weak evidence: `sent` starts as Murmur's text, so not editing it is not approval. Writes formatting.json."""
import collections
import difflib
import json
import re

import data
from budget import usable
from data import tune

WORDS = "zero one two three four five six seven eight nine ten first second third".split()
FORMS = {
    "ordinal digits (1st)": lambda a, i: re.fullmatch(r"\d+(st|nd|rd|th)", tune.norm_word(a[i])),
    "ordinal word (first)": lambda a, i: tune.norm_word(a[i]) in WORDS[11:],
    "digit 0-10 (3)": lambda a, i: re.fullmatch(r"\d|10", tune.norm_word(a[i])) and not a[i - 1].endswith("one."),
    "number word (three)": lambda a, i: tune.norm_word(a[i]) in WORDS[:11],
    "split decimal (one. 2)": lambda a, i: i and a[i - 1].lower() in ("one.", "two.", "three.") and re.match(r"\d", a[i]),
    "contraction (don't)": lambda a, i: re.search(r"\w['’](t|m|s|re|ve|ll|d)\b", a[i].lower()),
    "stop then small letter (. that)": lambda a, i: i and re.search(r"[.?!]$", a[i - 1]) and a[i][:1].islower(),
    "stop then capital (. That)": lambda a, i: i and re.search(r"[.?!]$", a[i - 1]) and a[i][:1].isupper(),
}
out = {}
for name in ("dictation", "speech", "current"):
    group = [r for r in data.rows() if r["era"] == name]
    n = {f: collections.Counter() for f in FORMS}
    words = sum(len(r["heard"].split()) for r in group)
    for r in group:
        a, b = r["heard"].split(), (r["sent"].split() if usable(r) else None)
        same = {}
        if b is not None:
            for x, y, size in difflib.SequenceMatcher(None, a, b, autojunk=False).get_matching_blocks():
                same.update({x + k: y + k for k in range(size)})
        for f, test in FORMS.items():
            for i in range(len(a)):
                if not test(a, i):
                    continue
                n[f]["written"] += 1
                if b is None:
                    continue
                pair = (i - 1, i) if "stop" in f or "split" in f else (i,)
                n[f]["with sent"] += 1
                n[f]["changed or removed"] += not all(k in same for k in pair)
    out[name] = {"words": words, **{f: {**c, "per 1000": round(1000 * c["written"] / words, 2)} for f, c in n.items()}}
    print(name, json.dumps(out[name], indent=1))
data.save("formatting.json", out)
