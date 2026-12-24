#!/bin/zsh
# Runs the shipped PieceEditor.swift, compiled as it is, against T3's real message box in a hidden window.
#   run.sh replay | freeze | user | emoji | after      e.g. ENGINES=new ONLY='^late repeat' run.sh freeze
set -e
here=${0:A:h}; core=${here:h:h:h:h}/Sources/MurmurCore
export MURMUR_WORK=${MURMUR_WORK:-$HOME/scratch/murmur-perf-2026-12-24/t3-typing}
swiftc -O -swift-version 6 -o $MURMUR_WORK/bridge $core/*.swift $here/main.swift
${here:h}/electron.sh $here/$1.cjs
if [ $1 = replay ]; then python3 $here/replay.py; fi
