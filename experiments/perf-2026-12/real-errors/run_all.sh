#!/bin/sh
# Rebuilds every real-errors number from the private data copy. The hand-made inputs (read.json,
# blind.json, verdicts.json, hand-categories.json) and sent-extra.jsonl (fetch_sent.py) must exist.
set -e
cd "$(dirname "$0")"
for s in blind_score budget read_score rules terms formatting; do echo "== $s"; python3 $s.py; done
