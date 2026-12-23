#!/bin/bash
# Reruns the randomized comparison: EDITS=500 SHARDS=6 compare.sh. About a minute per 100 edits on a quiet Mac.
here="$(cd "$(dirname "$0")" && pwd)"; export MURMUR_WORK="${MURMUR_WORK:-$HOME/scratch/murmur-perf-2026-12-24/t3-typing}"
export TAG="${TAG:-compare}"; shards="${SHARDS:-6}"; mkdir -p "$MURMUR_WORK/parts"; rm -f "$MURMUR_WORK/parts/$TAG"-*.json
for ((i = 0; i < shards; i++)); do SHARD="$i/$shards" "$here/electron.sh" "$here/${SCRIPT:-compare.cjs}" 2>"$MURMUR_WORK/parts/$TAG-$i.err" & done; wait
python3 "$here/summary.py" "$TAG"
