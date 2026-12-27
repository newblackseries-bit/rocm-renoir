#!/usr/bin/env bash
# Checks that every pinned download still exists, without downloading the
# packages: the .debs and the TheRock tarball by HTTP status and size, and the
# llama.cpp commit by fetching it. Pins are read from the scripts themselves.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=install.sh
. "${REPO_DIR}/install.sh"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
# Used by the functions from install.sh.
CACHE_DIR="$WORK"
PACKAGES_TXT="${WORK}/Packages.txt"

failures=0
ok() { echo "OK: $1"; }
bad() { echo "FAIL: $1"; failures=$((failures + 1)); }

check_url() { # name url expected-size
  local headers size
  if ! headers="$(curl -fsSIL --retry 3 --max-time 60 "$2" 2>&1)"; then
    bad "$1: $2: ${headers##*$'\n'}"
    return
  fi
  size="$(tr -d '\r' <<<"$headers" | awk 'tolower($1) == "content-length:" { s = $2 } END { print s }')"
  if [[ "$size" == "$3" ]]; then
    ok "$1 ($size bytes)"
  else
    bad "$1: $2 is ${size:-of unknown size}, expected $3 bytes"
  fi
}

if fetch_packages_index; then
  for spec in "${DEB_SPECS[@]}"; do
    name="${spec%%=*}"
    ver="${spec#*=}"
    filename="$(pkg_field "$name" "$ver" Filename)"
    if [[ -z "$filename" ]]; then
      bad "$name $ver is not in the ROCm ${ROCM_VERSION} Packages index"
      continue
    fi
    check_url "$name $ver" "${ROCM_APT_BASE}/${filename}" "$(pkg_field "$name" "$ver" Size)"
  done
else
  bad "ROCm ${ROCM_VERSION} Packages index could not be fetched"
fi

check_url "TheRock nightly tarball" "$THEROCK_URL" "$THEROCK_SIZE"

llama_url="$(sed -n 's/^LLAMA_REPO_URL="\([^"]*\)".*/\1/p' "${REPO_DIR}/build-llama.sh")"
llama_commit="$(sed -n 's/^LLAMA_COMMIT="\([^"]*\)".*/\1/p' "${REPO_DIR}/build-llama.sh")"
git init -q "${WORK}/llama"
if [[ -n "$llama_url" && -n "$llama_commit" ]] \
    && git -C "${WORK}/llama" fetch -q --depth 1 --filter=tree:0 "$llama_url" "$llama_commit"; then
  ok "llama.cpp commit $llama_commit"
else
  bad "llama.cpp commit '${llama_commit}' could not be fetched from '${llama_url}'"
fi

if [[ $failures -ne 0 ]]; then
  echo "${failures} pinned downloads are broken"
  exit 1
fi
echo "all pinned downloads are available"
