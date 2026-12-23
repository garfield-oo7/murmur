#!/usr/bin/env python3
"""Does instant silence at the end change clips that already end cleanly? All TUNE clips."""
from tail_clips import *
if __name__ == "__main__":
    g = clips(part="tune")
    for rec in ("st:en-US:alt", "st:en-US:alt:fast", "st:mul-IN:alt"):
        plain = recognize([rec])[rec]
        for pad in (0.1, 0.3):
            padded = recognize([rec], wavs=[c.wav for c in g], label="padded", extra=["--tail", pad])[rec]
            a, b = [dict(zip([c.id for c in g], canonicalize([r[c.id]["heard"] for c in g]))) for r in (plain, padded)]
            for l in ("short", "long"):
                s = [c for c in g if c.length == l]
                print(f"{rec:20} +{pad} s silence {l:5} {total(score(a, s))['right']} -> {total(score(b, s))['right']}  clips changed {sum(a[c.id] != b[c.id] for c in s)}", flush=True)
