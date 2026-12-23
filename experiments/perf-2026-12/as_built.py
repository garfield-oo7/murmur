#!/usr/bin/env python3
"""The voting engine as finally built, in the harness: preview as it runs in the app and only for clips
up to 8 s (longer ones leave it unsettled too long), word model from Murmur's own history, ordinals.
Decided after heldout.py had been read once, so its held-out scores are a SECOND look."""
from heldout import *
from history_model import from_history

PREVIEW = "dt:en-US:vol:freq"
SECOND = [(FAST, "", 1), (US, "slow94", .9)]


def seconds(clip): return (os.path.getsize(clip.wav) - 44) / 32000


if __name__ == "__main__":
    model = lm.Trigrams(from_history())
    for length, part in GROUPS:
        g = clips(length, part)
        refs = {c.id: c.ref for c in g}
        t = {}
        for spec, some in ((SECOND + [(PREVIEW, "", .6)], [c for c in g if seconds(c) <= 8]), (SECOND, [c for c in g if seconds(c) > 8])):
            if some: t.update(texts(spec, some, model))
        base = per_clip(right(run([(US, "")], [1], g), g), g)
        keys = list(t)
        s = {k: tune.word_errors(spell(x), refs[k[1]]) for k, x in zip(keys, canonicalize([t[k] for k in keys]))}
        c = compare(base, per_clip(s, g))
        print(f"{length}/{part:8} today {100 * (1 - sum(e for e, _ in base.values()) / sum(n for _, n in base.values())):.2f}%  as built {pct(s)}%  {c['points']:+.2f} [{c['low']:+.2f}, {c['high']:+.2f}]  clips better {c['better']} worse {c['worse']}  "
              f"right per shift {[total({i: v for (sh, i), v in s.items() if sh == shift})['right'] for shift in SHIFTS]}", flush=True)
