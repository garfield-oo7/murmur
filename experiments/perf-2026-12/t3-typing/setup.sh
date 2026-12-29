#!/bin/bash
# Builds the typing harness from a T3 Code checkout: setup.sh <t3code checkout> <work folder> [tag]
# The T3 source stays in the work folder; nothing of it is copied into this repo.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; t3="$1"; work="$2"; tag="${3:-v0.1.17}"
mkdir -p "$work/tools" "$work/electron"
if [ ! -d "$work/t3src/apps/web/node_modules" ]; then
  mkdir -p "$work/t3src"; git -C "$t3" archive "$tag" | tar -x -C "$work/t3src"
  (cd "$work/tools" && echo '{"private":true}' > package.json && npm i --silent pnpm@12.26.0)
  (cd "$work/t3src" && CI=1 "$work/tools/node_modules/.bin/pnpm" install --filter "@t3tools/web..." --filter "@t3tools/scripts..." \
    --ignore-scripts --frozen-lockfile --store-dir "$work/pnpm-store")
fi
if [ ! -d "$work/electron/node_modules/electron/dist" ]; then
  (cd "$work/electron" && echo '{"private":true}' > package.json && npm i --silent electron@44.12.2 koffi playwright-core@1.64.1 \
    && node node_modules/electron/install.js)
fi
web="$work/t3src/apps/web"
mkdir -p "$web/src/murmur"; cp "$here/page/main.tsx" "$web/src/murmur/"; cp "$here/page/murmur.html" "$here/page/murmur.vite.config.ts" "$web/"
(cd "$web" && MURMUR_OUT="$work/page" ./node_modules/.bin/vp build --config murmur.vite.config.ts)
