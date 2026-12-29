#!/bin/zsh
# Makes the private copy and the two builds the scripts here compare. Never writes to the real
# Murmur folder. Run from anywhere; needs about 1 GB free.
set -e
here=${0:A:h}; repo=${here:h:h}
work=${MURMUR_PERF_DIR:-$HOME/scratch/murmur-perf-2026-12-24}
mkdir -p $work/data && chmod 700 $work
[ -d $work/data/Tuning ] || cp -R "$HOME/Library/Application Support/Murmur/"{Tuning,Vocabulary.txt,History.jsonl} $work/data/
if [ ! -d $work/today-src ]; then   # Murmur before this work, plus the fix that lets a fresh build run sessions
  mkdir $work/today-src
  git -C $repo archive 7d41296 | tar -x -C $work/today-src
  git -C $repo show 6c3c302:Sources/Murmur/App/CommandLineTool.swift > $work/today-src/Sources/Murmur/App/CommandLineTool.swift
fi
swift build -c release -j 2 --package-path $work/today-src
swift build -c release -j 2 --package-path $repo
swift build -c release -j 2 --package-path $here/Probe
swift build -c release -j 2 --package-path $here/Picker
(cd $here && python3 history_model.py --write)
