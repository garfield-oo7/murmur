#!/usr/bin/env python3
"""Altered copies of the recordings, to get independent guesses out of the same Apple model."""
import concurrent.futures as cf
import os
import subprocess

from common import WORK, clips

RATE = 16000
FILTERS = {
    "slow94": f"asetrate={int(RATE*0.94)},aresample={RATE}",
    "slow88": f"asetrate={int(RATE*0.88)},aresample={RATE}",
    "fast106": f"asetrate={int(RATE*1.06)},aresample={RATE}",
    "fast112": f"asetrate={int(RATE*1.12)},aresample={RATE}",
    "tempo90": "atempo=0.90",
    "tempo110": "atempo=1.10",
    "loud": "loudnorm=I=-16:TP=-1.5:LRA=11,aresample=16000",
    "comp": "highpass=f=80,acompressor=threshold=-30dB:ratio=4:makeup=8,alimiter=limit=0.9",
    "pad05": "adelay=500",
    **{f"pad{t}": f"adelay={t}0" for t in (10, 20, 30, 70)},
    **{f"slow{p}": f"asetrate={int(RATE*p/100)},aresample={RATE}" for p in (97, 91, 85)},
    "noise": "afftdn=nr=12:nf=-40",
}


# Every speed at every shift: a real microphone never lines up with the recognizer's windows the
# same way twice, so ideas are judged over several shifts (SHIFTS, in 10 ms), not one lucky one.
SHIFTS = ("", "pad10", "pad20", "pad30", "pad70")
FILTERS |= {f"{pad}{slow}": f"{FILTERS[pad]},{FILTERS[slow]}"
            for pad in SHIFTS[1:] for slow in ("slow97", "slow94", "slow91", "slow88", "fast106")}


def make(name, group=None):
    out = os.path.join(WORK, "variants", name)
    os.makedirs(out, exist_ok=True)

    def one(clip):
        path = os.path.join(out, clip.id + ".wav")
        if not os.path.exists(path):
            subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-i", clip.wav, "-af", FILTERS[name], "-ar", str(RATE), "-ac", "1",
                            "-c:a", "pcm_s16le", path], check=True)
        return path
    with cf.ThreadPoolExecutor(6) as pool:
        return list(pool.map(one, group or clips()))
