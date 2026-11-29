#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

if [[ ! -d "${DEVELOPER_DIR}" ]]; then
  echo "ERROR: Full Xcode developer directory not found at ${DEVELOPER_DIR}" >&2
  exit 1
fi

MODE="device"
TEAM_ID=""
BUNDLE_ID="dev.rhythmheavenwiiport.tvos"
BUNDLE_GAME_DATA="${ROOT_DIR}/extracted/SOMJ01"
DUMP_DIR=""
PLACEHOLDER_LOGO=0
ENABLE_TOPSHELF_EXT="ON"
CLEAN=0
RECONFIGURE=0
JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 8)"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --device) MODE="device"; shift ;;
    --simulator) MODE="simulator"; shift ;;
    --team) TEAM_ID="$2"; shift 2 ;;
    --bundle-id) BUNDLE_ID="$2"; shift 2 ;;
    --bundle-game-data)
      if [[ $# -ge 2 && "$2" != --* ]]; then
        BUNDLE_GAME_DATA="$2"; shift 2
      else
        BUNDLE_GAME_DATA="${ROOT_DIR}/extracted/SOMJ01"; shift
      fi
      ;;
    --no-bundle-game-data) BUNDLE_GAME_DATA=""; shift ;;
    --dump-dir) DUMP_DIR="$2"; shift 2 ;;
    --placeholder-logo) PLACEHOLDER_LOGO=1; shift ;;
    --no-topshelf-ext) ENABLE_TOPSHELF_EXT="OFF"; shift ;;
    --reconfigure) RECONFIGURE=1; shift ;;
    --clean) CLEAN=1; shift ;;
    -h|--help)
      echo "usage: $0 [--device|--simulator] [--team <TEAM_ID>] [--bundle-id <id>] [--bundle-game-data [dir]|--no-bundle-game-data] [--dump-dir <extracted-dir>] [--placeholder-logo] [--no-topshelf-ext] [--reconfigure] [--clean]"
      exit 0
      ;;
    *)
      echo "unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

LOGO_DUMP_DIR="${DUMP_DIR:-${BUNDLE_GAME_DATA:-${ROOT_DIR}/extracted/SOMJ01}}"
USE_DUMP_LOGO="ON"
if [[ "${PLACEHOLDER_LOGO}" -eq 1 ]]; then
  USE_DUMP_LOGO="OFF"
fi

if [[ "${MODE}" == "device" ]]; then
  SDK="appletvos"
  BUILD_DIR="${ROOT_DIR}/build/tvos-device"
  APP_PATH="${BUILD_DIR}/Release-appletvos/RhythmHeavenWiiPort.app"
else
  SDK="appletvsimulator"
  BUILD_DIR="${ROOT_DIR}/build/tvos-simulator"
  APP_PATH="${BUILD_DIR}/Release-appletvsimulator/RhythmHeavenWiiPort.app"
fi

if [[ "${CLEAN}" -eq 1 ]]; then
  rm -rf "${BUILD_DIR}"
fi
mkdir -p "${BUILD_DIR}/DerivedData"

echo "=== Preparing tvOS AppIcon, Top Shelf & 16:9 Full-Screen Hero Assets ==="
LOGO_ARGS=(
  --platform tvos
  --dump-dir "${LOGO_DUMP_DIR}"
  --tvos-assets "${BUILD_DIR}/Assets.xcassets"
  --tvos-topshelf-dir "${BUILD_DIR}/TopShelfAssets"
  --stamp "${BUILD_DIR}/.rhf-logo-stamp.json"
)
if [[ "${PLACEHOLDER_LOGO}" -eq 1 ]]; then
  LOGO_ARGS+=(--placeholder)
fi
python3 "${ROOT_DIR}/tools/extract_logo.py" "${LOGO_ARGS[@]}"

if [[ -f "${BUILD_DIR}/CMakeCache.txt" ]]; then
  if ! grep -q '^RHF_USE_DUMP_LOGO:' "${BUILD_DIR}/CMakeCache.txt" || \
     ! grep -q "^RHF_TVOS_ENABLE_TOPSHELF_EXTENSION:BOOL=${ENABLE_TOPSHELF_EXT}$" "${BUILD_DIR}/CMakeCache.txt"; then
    echo "=== Stale tvOS Xcode project detected (Assets/TopShelf config changed); reconfiguring ==="
    RECONFIGURE=1
  fi
fi

if [[ ! -d "${BUILD_DIR}/RhythmHeavenWiiPort.xcodeproj" || ! -f "${BUILD_DIR}/CMakeCache.txt" || "${RECONFIGURE}" -eq 1 ]]; then
  echo "=== Configuring tvOS (${MODE} / ${SDK}) with DEVELOPER_DIR=${DEVELOPER_DIR} ==="
  # Clear any partial/poisoned CMake cache before configuring so Release flags are never left empty.
  rm -rf "${BUILD_DIR}/CMakeCache.txt" "${BUILD_DIR}/CMakeFiles"
  cmake -S "${ROOT_DIR}" -B "${BUILD_DIR}" -G Xcode \
    -DCMAKE_SYSTEM_NAME=tvOS \
    -DCMAKE_OSX_SYSROOT="${SDK}" \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=16.0 \
    -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY \
    -DCMAKE_C_FLAGS_RELEASE="-O3 -DNDEBUG" \
    -DCMAKE_CXX_FLAGS_RELEASE="-O3 -DNDEBUG" \
    -DCMAKE_OBJC_FLAGS_RELEASE="-O3 -DNDEBUG" \
    -DCMAKE_OBJCXX_FLAGS_RELEASE="-O3 -DNDEBUG" \
    -DRHF_TVOS_BUNDLE_ID="${BUNDLE_ID}" \
    -DRHF_DUMP_DIR="${LOGO_DUMP_DIR}" \
    -DRHF_USE_DUMP_LOGO="${USE_DUMP_LOGO}" \
    -DRHF_TVOS_ENABLE_TOPSHELF_EXTENSION="${ENABLE_TOPSHELF_EXT}"
else
  if [[ -f "${BUILD_DIR}/CMakeFiles/RhythmHeavenWiiPort.dir/Info.plist" ]]; then
    cp "${ROOT_DIR}/tvos/Info.plist" "${BUILD_DIR}/CMakeFiles/RhythmHeavenWiiPort.dir/Info.plist"
  fi
  if [[ -f "${BUILD_DIR}/CMakeFiles/RHFTopShelfExtension.dir/Info.plist" ]]; then
    cp "${ROOT_DIR}/tvos/TopShelfExtension/Info.plist" "${BUILD_DIR}/CMakeFiles/RHFTopShelfExtension.dir/Info.plist"
  fi
fi

if ! grep -qE '^CMAKE_CXX_FLAGS_RELEASE:STRING=.*-O[123s]' "${BUILD_DIR}/CMakeCache.txt" || \
   ! grep -qE '^CMAKE_C_FLAGS_RELEASE:STRING=.*-O[123s]' "${BUILD_DIR}/CMakeCache.txt"; then
  echo "ERROR: ${BUILD_DIR}/CMakeCache.txt has unoptimized Release flags; rerun with --reconfigure or --clean" >&2
  exit 1
fi

echo "=== Building RhythmHeavenWiiPort (${SDK}, Release, arm64) ==="
XCODE_SIGN_ARGS=(
  CODE_SIGNING_ALLOWED=NO
  CODE_SIGNING_REQUIRED=NO
  CODE_SIGN_IDENTITY=""
  DEVELOPMENT_TEAM=""
)
if [[ -n "${TEAM_ID}" ]]; then
  XCODE_SIGN_ARGS=(
    CODE_SIGNING_ALLOWED=YES
    CODE_SIGN_STYLE=Automatic
    DEVELOPMENT_TEAM="${TEAM_ID}"
  )
fi

xcodebuild \
  -project "${BUILD_DIR}/RhythmHeavenWiiPort.xcodeproj" \
  -scheme RhythmHeavenWiiPort \
  -configuration Release \
  -sdk "${SDK}" \
  -arch arm64 \
  -derivedDataPath "${BUILD_DIR}/DerivedData" \
  -jobs "${JOBS}" \
  "${XCODE_SIGN_ARGS[@]}" \
  build

if [[ ! -d "${APP_PATH}" ]]; then
  echo "ERROR: expected app bundle not found at ${APP_PATH}" >&2
  exit 1
fi

BIN_PATH="${APP_PATH}/RhythmHeavenWiiPort"
SIGN_IDENTITY=""
ENTITLEMENTS_PATH="${BUILD_DIR}/build/RhythmHeavenWiiPort.build/Release-${SDK}/RhythmHeavenWiiPort.app.xcent"
if [[ -n "${TEAM_ID}" ]]; then
  CERT_DIR="$(mktemp -d)"
  if codesign -dv --extract-certificates="${CERT_DIR}/cert" "${APP_PATH}" >/dev/null 2>&1 && [[ -f "${CERT_DIR}/cert0" ]]; then
    SIGN_IDENTITY="$(openssl x509 -inform DER -in "${CERT_DIR}/cert0" -noout -fingerprint -sha1 | awk -F= '{gsub(/:/, "", $2); print $2}')"
  fi
  rm -rf "${CERT_DIR}"
  if [[ -z "${SIGN_IDENTITY}" ]]; then
    SIGN_AUTHORITY="$(codesign -dvv "${APP_PATH}" 2>&1 | awk -F= '/^Authority=/ && !found {print $2; found=1}')"
    if [[ -n "${SIGN_AUTHORITY}" ]]; then
      SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -v auth="\"${SIGN_AUTHORITY}\"" 'index($0, auth) && !found {print $2; found=1}')"
    fi
    SIGN_IDENTITY="${SIGN_IDENTITY:-${SIGN_AUTHORITY}}"
  fi
fi
echo "=== Stripping debug symbols (-S) on ${BIN_PATH} ==="
xcrun strip -S "${BIN_PATH}"
if [[ -n "${TEAM_ID}" && -n "${SIGN_IDENTITY}" && -f "${ENTITLEMENTS_PATH}" ]]; then
  codesign --force --sign "${SIGN_IDENTITY}" --entitlements "${ENTITLEMENTS_PATH}" \
    --timestamp=none --generate-entitlement-der --strip-disallowed-xattrs "${APP_PATH}"
fi

if [[ "${MODE}" == "device" ]]; then
  IPA_SUFFIX="unsigned"
  if [[ -n "${TEAM_ID}" ]]; then
    IPA_SUFFIX="signed"
  fi
  if [[ -n "${BUNDLE_GAME_DATA}" ]]; then
    if [[ ! -f "${BUNDLE_GAME_DATA}/sys/boot.bin" || ! -f "${BUNDLE_GAME_DATA}/sys/main.dol" || ! -d "${BUNDLE_GAME_DATA}/files" ]]; then
      echo "ERROR: invalid extracted SOMJ01 directory: ${BUNDLE_GAME_DATA}" >&2
      exit 1
    fi
    IPA_NAME="RhythmHeavenWiiPort-tvos-bundled-${IPA_SUFFIX}.ipa"
    ZIP_LEVEL="-1"
  else
    IPA_NAME="RhythmHeavenWiiPort-tvos-${IPA_SUFFIX}.ipa"
    ZIP_LEVEL="-6"
  fi
  IPA_PATH="${BUILD_DIR}/${IPA_NAME}"
  STAGE_DIR="${BUILD_DIR}/ipa-stage"
  rm -rf "${STAGE_DIR}" "${IPA_PATH}"
  mkdir -p "${STAGE_DIR}/Payload"
  cp -R "${APP_PATH}" "${STAGE_DIR}/Payload/RhythmHeavenWiiPort.app"
  if [[ -n "${BUNDLE_GAME_DATA}" ]]; then
    echo "=== Bundling personal game assets into tvOS IPA Payload (for personal sideload only) ==="
    rm -rf "${STAGE_DIR}/Payload/RhythmHeavenWiiPort.app/GameData"
    cp -R "${BUNDLE_GAME_DATA}" "${STAGE_DIR}/Payload/RhythmHeavenWiiPort.app/GameData"
  else
    rm -rf "${STAGE_DIR}/Payload/RhythmHeavenWiiPort.app/GameData"
  fi
  if [[ -n "${TEAM_ID}" && -n "${SIGN_IDENTITY}" && -f "${ENTITLEMENTS_PATH}" ]]; then
    echo "=== Re-signing tvOS IPA Payload (${SIGN_IDENTITY}) ==="
    codesign --force --sign "${SIGN_IDENTITY}" --entitlements "${ENTITLEMENTS_PATH}" \
      --timestamp=none --generate-entitlement-der --strip-disallowed-xattrs \
      "${STAGE_DIR}/Payload/RhythmHeavenWiiPort.app"
  fi
  (cd "${STAGE_DIR}" && zip "${ZIP_LEVEL}" -qry "${IPA_PATH}" Payload)
  rm -rf "${STAGE_DIR}"
  echo "=== Packaged tvOS IPA: ${IPA_PATH} ($(ls -lh "${IPA_PATH}" | awk '{print $5}')) ==="
fi

echo "=== tvOS Build Complete ==="
echo "App bundle : ${APP_PATH}"
echo "Xcode proj : ${BUILD_DIR}/RhythmHeavenWiiPort.xcodeproj"
