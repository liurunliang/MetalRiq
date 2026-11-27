#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="${ROOT_DIR}/build/standalone"
OUT_DIR="${ROOT_DIR}/build/macos"
APP_BUNDLE="${OUT_DIR}/RhythmHeavenWiiPort.app"
BUNDLE_GAME_DATA=""
JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 8)"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --bundle-game-data)
      if [[ $# -ge 2 && "$2" != --* ]]; then
        BUNDLE_GAME_DATA="$2"; shift 2
      else
        BUNDLE_GAME_DATA="${ROOT_DIR}/extracted/SOMJ01"; shift
      fi
      ;;
    -h|--help)
      echo "usage: $0 [--bundle-game-data [extracted-dir]]"
      exit 0
      ;;
    *)
      echo "unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

echo "=== Building macOS Zero-JIT single binary ==="
if [[ ! -f "${BUILD_DIR}/build.ninja" ]]; then
  cmake -S "${ROOT_DIR}" -B "${BUILD_DIR}" -G Ninja -DCMAKE_BUILD_TYPE=Release
fi
cmake --build "${BUILD_DIR}" --target RhythmHeavenWiiPort -j"${JOBS}"

BIN_SRC="${BUILD_DIR}/RhythmHeavenWiiPort"
if [[ ! -x "${BIN_SRC}" ]]; then
  echo "ERROR: built binary not found at ${BIN_SRC}" >&2
  exit 1
fi

echo "=== Generating macOS AppIcon.icns ==="
mkdir -p "${OUT_DIR}"
ICNS_PATH="${OUT_DIR}/AppIcon.icns"
python3 - "${ICNS_PATH}" <<'PYEOF'
import math, struct, sys, zlib

def make_png(size):
    raw = bytearray()
    cx = cy = size / 2.0
    for y in range(size):
        raw.append(0)
        for x in range(size):
            dx, dy = (x - cx) / size, (y - cy) / size
            r = math.hypot(dx, dy)
            # macOS squircle-like rounded mask
            ax, ay = abs(dx) * 2.0, abs(dy) * 2.0
            in_icon = (ax ** 5 + ay ** 5) <= (0.86 ** 5)
            if not in_icon:
                raw.extend((0, 0, 0, 0))
                continue
            t = min(1.0, max(0.0, (x + y) / (2.0 * size)))
            R = int(238 * (1 - 0.35 * t) + 250 * 0.35 * t)
            G = int(68 * (1 - t) + 178 * t)
            B = int(78 * (1 - t) + 46 * t)
            if 0.21 < r < 0.27 or r < 0.12:
                R, G, B = 255, 250, 244
            raw.extend((R, G, B, 255))
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xffffffff)
    png = b"\x89PNG\r\n\x1a\n"
    png += chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(bytes(raw), 6))
    png += chunk(b"IEND", b"")
    return png

entries = [
    (b"ic07", 128),
    (b"ic08", 256),
    (b"ic09", 512),
    (b"ic10", 1024),
]
body = bytearray()
for ostype, sz in entries:
    png = make_png(sz)
    body.extend(ostype)
    body.extend(struct.pack(">I", 8 + len(png)))
    body.extend(png)

icns = b"icns" + struct.pack(">I", 8 + len(body)) + bytes(body)
with open(sys.argv[1], "wb") as f:
    f.write(icns)
print(f"Generated {sys.argv[1]} ({len(icns)} bytes)")
PYEOF

echo "=== Assembling ${APP_BUNDLE} ==="
PRESERVE_GAMEDATA=""
if [[ -z "${BUNDLE_GAME_DATA}" && -d "${APP_BUNDLE}/Contents/Resources/GameData" ]]; then
  PRESERVE_GAMEDATA="${OUT_DIR}/.GameData-preserve"
  rm -rf "${PRESERVE_GAMEDATA}"
  mv "${APP_BUNDLE}/Contents/Resources/GameData" "${PRESERVE_GAMEDATA}"
fi

rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"
cp "${BIN_SRC}" "${APP_BUNDLE}/Contents/MacOS/RhythmHeavenWiiPort"
strip -S "${APP_BUNDLE}/Contents/MacOS/RhythmHeavenWiiPort"
cp "${ROOT_DIR}/macos/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"
cp "${ICNS_PATH}" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
cp -R "${ROOT_DIR}/refs/ModernGekko/vendor/dolphin/Data/Sys" "${APP_BUNDLE}/Contents/Resources/Sys"
printf 'APPL????' > "${APP_BUNDLE}/Contents/PkgInfo"

if [[ -n "${BUNDLE_GAME_DATA}" ]]; then
  if [[ ! -f "${BUNDLE_GAME_DATA}/sys/boot.bin" || ! -f "${BUNDLE_GAME_DATA}/sys/main.dol" || ! -d "${BUNDLE_GAME_DATA}/files" ]]; then
    echo "ERROR: invalid SOMJ01 directory: ${BUNDLE_GAME_DATA}" >&2
    exit 1
  fi
  echo "=== Bundling personal game assets into Contents/Resources/GameData ==="
  cp -R "${BUNDLE_GAME_DATA}" "${APP_BUNDLE}/Contents/Resources/GameData"
elif [[ -n "${PRESERVE_GAMEDATA}" ]]; then
  mv "${PRESERVE_GAMEDATA}" "${APP_BUNDLE}/Contents/Resources/GameData"
fi

echo "=== Validating Info.plist & Ad-hoc Signing ==="
plutil -lint "${APP_BUNDLE}/Contents/Info.plist"
codesign --force --deep --sign - "${APP_BUNDLE}"
codesign --verify --deep --strict "${APP_BUNDLE}"

echo "=== Running Zero-JIT Compliance Audit ==="
"${ROOT_DIR}/tools/audit_zero_jit.sh" "${APP_BUNDLE}/Contents/MacOS/RhythmHeavenWiiPort"

app_size="$(du -sh "${APP_BUNDLE}" | awk '{print $1}')"
echo "=== macOS App Bundle Ready: ${APP_BUNDLE} (${app_size}) ==="
