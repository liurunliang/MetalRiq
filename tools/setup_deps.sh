#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
REFS_DIR="${ROOT_DIR}/refs"
PATCHES_DIR="${ROOT_DIR}/patches"

MODERNGEKKO_URL="https://github.com/ExpansionPak/ModernGekko.git"
MODERNGEKKO_SHA="a2e4e2b026a68d4848f20ebf16f0e0ddeb573957"

DOLRECOMP_URL="https://github.com/ExpansionPak/DolRecomp.git"
DOLRECOMP_SHA="02e27aca1c408cfcb2a4079a3a5b5ab3ae39d340"

clone_pinned() {
  local url="$1"
  local sha="$2"
  local dest="$3"

  if [[ -d "${dest}/.git" ]]; then
    echo "=== ${dest} already exists, skipping clone ==="
    return 0
  fi

  echo "=== Cloning ${url} @ ${sha:0:7} into ${dest} ==="
  mkdir -p "${dest}"
  git -C "${dest}" init -q
  git -C "${dest}" remote add origin "${url}"
  if ! git -C "${dest}" fetch --depth 1 origin "${sha}"; then
    git -C "${dest}" fetch origin
  fi
  git -C "${dest}" checkout --detach "${sha}"
}

apply_patch_idempotent() {
  local repo_dir="$1"
  local patch_file="$2"
  local label="$3"

  if git -C "${repo_dir}" apply --reverse --check "${patch_file}" 2>/dev/null; then
    echo "=== Patch already applied (${label}) ==="
  else
    echo "=== Applying patch (${label}) ==="
    git -C "${repo_dir}" apply --check "${patch_file}"
    git -C "${repo_dir}" apply "${patch_file}"
  fi
}

mkdir -p "${REFS_DIR}"

clone_pinned "${MODERNGEKKO_URL}" "${MODERNGEKKO_SHA}" "${REFS_DIR}/ModernGekko"

if [[ ! -e "${REFS_DIR}/ModernGekko/vendor/dolphin/.git" ]]; then
  echo "=== Initializing ModernGekko recursive submodules ==="
  if ! git -C "${REFS_DIR}/ModernGekko" submodule update --init --recursive --depth 1; then
    git -C "${REFS_DIR}/ModernGekko" submodule update --init --recursive
  fi
else
  echo "=== ModernGekko submodules already initialized, skipping submodule update ==="
fi

clone_pinned "${DOLRECOMP_URL}" "${DOLRECOMP_SHA}" "${REFS_DIR}/DolRecomp"
if [[ ! -e "${REFS_DIR}/DolRecomp/extern/tomlc17/.git" ]]; then
  git -C "${REFS_DIR}/DolRecomp" submodule update --init --recursive --depth 1 || \
    git -C "${REFS_DIR}/DolRecomp" submodule update --init --recursive
fi

apply_patch_idempotent \
  "${REFS_DIR}/ModernGekko" \
  "${PATCHES_DIR}/moderngekko.patch" \
  "ModernGekko"

apply_patch_idempotent \
  "${REFS_DIR}/ModernGekko/vendor/dolphin" \
  "${PATCHES_DIR}/recompcore-dolphin.patch" \
  "RecompCore (vendor/dolphin)"

apply_patch_idempotent \
  "${REFS_DIR}/ModernGekko/vendor/dolphin/Externals/curl/curl" \
  "${PATCHES_DIR}/curl-apple-pipe2.patch" \
  "curl (Apple pipe2 fix)"

echo ""
echo "=== Dependencies ready! ==="
echo "Next steps:"
echo "  1. Extract your legally dumped SOMJ01 RVZ disc image:"
echo "       python3 tools/extract_rvz.py /path/to/SOMJ01.rvz extracted/SOMJ01"
echo "  2. Build moderngekko-port and recompile SOMJ01:"
echo "       cmake -S refs/ModernGekko -B build/moderngekko -G Ninja -DCMAKE_BUILD_TYPE=Release"
echo "       cmake --build build/moderngekko --target moderngekko-port"
echo "       ./build/moderngekko/moderngekko-port build extracted/SOMJ01 --output build/modules"
echo "  3. Build macOS / iOS / tvOS targets:"
echo "       ./tools/build_macos_app.sh"
echo "       ./tools/build_ios.sh"
echo "       ./tools/build_tvos.sh"
