#!/bin/zsh
# Timings for the warm-start part. Run alone on a quiet Mac; no mode opens the microphone.
#   ./run.sh logs         where past real mic openings spent their time (from the system log), 5 s
#   ./run.sh recognizers  cold, warm (today) and pre-built analyzers; 10 ms against 100 ms chunks, ~100 s
#   ./run.sh idle         a pre-built pair used after 75 s of waiting, ~80 s
#   ./run.sh memory       footprint, CPU and wakeups in each state; a speech service that dies, ~60 s
#   ./run.sh audio        PROXY: silence to the default output, engine and AUHAL starts, tap sizes, ~70 s
#   ./run.sh summary      print the tables again
set -euo pipefail
cd "$(dirname "$0")"
work="${MURMUR_PERF_DIR:-$HOME/scratch/murmur-perf-2026-12-24}"
out="$work/warm-start"
clips="${MURMUR_TUNING_DIR:-$work/data/Tuning}/eval/recordings"
warm=.build/out/Products/Release/Warm
mode="${1:-summary}"
[[ $mode == (summary|logs) ]] || swift build -c release --product Warm 2>&1 | grep -E "error|Build complete"
# Three short tune recordings; the text itself is never printed, only a hash.
wavs=("$clips"/T01.wav "$clips"/T03.wav "$clips"/T04.wav)
case $mode in
  logs) [[ -s "$out/opens.ndjson" ]] || python3 real_opens.py --export; python3 real_opens.py; exit ;;
  recognizers)
    : > "$out/recognizers.jsonl"
    for w in $wavs; do
      for _ in 1 2; do $warm recognizers --clip "$w" --path warm --reps 1 --seconds 3 >> "$out/recognizers.jsonl"; done
      $warm recognizers --clip "$w" --path warm --reps 4 --seconds 3 >> "$out/recognizers.jsonl"
      $warm recognizers --clip "$w" --path prebuilt --reps 3 --idle 0.5 --seconds 3 --spare >> "$out/recognizers.jsonl"
      $warm recognizers --clip "$w" --path prebuilt --reps 2 --idle 0.5 --seconds 3 --chunk 0.01067 >> "$out/recognizers.jsonl"
    done ;;
  idle) $warm recognizers --clip "$wavs[1]" --path prebuilt --reps 1 --idle 75 --seconds 3 > "$out/idle.jsonl" ;;
  memory) $warm memory --clip "$wavs[1]" > "$out/memory.jsonl"; $warm service-death --clip "$wavs[1]" > "$out/service-death.jsonl" ;;
  audio) $warm devices > "$out/audio.jsonl"; $warm tap >> "$out/audio.jsonl"; $warm audio --reps 4 --gap 1.5 >> "$out/audio.jsonl" ;;
  summary) ;;
  *) sed -n 2,9p "$0"; exit 2 ;;
esac
python3 summarize.py "$out" $([[ $mode == summary ]] || print $mode)
