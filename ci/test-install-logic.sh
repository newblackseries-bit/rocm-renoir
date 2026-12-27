#!/usr/bin/env bash
# Tests the re-run and download-error logic of install.sh without root, a GPU
# or the real packages: its functions run against small stand-in files in a
# temporary directory.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=install.sh
. "${REPO_DIR}/install.sh"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
OUT="${WORK}/out.txt"

# Everything install.sh writes to, moved into the temporary directory.
ROCM_PREFIX="${WORK}/opt/rocm"
TENSILE_MERGED="${WORK}/opt/tensile-merged"
CACHE_DIR="${WORK}/cache"
DEB_CACHE="${CACHE_DIR}/debs"
STATE_DIR="${CACHE_DIR}/state"
SCRATCH_DIR="${CACHE_DIR}/scratch"
# shellcheck disable=SC2034 # used by install.sh
PACKAGES_TXT="${CACHE_DIR}/Packages.txt"
GFX900_FLAT="${SCRATCH_DIR}/gfx900-flat"
mkdir -p "$DEB_CACHE" "$STATE_DIR" "$SCRATCH_DIR"

# Stand-in tarball: 3 gfx900 files. Stand-in debs: 2 stock Tensile files.
gfx="${WORK}/src/lib/rocblas/library/gfx900"
mkdir -p "$gfx"
for f in TensileLibrary_lazy_gfx900.dat Kernels.so-000-gfx900.hsaco extra.co; do
  echo "$f" > "${gfx}/$f"
done
tarball="${CACHE_DIR}/${THEROCK_TARBALL_NAME}"
tar -czf "$tarball" -C "${WORK}/src" lib
THEROCK_SHA256="$(sha256sum "$tarball" | cut -d' ' -f1)"
# shellcheck disable=SC2034 # used by install.sh
{ PREFIX_TENSILE_COUNT=2 GFX900_TENSILE_COUNT=3 MERGED_TENSILE_COUNT=5; }

deb_dest() { echo "$1"; }
dpkg() { # -x package root
  local root="$3/opt/rocm-${ROCM_VERSION}"
  mkdir -p "${root}/bin" "${root}/lib/rocblas/library"
  if [[ "$2" == hipblaslt ]]; then
    echo lib > "${root}/lib/libhipblaslt.so.1"
    return
  fi
  echo rocminfo > "${root}/bin/rocminfo"
  chmod +x "${root}/bin/rocminfo"
  echo a > "${root}/lib/rocblas/library/a.dat"
  echo b > "${root}/lib/rocblas/library/b.dat"
}

failures=0
check() { # name command...
  local name="$1"
  shift
  if "$@"; then
    echo "PASS: $name"
  else
    echo "FAIL: $name"
    sed 's/^/    /' "$OUT"
    failures=$((failures + 1))
  fi
}
says() { grep -qF -- "$1" "$OUT"; }
silent_on() { ! says "$1"; }

# Run in a separate shell process so that "set -e" and "exit" act as they do
# in install.sh; an "if" or "||" around the call would switch "set -e" off.
rc=0
run() {
  set +e
  ( set -e; "$@" ) > "$OUT" 2>&1
  rc=$?
  set -e
}
steps() { extract_debs; fetch_gfx900_tensile; build_tensile_merged; }
succeeded() { [[ $rc -eq 0 ]]; }
failed() { [[ $rc -ne 0 ]]; }
skipped() { [[ "$(grep -c 'skipping$' "$OUT")" -eq "$1" ]]; }

run steps
check "first run succeeds" succeeded
check "first run skips nothing" skipped 0
run steps
check "unchanged re-run skips all 3 steps" skipped 3

rm "${TENSILE_MERGED}/extra.co"
run steps
check "missing merged file is restored" test -f "${TENSILE_MERGED}/extra.co"
check "missing merged file is reported" says "tensile-merged: 1 of 5 files"
check "only the merge step is redone" skipped 2

: > "${TENSILE_MERGED}/a.dat"
run steps
check "truncated merged file is restored" test -s "${TENSILE_MERGED}/a.dat"

rm "${GFX900_FLAT}/extra.co"
run steps
check "missing gfx900 file is restored" test -f "${GFX900_FLAT}/extra.co"

rm "${ROCM_PREFIX}/lib/libhipblaslt.so.1"
run steps
check "missing ROCm file is restored" test -f "${ROCM_PREFIX}/lib/libhipblaslt.so.1"

rm "${STATE_DIR}/tensile-merged"
echo stray > "${TENSILE_MERGED}/stray.dat"
run steps
check "leftovers do not break a rebuild" succeeded

: > "${STATE_DIR}/debs-extracted"
run steps
check "marker from an older install.sh is redone" skipped 2

# From here on, curl is a stand-in that ends with a chosen status.
curl() { printf '%s' "$FAKE_HTTP"; return "$FAKE_RC"; }
try_download() { # http-status curl-exit
  FAKE_HTTP="$1" FAKE_RC="$2"
  run download "some-package 1.0" "https://example.invalid/f.deb" "${WORK}/f.part"
}
try_download 200 0
check "successful download returns 0" succeeded
try_download 404 22
check "HTTP 404 fails" failed
check "HTTP 404 names the file" says "download failed: some-package 1.0"
check "HTTP 404 says stop" says "STOP: the server refuses"
try_download 503 22
check "HTTP 503 says re-run" says "then re-run install.sh"
check "HTTP 503 does not say stop" silent_on "STOP"
try_download 000 6
check "DNS failure says re-run" says "network problem"
try_download 200 18
check "broken transfer says re-run" says "network problem"
try_download 200 23
check "full disk is named" says "Free disk space"
try_download 000 60
check "untrusted certificate says stop" says "STOP: no trusted HTTPS"

rm "$tarball" "${STATE_DIR}/gfx900-extracted"
FAKE_HTTP=404 FAKE_RC=22
run steps
check "failed tarball download ends the install" failed
check "failed tarball download names the tarball" says "download failed: TheRock nightly tarball"

if [[ $failures -ne 0 ]]; then
  echo "install logic: FAILED"
  exit 1
fi
echo "install logic: OK"
