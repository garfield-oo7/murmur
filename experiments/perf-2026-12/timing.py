#!/usr/bin/env python3
"""Key release to recognized text, today against the prototypes: whole dictation sessions fed at
speaking speed, one at a time, engines taking turns, order reversed every round. Before each run it
waits until the Mac is quiet, and leaves the run out if that takes longer than --patience s. Only
runs with a quiet Mac both before and after count. The first run of an
engine in each process pays nothing extra: every clip is its own process, as cold as a relaunch.

  timing.py [--rounds 5] [--max-load 8] [--patience 300]     append rounds to timing.jsonl
  timing.py --report [--max-load 8]                          summarize"""
import statistics
import sys
import time
from app_eval import *

OUT = os.path.join(WORK, "timing.jsonl")
CLIPS = ["L01", "L05", "P01", "T18", "R11"]
RUNS = {"today": ("today", {}), "new": ("new", {}), "fast": ("today", {"MURMUR_FAST_RESULTS": "1"}), "voted": ("voted", {})}


def busy():
    """CPU in use by everything else, in cores, over one second. The load average lags by minutes."""
    out = subprocess.run(["top", "-l", "2", "-n", "0", "-s", "1"], capture_output=True, text=True).stdout
    idle = float([l for l in out.splitlines() if l.startswith("CPU usage")][-1].split(",")[-1].split("%")[0])
    return round((100 - idle) / 100 * os.cpu_count(), 1)


def quantile(xs, q):
    xs = sorted(xs)
    return xs[min(len(xs) - 1, int(q * len(xs)))]


def report(limit):
    rows = [json.loads(l) for l in open(OUT)]
    quiet = [r for r in rows if max(r["cores"], r["after"]) <= limit]
    print(f"{len(rows)} runs, {len(quiet)} on a quiet Mac (at most {limit} cores busy)")
    for kind, keep in (("short", lambda i: i[0] != "L"), ("long", lambda i: i[0] == "L")):
        today = {(r["round"], r["clip"]): r["releaseMs"] for r in quiet if r["engine"] == "today"}
        for engine in RUNS:
            got = [r for r in quiet if r["engine"] == engine and keep(r["clip"])]
            if not got: continue
            ms = [r["releaseMs"] for r in got]
            pairs = [r["releaseMs"] - today[r["round"], r["clip"]] for r in got if (r["round"], r["clip"]) in today]
            print(f"  {kind:5} {engine:6} n {len(ms):3}  release to text: median {statistics.median(ms):.0f}  p90 {quantile(ms, .9)}  max {max(ms)} ms"
                  + (f"   against today, paired: median {statistics.median(pairs):+.0f}, range {min(pairs):+} to {max(pairs):+}" if pairs and engine != "today" else "")
                  + (f"   vote itself {statistics.median(r['voteMs'] for r in got):.0f}, max {max(r['voteMs'] for r in got)}" if engine == "voted" else "")
                  + f"   unsettled at release {statistics.median(r['tail'] for r in got):.1f} s")


if __name__ == "__main__":
    option = lambda name, default: float(sys.argv[sys.argv.index(name) + 1]) if name in sys.argv else default
    limit = option("--max-load", 8)
    if "--report" in sys.argv:
        report(limit); sys.exit()
    group = {c.id: c for c in clips() if c.id in CLIPS}
    done = max([json.loads(l)["round"] for l in open(OUT)], default=-1) + 1 if os.path.exists(OUT) else 0
    for n in range(done, done + int(option("--rounds", 5))):
        for clip in CLIPS:
            if clip not in group: continue
            for engine in (list(RUNS) if n % 2 == 0 else list(RUNS)[::-1]):
                deadline = time.time() + option("--patience", 300)
                while (cores := busy()) > limit and time.time() < deadline: time.sleep(2)
                if cores > limit:
                    print("skipped, Mac busy:", n, clip, engine, flush=True); continue
                name, env = RUNS[engine]
                r = app("live", [group[clip]], lanes=1, engine=name, env=env)[clip]
                with open(OUT, "a") as f:
                    f.write(json.dumps({"round": n, "clip": clip, "engine": engine, "cores": cores, "after": busy(), "releaseMs": r["releaseMs"],
                                        "voteMs": r.get("voteMs"), "missing": r.get("opinionsMissing"), "tail": r["englishTailSec"], "at": time.strftime("%H:%M:%S")}) + "\n")
        print("round", n, "done", flush=True)
    report(limit)
