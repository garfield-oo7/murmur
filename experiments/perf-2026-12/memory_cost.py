"""Memory of the app and the speech services it starts, during one long dictation at speaking speed. Other
projects use the same services, so only processes that appear during the run count.

  memory_cost.py            measure, and append to memory-cost.jsonl
  memory_cost.py --report   what was saved"""
import subprocess, sys, time, os, statistics
from app_eval import *
def services():
    out = subprocess.run(["ps", "-Ao", "pid=,rss=,command="], capture_output=True, text=True).stdout.splitlines()
    return {int(l.split(None, 2)[0]): int(l.split(None, 2)[1]) / 1024 for l in out if "localspeechrecognition.xpc" in l or "Release/Murmur --transcribe" in l}
OUT = os.path.join(WORK, "memory-cost.jsonl")
if "--report" in sys.argv:
    rows = [json.loads(l) for l in open(OUT)]
    for engine in ("today", "new", "voted"):
        got = sorted(r["MB"] for r in rows if r["engine"] == engine)
        print(f"{engine:6} n {len(got)}  peak MB {got}  median {statistics.median(got):.0f}")
    sys.exit()
clip = [c for c in clips("long", "tune") if c.id == "L05"][0]
for engine in ("today", "voted", "new") * 3:
    before = services(); binary, kind = ENGINES[engine]; peak = 0; n = 0
    p = subprocess.Popen([binary, "--transcribe", "--engine", kind, "--json", "--realtime", "--captions", *(["--word-model", WORD_MODEL] if engine == "voted" else []), "--user-vocabulary", USER_VOCABULARY, clip.wav], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    while p.poll() is None:
        mine = {k: v for k, v in services().items() if k not in before}
        if sum(mine.values()) > peak: peak, n = sum(mine.values()), len(mine)
        time.sleep(1)
    with open(OUT, "a") as f: f.write(json.dumps({"engine": engine, "MB": round(peak), "processes": n}) + "\n")
    print(engine, f"peak {peak:.0f} MB in {n} new processes", flush=True); time.sleep(4)
