#!/usr/bin/env python3
"""The vote as the app itself does it (saved whole sessions, app_eval.py) next to the harness on the same
recordings and starting silence. Reads saved runs; recognizes nothing."""
from as_built import *


def saved(engine, length, part, shift):
    """{clip id: row} of the newest saved run that has these clips."""
    names = {"today": ("today", "transcription"), "new": ("new",), "voted": ("voted",)}[engine]
    for name in (f"{e}-live-{p}-{length}{s}-0.json" for p in ("heldout-tune", "tune") for e in names for s in (f"-{shift or 'pad0'}", "" if not shift else f"-{shift}")):
        path = os.path.join(WORK, "app", name)
        if os.path.exists(path):
            rows, ids = json.load(open(path)), {c.id for c in clips(length, part)}
            if ids <= set(rows): return {i: rows[i] for i in ids}


if __name__ == "__main__":
    print("This branch as it ships (vote off) against today, whole sessions, original timing:")
    for length in ("short", "long"):
        both = [{}, {}]
        for part in ("tune", "heldout"):
            for into, e in zip(both, ("today", "new")): into.update(score({i: r["text"] for i, r in saved(e, length, part, "").items()}, clips(length, part)))
        a, b = (sum(n - x for x, n in s.values()) for s in both)
        t = t_interval(*both)
        print(f"  {length:6} {len(both[0])} clips, {sum(n for _, n in both[0].values())} words: {a} to {b}  {t[0]:+.2f} [{t[1]:+.2f}, {t[2]:+.2f}]")
    model, pooled = lm.Trigrams(from_history()), ({}, {}, {}, {})
    for shift in ("", "pad20"):
        for length in ("short", "long"):
            for part in ("tune", "heldout"):
                rows = [saved(e, length, part, shift) for e in ("today", "voted")]
                if None in rows: continue
                g = clips(length, part)
                app = [score({i: r["text"] for i, r in x.items()}, g) for x in rows]
                own = [per_clip(right(t, g, (shift,)), g, (shift,)) for t in (run([(US, "")], [1], g, (shift,)), built(g, model, (shift,)))]
                good = lambda s: sum(n - e for e, n in s.values())
                missing = sum(r.get("opinionsMissing") or 0 for r in rows[1].values())
                full = {i for i, r in rows[1].items() if not r.get("opinionsMissing")}
                print(f"{length}/{part:8} {shift or 'pad0':6} words {sum(n for _, n in app[0].values())}  app {good(app[0])} to {good(app[1])}   harness {good(own[0])} to {good(own[1])}   opinions missing {missing} in {len(rows[1]) - len(full)} of {len(g)} clips"
                      f"   where none is missing: app {sum(app[1][i][1] - app[1][i][0] for i in full)}, harness {sum(own[1][i][1] - own[1][i][0] for i in full)}")
                if not shift:
                    for p, s in zip(pooled, app + own): p.update(s)
    for name, a, b in (("app", pooled[0], pooled[1]), ("harness", pooled[2], pooled[3])):
        for length in ("short", "long", ""):
            ids = [i for i in a if not length or (i[0] == "L") == (length == "long")]
            t = t_interval({i: a[i] for i in ids}, {i: b[i] for i in ids})
            print(f"pad0, {name:8} {length or 'all':6} {len(ids):3} clips  {t[0]:+.2f} [{t[1]:+.2f}, {t[2]:+.2f}]")
