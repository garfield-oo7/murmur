#!/usr/bin/env python3
"""The live preview's opinion as it stands at release, instead of waiting for it to finish. Clips are
fed at speaking speed. TUNE clips, no shift (speaking speed makes five shifts long)."""
import statistics
from sets import *
from vote import network, open_ended

PREVIEW = "dt:en-US:vol:freq"


def at_release(row):
    """Settled text plus the last guess, from results that had arrived when the audio ended."""
    known = [r for r in row["results"] if r["at"] <= row["totalMs"] - row["finishMs"]]
    settled = [r for r in known if r["final"]]
    end = max([r["e"] for r in settled], default=0)
    guess = [r for r in known if not r["final"] and r["s"] >= end - 0.01]
    return words({"results": [{**r, "final": True} for r in settled + guess[-1:]]})


if __name__ == "__main__":
    model = lm.Trigrams(lm.corpus()[0])
    for l in ("long", "short"):
        g = clips(l, "tune")
        live = recognize([PREVIEW], wavs=[c.wav for c in g], mode="stream", shards=4, label="live")[PREVIEW]
        finish = sorted(r["finishMs"] for r in live.values())
        conf = [r.get("c") for row in live.values() for x in row["results"] if not x["final"] for r in x["runs"]]
        print(f"{l}: preview finish ms median {statistics.median(finish):.0f} p90 {finish[int(.9 * len(finish))]:.0f} max {finish[-1]:.0f} (clips side by side); "
              f"guesses with a confidence {sum(c is not None for c in conf)}/{len(conf)}, median {statistics.median([c for c in conf if c is not None] or [0])}")
        base = per_clip(right(run([(US, "")], [1], g, ("",)), g, ("",)), g, ("",))
        for name, third in {"finished": lambda i: words(live[i]), "as it stands at release": lambda i: at_release(live[i]), "as it stands, silent after": lambda i: at_release(live[i]), "left out": None}.items():
            for weight in ((.6,) if third is None or name == "finished" else (.6, .4)):
                a, b = (passes(r, "", s, [c.id for c in g]) for r, s in ((FAST, ""), (US, "slow94")))
                ps = {c.id: [a[c.id], b[c.id]] + ([third(c.id)] if third else []) for c in g}
                w = [1, .9] + ([weight] if third else [])
                items, texts = [], []
                for i, p in ps.items():
                    slots = network(p); late = open_ended(slots, 2) if "silent" in name else [False] * len(slots)
                    votes = [slot_votes(s, w, silent=(2,) if x else ()) for s, x in zip(slots, late)]; top, cands = candidates(slots, votes)
                    items.append((("", i), slots, top, cands, len(texts)))
                    texts += [render(slots, [sw.get(n, k) for n, k in enumerate(top)]) for sw, _ in cands]
                s = right(choose((items, texts, canonicalize(texts)), model, .1, {}), g, ("",))
                c = compare(base, per_clip(s, g, ("",)), draws=1000)
                print(f"   preview {name:28} weight {weight}: {total({i: v for (_, i), v in s.items()})['right']} right, {c['points']:+.2f} [{c['low']:+.2f},{c['high']:+.2f}]", flush=True)
