#!/usr/bin/env bash
set -euo pipefail

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

if [[ $# -lt 1 || $# -gt 3 ]]; then
  echo "usage: $0 <path-to-RhythmHeavenWiiPort.app> [device|simulator|tvos|tvos-simulator] [--allow-bundled-game-data]" >&2
  exit 64
fi

APP_BUNDLE="$1"
MODE="${2:-device}"
ALLOW_BUNDLED=0
if [[ "${3:-}" == "--allow-bundled-game-data" ]]; then
  ALLOW_BUNDLED=1
fi
BINARY="${APP_BUNDLE}/RhythmHeavenWiiPort"

if [[ ! -d "${APP_BUNDLE}" || ! -x "${BINARY}" ]]; then
  echo "ERROR: iOS app executable not found at ${BINARY}" >&2
  exit 65
fi

echo "=== iOS App Compliance Audit (${MODE}): ${APP_BUNDLE} ==="

# 1. Verify arm64 Mach-O executable
file_desc="$(file -b "${BINARY}")"
echo "[1/6] Architecture: ${file_desc}"
if [[ "${file_desc}" != *"Mach-O 64-bit executable arm64"* ]]; then
  echo "FAIL: binary is not an arm64 Mach-O executable" >&2
  exit 1
fi

# 2. Verify Mach-O platform & deployment target via vtool
vtool_out="$(xcrun vtool -show-build "${BINARY}")"
expected_platform="IOS"
if [[ "${MODE}" == "simulator" ]]; then
  expected_platform="IOSSIMULATOR"
elif [[ "${MODE}" == "tvos" ]]; then
  expected_platform="TVOS"
elif [[ "${MODE}" == "tvos-simulator" ]]; then
  expected_platform="TVOSSIMULATOR"
fi
echo "[2/6] Checking Mach-O build platform (${expected_platform}, minos 16.0)..."
if ! echo "${vtool_out}" | grep -q "platform ${expected_platform}"; then
  echo "FAIL: unexpected Mach-O platform:" >&2
  echo "${vtool_out}" >&2
  exit 1
fi
if ! echo "${vtool_out}" | grep -q "minos 16\.0"; then
  echo "FAIL: unexpected minos (expected 16.0):" >&2
  echo "${vtool_out}" >&2
  exit 1
fi
echo "  OK: platform ${expected_platform}, minos 16.0"

# 3. Verify strictly iOS system frameworks & /usr/lib (zero macOS-only / zero Homebrew)
echo "[3/6] Checking dynamic library dependencies (otool -L)..."
bad_deps=0
while IFS= read -r dep; do
  [[ -z "${dep}" ]] && continue
  case "${dep}" in
    /System/Library/Frameworks/AppKit.framework/*|\
    /System/Library/Frameworks/Cocoa.framework/*|\
    /System/Library/Frameworks/Carbon.framework/*|\
    /System/Library/Frameworks/IOKit.framework/*|\
    /System/Library/Frameworks/IOBluetooth.framework/*|\
    /System/Library/Frameworks/ForceFeedback.framework/*|\
    /System/Library/Frameworks/OpenGL.framework/*)
      echo "  FAIL: macOS-only framework linked on iOS: ${dep}" >&2
      bad_deps=$((bad_deps + 1))
      ;;
    /System/Library/*|/usr/lib/*) ;;
    *)
      echo "  FAIL: non-system dylib dependency: ${dep}" >&2
      bad_deps=$((bad_deps + 1))
      ;;
  esac
done < <(otool -L "${BINARY}" | tail -n +2 | awk '{print $1}')
if [[ "${bad_deps}" -ne 0 ]]; then
  echo "FAIL: found ${bad_deps} invalid dylib/framework dependencies" >&2
  exit 1
fi
echo "  OK: iOS system frameworks & /usr/lib only"

# 4. Zero-JIT, zero-RWX, zero private SecTranslocate, and embedded static module check
echo "[4/6] Scanning symbol table for JIT/RWX/private APIs & static module..."
if ! nm -g "${BINARY}" | grep -q '_staticrecomp_get_module'; then
  echo "FAIL: _staticrecomp_get_module not statically linked into binary" >&2
  exit 1
fi
forbidden_syms="$(nm "${BINARY}" 2>/dev/null | grep -E 'JitArm64|Jit64|CachedInterpreter|VertexLoaderARM64|Arm64Emitter|DSPJit|x64Emitter|pthread_jit_write_protect|InitFastmemArena|SecTranslocate' || true)"
if [[ -n "${forbidden_syms}" ]]; then
  echo "FAIL: found forbidden JIT/private symbols:" >&2
  echo "${forbidden_syms}" | head -n 30 >&2
  exit 1
fi
if strings "${BINARY}" | grep -q 'Failed to allocate executable memory'; then
  echo "FAIL: active AllocateExecutableMemory implementation linked into binary" >&2
  exit 1
fi
if strings "${BINARY}" | grep -q 'SecTranslocateIsTranslocatedURL'; then
  echo "FAIL: private macOS SecTranslocate string found in iOS binary" >&2
  exit 1
fi
echo "  OK: 0 JIT/RWX/private symbols; _staticrecomp_get_module embedded"

# 5. Validate Info.plist, PrivacyInfo.xcprivacy, and Dolphin Sys bundle data
echo "[5/6] Validating Info.plist, PrivacyInfo.xcprivacy, and bundled Sys data..."
plutil -lint "${APP_BUNDLE}/Info.plist" >/dev/null
if [[ -f "${APP_BUNDLE}/PrivacyInfo.xcprivacy" ]]; then
  plutil -lint "${APP_BUNDLE}/PrivacyInfo.xcprivacy" >/dev/null
else
  echo "FAIL: PrivacyInfo.xcprivacy missing from app bundle" >&2
  exit 1
fi
if [[ "${MODE}" == "tvos" || "${MODE}" == "tvos-simulator" ]]; then
  if [[ -f "${APP_BUNDLE}/Settings.bundle/Root.plist" ]]; then
    plutil -lint "${APP_BUNDLE}/Settings.bundle/Root.plist" >/dev/null
  else
    echo "FAIL: Settings.bundle/Root.plist missing from tvOS app bundle" >&2
    exit 1
  fi
  TOPSHELF_EXT="${APP_BUNDLE}/PlugIns/RHFTopShelfExtension.appex"
  if [[ -d "${TOPSHELF_EXT}" ]]; then
    EXT_BIN="${TOPSHELF_EXT}/RHFTopShelfExtension"
    if [[ ! -x "${EXT_BIN}" ]]; then
      echo "FAIL: RHFTopShelfExtension executable missing at ${EXT_BIN}" >&2
      exit 1
    fi
    plutil -lint "${TOPSHELF_EXT}/Info.plist" >/dev/null
    if [[ -f "${TOPSHELF_EXT}/PrivacyInfo.xcprivacy" ]]; then
      plutil -lint "${TOPSHELF_EXT}/PrivacyInfo.xcprivacy" >/dev/null
    fi
    if [[ ! -f "${TOPSHELF_EXT}/TopShelfHero-1x.png" || ! -f "${TOPSHELF_EXT}/TopShelfHero-2x.png" ]]; then
      echo "FAIL: TopShelfHero-{1x,2x}.png missing from ${TOPSHELF_EXT}" >&2
      exit 1
    fi
    ext_vtool="$(xcrun vtool -show-build "${EXT_BIN}")"
    if ! echo "${ext_vtool}" | grep -q "platform ${expected_platform}"; then
      echo "FAIL: unexpected RHFTopShelfExtension Mach-O platform:" >&2
      echo "${ext_vtool}" >&2
      exit 1
    fi
    echo "  OK: embedded PlugIns/RHFTopShelfExtension.appex verified (${expected_platform}, 1x+2x 16:9 hero)"
  fi
fi
if [[ ! -f "${APP_BUNDLE}/Sys/GameSettings/SOM.ini" ]]; then
  echo "FAIL: Sys/GameSettings/SOM.ini missing from app bundle" >&2
  exit 1
fi
echo "  OK: Info.plist, PrivacyInfo.xcprivacy, and Sys/GameSettings/SOM.ini valid"

# 6. Verify BYOD hygiene (unless personal --allow-bundled-game-data) & zero host path leaks
echo "[6/6] Checking BYOD hygiene and host path leaks..."
if [[ "${ALLOW_BUNDLED}" -eq 1 ]]; then
  if [[ ! -f "${APP_BUNDLE}/GameData/sys/main.dol" || ! -d "${APP_BUNDLE}/GameData/files" ]]; then
    echo "FAIL: --allow-bundled-game-data specified, but GameData/sys/main.dol or GameData/files missing" >&2
    exit 1
  fi
  echo "  OK: personal self-contained GameData/ verified inside app bundle"
else
  disc_hits="$(find "${APP_BUNDLE}" -type f \( -iname '*.rvz' -o -iname '*.iso' -o -iname '*.wbfs' -o -iname '*.gcz' -o -iname '*.wia' -o -iname '*.dol' -o -iname '*.brsar' \) || true)"
  if [[ -n "${disc_hits}" ]]; then
    echo "FAIL: copyrighted game files found inside app bundle:" >&2
    echo "${disc_hits}" >&2
    exit 1
  fi
  echo "  OK: 0 copyrighted disc assets bundled"
fi
path_leaks="$(strings "${BINARY}" | grep -E '/Users/|/Volumes/' | head -n 10 || true)"
if [[ -n "${path_leaks}" ]]; then
  echo "WARN: host path strings detected (check prefix-map):" >&2
  echo "${path_leaks}" >&2
fi

app_size="$(du -sh "${APP_BUNDLE}" | awk '{print $1}')"
bin_size="$(ls -lh "${BINARY}" | awk '{print $5}')"
echo "=== iOS AUDIT PASSED (App: ${app_size}, Binary: ${bin_size}) ==="
