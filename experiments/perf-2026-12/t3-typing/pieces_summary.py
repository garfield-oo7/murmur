#!/usr/bin/env python3
"""Today's final edit against replacing only the changed words, in T3's real message box, by kind of edit."""
import collections, json, os, statistics, sys
work = os.environ.get("MURMUR_WORK", os.path.expanduser("~/scratch/murmur-perf-2026-12-24/t3-typing"))
tag = sys.argv[1] if len(sys.argv) > 1 else "pieces"
rows = [r for f in sorted(os.listdir(work + "/parts")) if f.startswith(tag + "-") and f.endswith(".json") for r in json.load(open(f"{work}/parts/{f}"))]
q = lambda x, p: sorted(x)[min(len(x) - 1, int(p * len(x)))] if x else None
groups = collections.defaultdict(list)
for r in rows:
    if not r["setup"]: groups[r["name"][0], "-"].append(r); continue
    groups[r["name"][0], r["kind"] + (" long" if r["kind"] == "voted" and r["length"] > 200 else "")].append(r)
for (name, kind), g in sorted(groups.items(), key=lambda x: (x[0][1], x[0][0])):
    ok = [r for r in g if r["setup"]]
    if not ok: print(f"{name} setup failed {len(g)}"); continue
    e = [r["elapsed"] for r in ok]
    print(f"{kind:11} {name}  n {len(ok):3}  wrong text {sum(not r['ok'] for r in ok)}  wrong caret {sum(not r['caretOk'] for r in ok)}  stopped {sum(bool(r['stopped']) for r in ok)}  "
          f"fell back {sum(bool(r.get('fallback')) for r in ok)}  menu open {sum(bool(r['menu']) for r in ok)}  time median {statistics.median(e):.0f} p90 {q(e, .9):.0f} max {max(e):.0f} ms   keys {statistics.median(r['keys'] for r in ok):.0f}"
          f"   undo never {sum(r['undos'] == 'never' for r in ok)}, steps {[r['undos'] for r in ok if r['undos'] not in (None, 'never')][:8]}")
if "--bad" in sys.argv:
    for r in rows:
        if r["setup"] and r["kind"] == "made up" and not (r["ok"] and r["caretOk"]): print(r["name"][:1], r["i"], r["stopped"], repr(r.get("live")), repr(r.get("want")), repr(r.get("got")))
