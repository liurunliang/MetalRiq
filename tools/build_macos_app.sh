#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="${ROOT_DIR}/build/standalone"
OUT_DIR="${ROOT_DIR}/build/macos"
APP_BUNDLE="${OUT_DIR}/RhythmHeavenWiiPort.app"
BUNDLE_GAME_DATA=""
DUMP_DIR=""
PLACEHOLDER_LOGO=0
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
    --dump-dir) DUMP_DIR="$2"; shift 2 ;;
    --placeholder-logo) PLACEHOLDER_LOGO=1; shift ;;
    -h|--help)
      echo "usage: $0 [--bundle-game-data [extracted-dir]] [--dump-dir <extracted-dir>] [--placeholder-logo]"
      exit 0
      ;;
    *)
      echo "unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

LOGO_DUMP_DIR="${DUMP_DIR:-${BUNDLE_GAME_DATA:-${ROOT_DIR}/extracted/SOMJ01}}"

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
LOGO_ARGS=(
  --platform macos
  --dump-dir "${LOGO_DUMP_DIR}"
  --macos-icns "${ICNS_PATH}"
  --stamp "${OUT_DIR}/.rhf-logo-stamp.json"
)
if [[ "${PLACEHOLDER_LOGO}" -eq 1 ]]; then
  LOGO_ARGS+=(--placeholder)
fi
python3 "${ROOT_DIR}/tools/extract_logo.py" "${LOGO_ARGS[@]}"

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
