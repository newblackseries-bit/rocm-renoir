#!/usr/bin/env bash
# Builds llama.cpp with HIP support for gfx900 on top of the stack installed
# by install.sh. The commit is pinned: it is the exact build that produced
# embedding vectors matching the Vulkan reference at cosine 0.99992+ on a
# Ryzen 5 PRO 4650G.
set -euo pipefail

LLAMA_REPO_URL="https://github.com/ggml-org/llama.cpp.git"
LLAMA_COMMIT="8642541b255bfb5dc39cd351a178be09013a55d6" # tag v0.8.0

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_DIR="${SCRIPT_DIR}/build/llama.cpp"
BUILD_DIR="${SRC_DIR}/build-rocm"
PROFILE_FILE="/etc/profile.d/rocm-gfx900.sh"

log() { printf '[llama] %s\n' "$*"; }
die() { printf '[llama] ERROR: %s\n' "$*" >&2; exit 1; }

[[ -f "$PROFILE_FILE" ]] || die "${PROFILE_FILE} not found - run ./install.sh first"
# shellcheck disable=SC1090,SC1091
. "$PROFILE_FILE"
[[ -x "${ROCM_PATH}/bin/hipcc" ]] || die "hipcc not found under ${ROCM_PATH} - run ./install.sh first"

# Install only the build tools that are actually missing.
declare -A PKG_FOR=( [git]=git [cmake]=cmake [ninja]=ninja-build [make]=make [g++]=g++ )
missing=()
for cmd in "${!PKG_FOR[@]}"; do
  command -v "$cmd" >/dev/null 2>&1 || missing+=("${PKG_FOR[$cmd]}")
done
if (( ${#missing[@]} > 0 )); then
  log "installing missing build tools: ${missing[*]}"
  SUDO=()
  if [[ $EUID -ne 0 ]]; then
    command -v sudo >/dev/null 2>&1 || die "need root or sudo to install: ${missing[*]}"
    SUDO=(sudo)
  fi
  export DEBIAN_FRONTEND=noninteractive
  "${SUDO[@]}" apt-get update
  "${SUDO[@]}" apt-get install -y "${missing[@]}"
fi

mkdir -p "$(dirname "$SRC_DIR")"
if [[ -d "${SRC_DIR}/.git" ]]; then
  log "updating existing llama.cpp checkout"
  git -C "$SRC_DIR" fetch --tags origin
else
  log "cloning llama.cpp"
  git clone "$LLAMA_REPO_URL" "$SRC_DIR"
fi
git -C "$SRC_DIR" checkout "$LLAMA_COMMIT"
actual="$(git -C "$SRC_DIR" rev-parse HEAD)"
[[ "$actual" == "$LLAMA_COMMIT" ]] \
  || die "llama.cpp HEAD is $actual, expected pinned $LLAMA_COMMIT - refusing to build"

log "configuring (GGML_HIP=ON, AMDGPU_TARGETS=gfx900)"
cmake -S "$SRC_DIR" -B "$BUILD_DIR" -G Ninja \
  -DGGML_HIP=ON -DAMDGPU_TARGETS=gfx900 \
  -DCMAKE_BUILD_TYPE=Release

log "building llama-server"
cmake --build "$BUILD_DIR" --target llama-server -j "$(nproc)"

echo
log "build finished: ${BUILD_DIR}/bin/llama-server"
cat <<EOF

Run it as an embedding server (bge-m3 example, the verified workload):

  source ${PROFILE_FILE}
  ${BUILD_DIR}/bin/llama-server -m /path/to/bge-m3.gguf \\
      --embedding --pooling cls -ngl 99 -c 8192

The environment from ${PROFILE_FILE} (HSA override + merged Tensile path)
must be active in the shell that starts the server.
EOF
