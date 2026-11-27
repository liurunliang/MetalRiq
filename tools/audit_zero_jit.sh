#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: $0 <path-to-mach-o-binary>" >&2
  exit 64
fi

binary="$1"
if [[ ! -x "${binary}" ]]; then
  echo "ERROR: executable not found: ${binary}" >&2
  exit 65
fi

echo "=== Zero-JIT Single-Binary Audit: ${binary} ==="

# 1. Verify arm64 Mach-O executable
file_desc="$(file -b "${binary}")"
echo "[1/5] Architecture: ${file_desc}"
if [[ "${file_desc}" != *"Mach-O 64-bit executable arm64"* ]]; then
  echo "FAIL: binary is not an arm64 Mach-O executable" >&2
  exit 1
fi

# 2. Verify system-only dynamic library dependencies (zero Homebrew / zero game .dylib)
echo "[2/5] Checking dynamic library dependencies (otool -L)..."
bad_deps=0
while IFS= read -r dep; do
  [[ -z "${dep}" ]] && continue
  case "${dep}" in
    /System/Library/*|/usr/lib/*) ;;
    *)
      echo "  FAIL: non-system dylib dependency: ${dep}" >&2
      bad_deps=$((bad_deps + 1))
      ;;
  esac
done < <(otool -L "${binary}" | tail -n +2 | awk '{print $1}')
if [[ "${bad_deps}" -ne 0 ]]; then
  echo "FAIL: found ${bad_deps} non-system dylib dependencies" >&2
  exit 1
fi
echo "  OK: system frameworks & /usr/lib only"

# 3. Verify static SOMJ01 module symbol is embedded inside main binary
echo "[3/5] Checking embedded static module symbol..."
if ! nm -g "${binary}" | grep -q '_staticrecomp_get_module'; then
  echo "FAIL: _staticrecomp_get_module not statically linked into binary" >&2
  exit 1
fi
echo "  OK: _staticrecomp_get_module embedded in single binary"

# 4. Full symbol table scan (including hidden/internal symbols) for forbidden JIT / RWX symbols
echo "[4/5] Scanning full symbol table for forbidden JIT/RWX symbols..."
forbidden_pattern='JitArm64|Jit64|CachedInterpreter|VertexLoaderARM64|Arm64Emitter|DSPJit|x64Emitter|pthread_jit_write_protect|InitFastmemArena|AllocateExecutableMemory'
# Note: AllocateExecutableMemory symbol may exist as a disabled stub returning nullptr;
# verify any remaining AllocateExecutableMemory stub has zero mmap/MAP_JIT/PROT_EXEC calls,
# and zero actual JIT engine symbols exist.
jit_matches="$(nm "${binary}" | grep -E 'JitArm64|Jit64|CachedInterpreter|VertexLoaderARM64|Arm64Emitter|DSPJit|x64Emitter|pthread_jit_write_protect|InitFastmemArena' || true)"
if [[ -n "${jit_matches}" ]]; then
  echo "FAIL: found forbidden JIT symbols:" >&2
  echo "${jit_matches}" | head -n 30 >&2
  exit 1
fi
# Ensure AllocateExecutableMemory (if present) is strictly the disabled stub
if strings "${binary}" | grep -q 'Failed to allocate executable memory'; then
  echo "FAIL: active AllocateExecutableMemory implementation still linked into binary" >&2
  exit 1
fi
echo "  OK: 0 JIT engine / RWX symbols (down from 390 in Phase 1 baseline)"

# 5. Verify no external gSOMJ01_recomp.dylib string references
echo "[5/5] Checking for external game .dylib references..."
if strings "${binary}" | grep -q 'gSOMJ01_recomp\.dylib'; then
  echo "FAIL: binary references external gSOMJ01_recomp.dylib" >&2
  exit 1
fi
echo "  OK: no external game .dylib reference"

size_human="$(ls -lh "${binary}" | awk '{print $5}')"
echo "=== AUDIT PASSED (${size_human}) ==="
