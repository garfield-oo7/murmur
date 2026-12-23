#!/usr/bin/env python3
"""Where three different Apple models (US transcription, Indian multilingual, dictation) all type the
same words and the reference differs: probably read aloud differently. References are never changed.
Also substitutions, deletions and insertions of today's Murmur. The list is private: it goes to WORK."""
from align import align, spans
from sets import *

VOICES = (US, MUL, DT)


def sdi(texts, group):
    out = {"S": 0, "D": 0, "I": 0}
    for (_, i), t in texts.items():
        for op, *_ in align(t, next(c.ref for c in group if c.id == i)):
            if op in out: out[op] += 1
    return out


if __name__ == "__main__":
    listed = []
    for length, part in GROUPS:
        g = clips(length, part)
        typed, raw = [], None
        for rec in VOICES:
            t = run([(rec, "")], [1], g, ("",))
            keys = list(t)
            typed.append(dict(zip(keys, canonicalize([t[k] for k in keys]))))
            raw = raw or t
        shared = 0
        for c in g:
            key = lambda s: (s["before"], tuple(w.lower() for w in s["ref"]), tuple(w.lower().strip(".,!?") for w in s["hyp"]))
            sets = [{key(s): s for s in spans(t["", c.id], c.ref)} for t in typed]
            for k in set(sets[0]) & set(sets[1]) & set(sets[2]):
                s = sets[0][k]
                shared += len(s["ops"])
                listed.append(f"{length}/{part}\t{c.id}\tafter \"{s['before']}\"\treference \"{' '.join(s['ref'])}\"\tall heard \"{' '.join(s['hyp'])}\"")
        n = sum(len(tune.score_words(c.ref)) for c in g)
        print(f"{length}/{part}: {n} words; typed today {sdi(typed[0], g)}; before vocabulary rules {sdi(raw, g)}; errors all three models share: {shared}")
    path = os.path.join(WORK, "likely-misreadings.tsv")
    open(path, "w").write("\n".join(listed) + "\n")
    print(len(listed), "places listed in", os.path.basename(path))
