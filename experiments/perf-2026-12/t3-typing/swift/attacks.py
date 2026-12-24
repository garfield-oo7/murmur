#!/usr/bin/env python3
"""The tables run.sh freeze, user, emoji and after printed, from the attacks folder. No dictated text in them."""
import os, re
folder = os.path.join(os.environ.get("MURMUR_WORK", os.path.expanduser("~/scratch/murmur-perf-2026-12-24/t3-typing")), "attacks")
for name in sorted(os.listdir(folder)):
    print("--", name[:-4])
    for line in open(os.path.join(folder, name)):
        if re.match(r"\s*\d+ .*\|", line): print(line.rstrip()[:150])
