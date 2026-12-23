#!/usr/bin/env python3
"""What the app itself types: "file" is the weekly tune's path (--transcribe), "live" a real dictation
session fed at speaking speed, as when you hold the key. `--lanes` sessions run side by side: fine for
accuracy, but only `--lanes 1` on a quiet Mac gives usable times.

  app_eval.py file|live [--engine today|new|voted] [--lanes N] [--shift pad10|pad20|pad30|pad70] [--repeat N] [--heldout] [--long|--short]"""
import concurrent.futures as cf
import sys
from common import *


WORD_MODEL = os.path.join(WORK, "word-model.txt")


# What runs: today's Murmur, untouched, and this branch with its default engine or the vote.
ENGINES = {"today": (MURMUR, "transcription"), "new": (PROTOTYPE, "transcription"), "voted": (PROTOTYPE, "voted")}


def app(mode, group, run=0, lanes=2, env=None, engine="today"):
    """{clip id: JSON row from Murmur}"""
    binary, kind = ENGINES[engine]
    flags = ["--realtime", "--captions"] if mode == "live" else []
    def one(part):
        p = subprocess.run([binary, "--transcribe", "--engine", kind, "--json", *flags, *(["--word-model", WORD_MODEL] if engine == "voted" else []), "--user-vocabulary", USER_VOCABULARY,
                            *[c.wav for c in part]], capture_output=True, text=True, timeout=1800, env={**os.environ, **(env or {})})
        if p.returncode: raise RuntimeError(p.stderr[-400:])
        return [json.loads(l) for l in p.stdout.splitlines() if l.startswith("{")]
    group = sorted(group, key=lambda c: -os.path.getsize(c.wav))
    parts = [group[i::lanes] for i in range(lanes) if group[i::lanes]]
    with cf.ThreadPoolExecutor(len(parts)) as pool:
        rows = [r for part in pool.map(one, parts) for r in part]
    return {os.path.basename(r["file"])[:-4]: r for r in rows}


if __name__ == "__main__":
    mode = sys.argv[1]
    repeat = int(sys.argv[sys.argv.index("--repeat") + 1]) if "--repeat" in sys.argv else 1
    groups = [g for g in GROUPS if (g[1] == "tune" or "--heldout" in sys.argv) and f"--{'short' if g[0]=='long' else 'long'}" not in sys.argv]
    option = lambda name, default: sys.argv[sys.argv.index(name) + 1] if name in sys.argv else default
    engine, lanes = option("--engine", "today"), int(option("--lanes", 2))
    first = None
    for k in range(repeat):
        group = [c for l, p in groups for c in clips(l, p)]
        shift = option("--shift", "")
        if shift:
            import variants
            for c, w in zip(group, variants.make(shift, group)): c.wav = w
        rows = app(mode, group, k, engine=engine, lanes=lanes)
        texts = {i: r["text"] for i, r in rows.items()}
        os.makedirs(os.path.join(WORK, "app"), exist_ok=True)
        with open(os.path.join(WORK, "app", f"{engine}-{mode}-{'-'.join(sorted({g[1] for g in groups}))}-{'-'.join(sorted({g[0] for g in groups}))}-{shift or 'pad0'}-{k}.json"), "w") as f:
            json.dump(rows, f)
        first = first or texts
        print(engine, mode, shift or "pad0", "run", k + 1, *(f"{l} {p}: {total(score(texts, clips(l, p)))['right']}/{total(score(texts, clips(l, p)))['words']}" for l, p in groups),
              "| clips that differ from run 1:", sum(texts[i] != first[i] for i in texts), flush=True)
