#!/usr/bin/env python3
"""What replay.cjs saved, by kind of edit."""
import json, os, statistics
work = os.environ.get("MURMUR_WORK", os.path.expanduser("~/scratch/murmur-perf-2026-12-24/t3-typing"))
rows = json.load(open(os.path.join(work, "replay.json")))
for kind in sorted({r["kind"] for r in rows}):
    for engine in ("today", "new"):
        g = [r for r in rows if (r["kind"], r["engine"]) == (kind, engine)]
        ok = [r for r in g if r["setup"]]
        ms = sorted(r["ms"] for r in ok)
        print(f"{kind:14} {engine:6} n {len(ok):3}  wrong text {sum(not r['right'] for r in ok)}  wrong caret {sum(not r['caret'] for r in ok)}  not done {sum(r['out'] not in ('done', 'today') for r in ok)}"
              f"  set-up failed {len(g) - len(ok)}   median {statistics.median(ms):.0f}  p90 {ms[int(.9 * len(ms))]:.0f}  max {ms[-1]:.0f} ms")
