#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
BIN="$ROOT_DIR/build/standalone/RhythmHeavenWiiPort"

if [ ! -x "$BIN" ]; then
  echo "Standalone binary not built yet. Run:" >&2
  echo "  cmake -S . -B build/standalone -G Ninja -DCMAKE_BUILD_TYPE=Release" >&2
  echo "  cmake --build build/standalone --target RhythmHeavenWiiPort -j10" >&2
  exit 1
fi

mkdir -p "$ROOT_DIR/build/user-dir"
exec "$BIN" \
  --game "$ROOT_DIR/extracted/SOMJ01" \
  --user-dir "$ROOT_DIR/build/user-dir" \
  --graphics Metal \
  --audio Cubeb \
  "$@"
