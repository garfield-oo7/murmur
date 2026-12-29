#!/bin/bash
# electron.sh <script.cjs> [args]: runs a harness script inside the hidden Electron window.
unset ELECTRON_RUN_AS_NODE
export R="$(cd "$(dirname "$0")" && pwd)"
export MURMUR_WORK="${MURMUR_WORK:-$HOME/scratch/murmur-perf-2026-12-24/t3-typing}"
exec perl -e 'alarm shift; exec @ARGV' "${LIMIT:-600}" "$MURMUR_WORK/electron/node_modules/electron/dist/Electron.app/Contents/MacOS/Electron" "$@" 2> >(grep -v "sandbox_extension\|IMKClient\|IMKInput\|TSM" >&2)
