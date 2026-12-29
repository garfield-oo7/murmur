#!/usr/bin/env python3
"""Keeps this study under a memory limit. Counts every process it started (its agents' too) plus
Apple's speech and language model services. macOS doesn't say whose a service is, and other projects
use them too, so each of this study's live clients is charged the largest three (one per recognizer).

  memory.py            print what is held now
  memory.py --guard    check every 2 s; near the limit, end this study's own largest worker
"""
import os
import re
import signal
import subprocess
import sys
import time

LIMIT = 2500
ACT = 2200
MARK = "murmur-perf-2026-12"
SPEECH_CLIENT = re.compile(r"Release/(Probe|Murmur) |/Warm|MurmurCoreTests|SpareTests")
KEEP = re.compile(r"^(/\S*/)?(claude|caffeinate|zsh|/bin/zsh)\b|memory\.py")


def held():
    """[(MB, pid, command, may be ended)]"""
    rows = [l.split(None, 3) for l in subprocess.run(["ps", "-Ao", "pid=,ppid=,rss=,command="], capture_output=True, text=True).stdout.splitlines()]
    rows = [(int(p), int(pp), int(r) / 1024, c) for p, pp, r, c in rows if p.isdigit()]
    mine, grew = {p for p, _, _, c in rows if MARK in c}, True
    while grew:
        more = {p for p, pp, _, _ in rows if pp in mine} - mine
        grew = bool(more)
        mine |= more
    out = [(r, p, c, not KEEP.search(c)) for p, _, r, c in rows if p in mine]
    clients = sum(1 for p, _, _, c in rows if p in mine and SPEECH_CLIENT.search(c) and "/bin/zsh" not in c)
    speech = sorted(((r, p, c, False) for p, _, r, c in rows if "localspeechrecognition.xpc" in c), reverse=True)
    out += speech[:3 * clients]
    if any("Release/Picker" in c for p, _, _, c in rows if p in mine):
        out += [(r, p, c, False) for p, _, r, c in rows if "TGOnDeviceInferenceProviderService" in c]
    return sorted(out, reverse=True)


if __name__ == "__main__":
    if "--guard" not in sys.argv:
        rows = held()
        for r, p, c, _ in rows:
            if r > 20: print(f"{r:6.0f} MB  {p}  {re.sub('/(Users|Applications|System)/[^ ]*/', '', c)[:100]}")
        print(f"{sum(r[0] for r in rows):6.0f} MB in all, limit {LIMIT}")
        sys.exit()
    peak = 0
    while True:
        rows = held()
        now = sum(r[0] for r in rows)
        if now > peak:
            peak = now
            print(f"{time.strftime('%H:%M:%S')} peak {peak:.0f} MB", flush=True)
        if now > ACT:
            victim = next((r for r in rows if r[3]), None)
            if victim:
                print(f"{time.strftime('%H:%M:%S')} {now:.0f} MB: ending {victim[1]} ({victim[0]:.0f} MB) {victim[2][:120]}", flush=True)
                try: os.kill(victim[1], signal.SIGTERM)
                except ProcessLookupError: pass
        time.sleep(1)
