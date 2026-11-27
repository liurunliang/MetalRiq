#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
MODULE="$(ls "$ROOT_DIR"/build/modules/SOMJ01/*/gSOMJ01_recomp.dylib | head -n 1)"

if [ -z "${MODULE:-}" ] || [ ! -f "$MODULE" ]; then
  echo "Module not built yet. Run build/moderngekko/moderngekko-port build extracted/SOMJ01 first." >&2
  exit 1
fi

mkdir -p "$ROOT_DIR/build/user-dir"
export RHF_DEBUG_INPUT="${RHF_DEBUG_INPUT:-0}"
exec "$ROOT_DIR/build/moderngekko/moderngekko-run" \
  --game "$ROOT_DIR/extracted/SOMJ01" \
  --module "$MODULE" \
  --user-dir "$ROOT_DIR/build/user-dir" \
  --graphics Metal \
  --audio Cubeb \
  --title "みんなのリズム天国 (SOMJ01 - Native ARM64 Recomp)" \
  --no-mods \
  "$@"
