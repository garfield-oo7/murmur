#!/usr/bin/env python3
"""The voting engine as built, in the harness, against today: preview as it runs in the app and only up
to 8 s (longer ones leave it unsettled too long), word model from Murmur's own history, silence at 0.3.
Decided after heldout.py had been read once, so held-out scores here are a SECOND look (the short ones
a third, counting December). Long clips are few: read the pooled row."""
from heldout import *
from history_model import from_history
from simple_vote import SOME, joined, load_mid

PREVIEW = "dt:en-US:vol:freq"
SECOND = [(FAST, "", 1), (US, "slow94", .9)]
SILENCE = 0.3


def seconds(clip): return (os.path.getsize(clip.wav) - 44) / 32000


def built(group, model, shifts=SHIFTS, silence=SILENCE, cache={}):
    """{(shift, clip id): raw text}"""
    out = {}
    for spec, some in ((SECOND + [(PREVIEW, "", .6)], [c for c in group if seconds(c) <= 8]), (SECOND, [c for c in group if seconds(c) > 8])):
        if some: out.update(choose(prepare([p[:2] for p in spec], [p[2] for p in spec], some, shifts, nothing=silence), model, .1, cache))
    return out


def report(name, base, per, shifts):
    c, t = compare(base, per), t_interval(base, per)
    n = sum(w for _, w in base.values())
    share = lambda s: 100 * (1 - sum(e for e, _ in s.values()) / n)
    print(f"{name:15} {len(base):3} clips  today {share(base):.2f}%  as built {share(per):.2f}%  {c['points']:+.2f}  t [{t[1]:+.2f}, {t[2]:+.2f}]  bootstrap [{c['low']:+.2f}, {c['high']:+.2f}]  "
          f"clips better {c['better']} worse {c['worse']}", flush=True)
    return {"name": name, "today": round(share(base), 2), "built": round(share(per), 2), "points": t[0], "low": t[1], "high": t[2], "better": c["better"], "worse": c["worse"], "clips": len(base)}


if __name__ == "__main__":
    model, both, out = lm.Trigrams(from_history()), {}, []
    for part in ("tune", "heldout"): both["mid", part] = joined(part)
    for length in ("short", "mid", "long"):
        pool = ({}, {})
        for part in ("tune", "heldout"):
            g, shifts = (both["mid", part], SOME) if length == "mid" else (clips(length, part), SHIFTS)
            if length == "mid": load_mid(g, part)
            base = per_clip(right(run([(US, "")], [1], g, shifts), g, shifts), g, shifts)
            per = per_clip(right(built(g, model, shifts), g, shifts), g, shifts)
            out.append(report(f"{length}/{part}", base, per, shifts))
            pool[0].update(base); pool[1].update(per)
        out.append(report(f"{length}/both", *pool, shifts))
    json.dump(out, open(os.path.join(WORK, "as-built.json"), "w"), indent=1)
