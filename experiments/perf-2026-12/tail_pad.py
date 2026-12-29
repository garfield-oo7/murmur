#!/usr/bin/env python3
"""Is it the missing SOUND or the missing QUIET that costs the closing words? Clips cut at the end of
speech, then given instant digital silence (no waiting), against really recording longer."""
from tail_clips import *

if __name__ == "__main__":
    group = clips(part="tune")
    ends = {c.id: level_end(c.wav) for c in group}
    group = [c for c in group if ends[c.id][1] - ends[c.id][0] >= 0.3]
    for off in (-100, 0, 50, 100):
        for pad in (0, 0.1, 0.2, 0.3, 0.5, 1.0):
            wavs = [os.path.join(WORK, "variants", f"cut{off:+d}", c.id + ".wav") for c in group]
            rows = recognize(["st:en-US:alt"], wavs=wavs, label=f"cut{off:+d}", extra=["--tail", pad] if pad else ())["st:en-US:alt"]
            typed = dict(zip(rows, canonicalize([r["heard"] for r in rows.values()])))
            got = [last_words(typed[c.id], c.ref) for c in group]
            s = {l: total(score(typed, [c for c in group if c.length == l])) for l in ("short", "long")}
            print(f"cut {off:+4d} ms, then {pad:.1f} s of silence: last 3 words {sum(a for a, _ in got)}/{sum(b for _, b in got)}  short {s['short']['right']}/{s['short']['words']}  long {s['long']['right']}/{s['long']['words']}", flush=True)
