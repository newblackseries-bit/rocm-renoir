#!/usr/bin/env bash
# ROCm on Renoir (gfx90c) - unofficial installer.
#
# AMD does not ship ROCm support for the gfx90c iGPU in Renoir APUs at all.
# This script installs the one combination verified to work on real hardware:
# the ROCm 7.2.4 apt userspace (ROCr 1.18), an HSA override that reports the
# chip as gfx900, and a merged rocBLAS Tensile library that includes the
# gfx900 kernels from a pinned TheRock nightly build.
set -euo pipefail

# --------------------------------------------------------------------------
# Pinned configuration. Every value here is part of the verified recipe.
# Do not bump versions casually: newer ROCm userlands do not work on this
# hardware (ROCr 1.21 from the nightlies segfaults during init).
# --------------------------------------------------------------------------
ROCM_VERSION="7.2.4"
ROCM_PREFIX="/opt/rocm-7.2.4"
ROCM_APT_BASE="https://repo.radeon.com/rocm/apt/7.2.4"
ROCM_DIST="noble"

GFX900_PREFIX="/opt/rocm-gfx900"
TENSILE_MERGED="${GFX900_PREFIX}/tensile-merged"

THEROCK_TARBALL_NAME="therock-dist-linux-gfx900-7.14.0a20260612.tar.gz"
THEROCK_URL="https://therock-nightly-tarball.s3.amazonaws.com/${THEROCK_TARBALL_NAME}"
THEROCK_SHA256="dfba7aa05056ca4a022355901c5915777307035b637c551bc17bce11b0d8c03b"
THEROCK_SIZE=3292670366

# File counts from the verified install. They are deterministic because every
# input above is pinned by version and hash, so a mismatch means the inputs
# changed and the recipe no longer applies.
PREFIX_TENSILE_COUNT=1793
GFX900_TENSILE_COUNT=182
MERGED_TENSILE_COUNT=1975

PROFILE_FILE="/etc/profile.d/rocm-gfx900.sh"

# name=version pairs. Filename and SHA-256 for each file are resolved from
# the Packages index of the AMD apt repo at install time, never assumed.
DEB_SPECS=(
  "rocblas=5.2.0.70204-93~24.04"
  "hsa-rocr=1.18.0.70204-93~24.04"
  "hip-runtime-amd=7.2.53211.70204-93~24.04"
  "rocminfo=1.0.0.70204-93~24.04"
  "hipcc=1.1.1.70204-93~24.04"
  "hip-dev=7.2.53211.70204-93~24.04"
  "rocblas-dev=5.2.0.70204-93~24.04"
  "rocm-llvm=22.0.0.26084.70204-93~24.04"
  "rocm-device-libs=1.0.0.70204-93~24.04"
  "rocprofiler-register=0.6.0.70204-93~24.04"
  "comgr=3.0.0.70204-93~24.04"
  "roctracer=4.1.70204.70204-93~24.04"
  "hipblas=3.2.0.70204-93~24.04"
  "hipblas-dev=3.2.0.70204-93~24.04"
  "hipblas-common-dev=1.4.0.70204-93~24.04"
  "hsa-rocr-dev=1.18.0.70204-93~24.04"
  "rocsolver=3.32.0.70204-93~24.04"
  "hipblaslt=1.2.2.70204-93~24.04"
)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CACHE_DIR="${SCRIPT_DIR}/cache"
DEB_CACHE="${CACHE_DIR}/debs"
STATE_DIR="${CACHE_DIR}/state"
SCRATCH_DIR="${CACHE_DIR}/scratch"
PACKAGES_TXT="${CACHE_DIR}/Packages.txt"
GFX900_FLAT="${SCRATCH_DIR}/gfx900-flat"

SKIP_VERIFY=0

log() { printf '[install] %s\n' "$*"; }
die() { printf '[install] ERROR: %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Usage: sudo ./install.sh [--skip-verify] [--help]

Installs the pinned ROCm 7.2.4 + gfx900 override stack that makes ROCm work
on Renoir APUs (gfx90c). Verified on Ubuntu 24.04 only.

Options:
  --skip-verify   Do not run tests/run-tests.sh at the end.
  --help          Show this text.

Safe to re-run: downloads with a matching hash are reused, and a finished step
is skipped only while every file it installed is still there with the same
size (lists in cache/state/). Otherwise the step runs again.
EOF
}

sha256_ok() { # file expected
  [[ -f "$1" ]] || return 1
  echo "$2  $1" | sha256sum -c - >/dev/null 2>&1
}

list_files() { # dir -> "path<TAB>size" for everything in it except directories
  find "$1" ! -type d -printf '%P\t%s\n' | LC_ALL=C sort
}

record_step() { # step dir - remember the files a finished step left in dir
  list_files "$2" > "${STATE_DIR}/$1.tmp"
  mv "${STATE_DIR}/$1.tmp" "${STATE_DIR}/$1"
}

step_intact() { # step dir - true if every recorded file is still in dir
  local record="${STATE_DIR}/$1" lost
  # An empty record comes from an older install.sh that did not list files.
  [[ -s "$record" && -d "$2" ]] || return 1
  lost="$(LC_ALL=C comm -23 "$record" <(list_files "$2") | wc -l)"
  [[ "$lost" -eq 0 ]] && return 0
  log "$1: ${lost} of $(wc -l < "$record") files in $2 are missing or changed, redoing this step"
  return 1
}

# Downloads url to dest. On failure, says which file failed and whether
# running the installer again can help, then returns 1.
download() { # name url dest [curl option ...]
  local name="$1" url="$2" dest="$3" http rc=0 advice
  shift 3
  http="$(curl -fSL "$@" -w '%{http_code}' -o "$dest" "$url")" || rc=$?
  [[ $rc -eq 0 ]] && return 0
  rm -f "$dest"
  if [[ "$http" == 408 || "$http" == 429 || "$http" == 5?? ]]; then
    advice="The server has a temporary problem (HTTP ${http}). Wait a few minutes, then re-run install.sh."
  elif [[ "$http" == 4?? ]]; then
    advice="STOP: the server refuses this pinned file (HTTP ${http}), so re-running will not help.
It may have been removed. ci/check-links.sh checks all pinned downloads."
  else
    case $rc in
      23) advice="The file could not be written. Free disk space or fix permissions on ${CACHE_DIR}, then re-run install.sh." ;;
      35|51|58|60|77) advice="STOP: no trusted HTTPS connection. Check the system clock, CA certificates and any proxy before you re-run install.sh." ;;
      *) advice="This looks like a network problem. Check the connection and any proxy, then re-run install.sh." ;;
    esac
  fi
  printf '[install] ERROR: download failed: %s (curl exit %s)\n  %s\n%s\nFiles that already finished downloading are kept and reused.\n' \
    "$name" "$rc" "$url" "$advice" >&2
  return 1
}

die_bad_download() { # what is wrong
  die "$1
Re-run install.sh once to download it again. If the same error comes back,
STOP: the file on the server is not the one this recipe was verified with."
}

check_root() {
  [[ $EUID -eq 0 ]] || die "must run as root (try: sudo ./install.sh)"
}

check_os() {
  [[ -r /etc/os-release ]] || die "cannot read /etc/os-release"
  # shellcheck disable=SC1091
  . /etc/os-release
  [[ "${ID:-}" == "ubuntu" && "${VERSION_ID:-}" == "24.04" ]] \
    || die "this recipe is verified on Ubuntu 24.04 only (found: ${PRETTY_NAME:-unknown})"
}

check_devices() {
  if [[ ! -c /dev/kfd ]]; then
    die "/dev/kfd not found - the GPU compute device is not exposed to this environment.
Bare metal: make sure the amdgpu kernel driver is loaded.
LXC: bind-mount /dev/kfd and /dev/dri from the host and allow cgroup device
majors 226 (dri) and 236 (kfd), restart the container, then re-run."
  fi
  [[ -d /dev/dri ]] || die "/dev/dri not found - expose it the same way as /dev/kfd (see above)"
}

warn_disk_space() {
  local avail_kb
  avail_kb="$(df --output=avail -k /opt 2>/dev/null | tail -1 | tr -d ' ')" || return 0
  if [[ "$avail_kb" =~ ^[0-9]+$ ]] && (( avail_kb < 15728640 )); then
    log "warning: less than 15 GB free on /opt - the install may run out of space"
  fi
}

install_system_deps() {
  log "installing system packages: curl ca-certificates libdrm2 libdrm-amdgpu1 g++"
  export DEBIAN_FRONTEND=noninteractive
  # One retry: mirror nodes occasionally serve a Packages index whose pool
  # files are not synced yet, which fails the install with 404s.
  local attempt
  for attempt in 1 2; do
    if apt-get update \
        && apt-get install -y --no-install-recommends \
             curl ca-certificates libdrm2 libdrm-amdgpu1 g++; then
      return 0
    fi
    log "apt attempt ${attempt} failed"
    sleep 10
  done
  die "could not install system packages after 2 attempts"
}

fetch_packages_index() {
  local url="${ROCM_APT_BASE}/dists/${ROCM_DIST}/main/binary-amd64/Packages.gz"
  # Always refresh the index: it is small, and stale filename/hash data must
  # not survive a repo-side rebuild of the same version.
  download "ROCm ${ROCM_VERSION} Packages index" "$url" "${CACHE_DIR}/Packages.gz" -s || return 1
  gunzip -c "${CACHE_DIR}/Packages.gz" > "$PACKAGES_TXT"
}

pkg_field() { # name version field -> value from the Packages index
  awk -v RS= -v want_pkg="$1" -v want_ver="$2" -v field="$3" '
    {
      pkg = ""; ver = ""; val = ""
      n = split($0, lines, "\n")
      for (i = 1; i <= n; i++) {
        if (lines[i] ~ /^Package: /) pkg = substr(lines[i], 10)
        else if (lines[i] ~ /^Version: /) ver = substr(lines[i], 10)
        else if (index(lines[i], field ": ") == 1) val = substr(lines[i], length(field) + 3)
      }
      if (pkg == want_pkg && ver == want_ver) { print val; exit }
    }' "$PACKAGES_TXT"
}

deb_dest() { # name version -> path of the cached .deb
  local filename
  filename="$(pkg_field "$1" "$2" Filename)"
  [[ -n "$filename" ]] || die "package $1 $2 not found in the ROCm ${ROCM_VERSION} Packages index"
  echo "${DEB_CACHE}/$(basename "$filename")"
}

download_debs() {
  local spec name ver filename sha url dest
  for spec in "${DEB_SPECS[@]}"; do
    name="${spec%%=*}"
    ver="${spec#*=}"
    filename="$(pkg_field "$name" "$ver" Filename)"
    sha="$(pkg_field "$name" "$ver" SHA256)"
    [[ -n "$filename" && -n "$sha" ]] \
      || die "package $name $ver not found in the ROCm ${ROCM_VERSION} Packages index"
    dest="${DEB_CACHE}/$(basename "$filename")"
    if sha256_ok "$dest" "$sha"; then
      log "cached, hash OK: $name"
      continue
    fi
    url="${ROCM_APT_BASE}/${filename}"
    log "downloading $name $ver"
    download "$name $ver" "$url" "${dest}.part" || exit 1
    mv "${dest}.part" "$dest"
    sha256_ok "$dest" "$sha" || die_bad_download "SHA-256 mismatch for $name (expected $sha)"
  done
}

rocm_root_in() { # scratch-root -> extracted ROCm root inside it
  if [[ -d "$1/opt/rocm-${ROCM_VERSION}" ]]; then
    echo "$1/opt/rocm-${ROCM_VERSION}"
  elif [[ -d "$1/opt/rocm" ]]; then
    echo "$1/opt/rocm"
  else
    return 1
  fi
}

extract_hipblaslt_libs() {
  # The full hipblaslt package does not belong in this recipe. Only its two
  # runtime libraries are taken; the rest of the package is discarded.
  local spec dest scratch root libdir f found=0
  spec="hipblaslt=1.2.2.70204-93~24.04"
  dest="$(deb_dest "${spec%%=*}" "${spec#*=}")"
  scratch="${SCRATCH_DIR}/hipblaslt"
  rm -rf "$scratch"
  mkdir -p "$scratch"
  dpkg -x "$dest" "$scratch"
  root="$(rocm_root_in "$scratch")" || die "unexpected layout inside the hipblaslt package"
  libdir="${root}/lib"
  [[ -d "$libdir" ]] || die "no lib directory inside the hipblaslt package"
  mkdir -p "${ROCM_PREFIX}/lib"
  for f in "${libdir}"/libhipblaslt.so* "${libdir}"/librocroller.so*; do
    [[ -e "$f" || -L "$f" ]] || continue
    cp -a "$f" "${ROCM_PREFIX}/lib/"
    found=1
  done
  [[ $found -eq 1 ]] || die "libhipblaslt/librocroller not found inside the hipblaslt package"
}

extract_debs() {
  if step_intact debs-extracted "$ROCM_PREFIX"; then
    log "debs already extracted, skipping"
    return
  fi
  log "extracting debs into ${ROCM_PREFIX} (dpkg -x, no apt install)"
  rm -rf "${SCRATCH_DIR}/root"
  mkdir -p "${SCRATCH_DIR}/root" "$ROCM_PREFIX"
  local spec name ver root
  for spec in "${DEB_SPECS[@]}"; do
    name="${spec%%=*}"
    ver="${spec#*=}"
    [[ "$name" == "hipblaslt" ]] && continue
    dpkg -x "$(deb_dest "$name" "$ver")" "${SCRATCH_DIR}/root"
  done
  root="$(rocm_root_in "${SCRATCH_DIR}/root")" \
    || die "unexpected layout inside the ROCm packages (no opt/rocm-${ROCM_VERSION})"
  cp -a "${root}/." "${ROCM_PREFIX}/"
  extract_hipblaslt_libs
  record_step debs-extracted "$ROCM_PREFIX"
}

fetch_gfx900_tensile() {
  if step_intact gfx900-extracted "$GFX900_FLAT"; then
    log "gfx900 Tensile files already extracted, skipping"
    return
  fi
  local tarball="${CACHE_DIR}/${THEROCK_TARBALL_NAME}"
  if sha256_ok "$tarball" "$THEROCK_SHA256"; then
    log "cached, hash OK: TheRock nightly tarball"
  else
    # No resume on purpose: the S3 endpoint answers the range request after
    # a redirect without honoring it, so a resumed download appends the whole
    # file to the partial one. Always fetch a clean copy instead.
    log "downloading TheRock nightly tarball (about 3.3 GB, gfx900 build)"
    rm -f "${tarball}.part"
    download "TheRock nightly tarball" "$THEROCK_URL" "${tarball}.part" --retry 3 || exit 1
    [[ "$(stat -c%s "${tarball}.part")" == "$THEROCK_SIZE" ]] \
      || die_bad_download "TheRock tarball size mismatch (expected ${THEROCK_SIZE} bytes)"
    mv "${tarball}.part" "$tarball"
    sha256_ok "$tarball" "$THEROCK_SHA256" \
      || die_bad_download "SHA-256 mismatch for the TheRock tarball (expected ${THEROCK_SHA256})"
  fi

  log "locating the gfx900 Tensile directory inside the tarball"
  local list="${SCRATCH_DIR}/tarball-list.txt"
  mkdir -p "$SCRATCH_DIR"
  tar -tzf "$tarball" > "$list"
  local gfxdir
  gfxdir="$(awk -v pat="lib/rocblas/library/gfx900" '
    index($0, pat) { i = index($0, pat); print substr($0, 1, i + length(pat) - 1); exit }
  ' "$list")"
  [[ -n "$gfxdir" ]] || die "lib/rocblas/library/gfx900 not found in the tarball"

  local members="${SCRATCH_DIR}/gfx900-members.txt"
  local extract_root="${SCRATCH_DIR}/tarball"
  # Files only, no directory entries: a directory entry in a tar -T list
  # makes GNU tar extract it recursively and then report every file in it
  # as "Not found in archive" (exit 2) even though the files were written.
  awk -v p="${gfxdir}/" 'index($0, p) == 1 && $0 !~ /\/$/' "$list" > "$members"
  rm -rf "$extract_root"
  mkdir -p "$extract_root"
  tar -xzf "$tarball" -C "$extract_root" -T "$members"

  local src
  src="$(find "$extract_root" -type d -name gfx900 -path '*rocblas/library*' | head -1)"
  [[ -n "$src" ]] || die "extracted gfx900 directory not found"
  rm -rf "$GFX900_FLAT"
  mkdir -p "$GFX900_FLAT"
  find "$src" -type f -exec cp -t "$GFX900_FLAT" {} +
  local count
  count="$(find "$GFX900_FLAT" -maxdepth 1 -type f | wc -l)"
  [[ "$count" -eq $GFX900_TENSILE_COUNT ]] \
    || die "gfx900 Tensile file count is $count, expected $GFX900_TENSILE_COUNT"
  [[ -f "${GFX900_FLAT}/TensileLibrary_lazy_gfx900.dat" ]] \
    || die "TensileLibrary_lazy_gfx900.dat missing from the nightly build"
  [[ -f "${GFX900_FLAT}/Kernels.so-000-gfx900.hsaco" ]] \
    || die "Kernels.so-000-gfx900.hsaco missing from the nightly build"
  record_step gfx900-extracted "$GFX900_FLAT"
  log "gfx900 Tensile files ready: $count files"
}

build_tensile_merged() {
  local prefix_lib="${ROCM_PREFIX}/lib/rocblas/library"
  [[ -d "$prefix_lib" ]] || die "rocBLAS library directory missing: $prefix_lib"
  if step_intact tensile-merged "$TENSILE_MERGED"; then
    log "merged Tensile library already built, skipping"
    return
  fi
  log "building merged Tensile library at ${TENSILE_MERGED}"
  # Start empty: leftovers from an earlier run would break the file count.
  rm -rf "$TENSILE_MERGED"
  mkdir -p "$TENSILE_MERGED"
  # Flat layout on purpose: ROCBLAS_TENSILE_LIBPATH points at one directory,
  # so the per-arch subdirectories of the stock install are flattened and the
  # gfx900 files are overlaid on top.
  find "$prefix_lib" -type f -exec cp -t "$TENSILE_MERGED" {} +
  find "$GFX900_FLAT" -type f -exec cp -t "$TENSILE_MERGED" {} +
  local count
  count="$(find "$TENSILE_MERGED" -maxdepth 1 -type f | wc -l)"
  [[ "$count" -eq $MERGED_TENSILE_COUNT ]] \
    || die "merged Tensile file count is $count, expected $MERGED_TENSILE_COUNT (prefix $PREFIX_TENSILE_COUNT + gfx900 $GFX900_TENSILE_COUNT)"
  [[ -f "${TENSILE_MERGED}/TensileLibrary_lazy_gfx900.dat" ]] \
    || die "merged library is missing TensileLibrary_lazy_gfx900.dat"
  [[ -f "${TENSILE_MERGED}/Kernels.so-000-gfx900.hsaco" ]] \
    || die "merged library is missing Kernels.so-000-gfx900.hsaco"
  record_step tensile-merged "$TENSILE_MERGED"
}

write_profile() {
  log "writing ${PROFILE_FILE}"
  cat > "$PROFILE_FILE" <<'EOF'
# ROCm on Renoir (gfx90c): report the iGPU as gfx900 and use the merged
# Tensile library that contains the gfx900 kernels. Installed by install.sh
# from the rocm-renoir repo. Remove this file to disable the override.
export ROCM_PATH=/opt/rocm-7.2.4
export HIP_PATH=/opt/rocm-7.2.4
export HSA_OVERRIDE_GFX_VERSION=9.0.0
export ROCBLAS_TENSILE_LIBPATH=/opt/rocm-gfx900/tensile-merged
export LD_LIBRARY_PATH=/opt/rocm-7.2.4/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
export PATH=/opt/rocm-7.2.4/bin:$PATH
EOF
}

main() {
  while (( $# > 0 )); do
    case "$1" in
      --help|-h) usage; exit 0 ;;
      --skip-verify) SKIP_VERIFY=1 ;;
      *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
  done

  check_root
  check_os
  check_devices
  warn_disk_space

  mkdir -p "$DEB_CACHE" "$STATE_DIR" "$SCRATCH_DIR"

  # Two installers sharing one cache corrupt each other's downloads.
  exec 9>"${CACHE_DIR}/.install.lock"
  flock -n 9 || die "another install.sh is already running (lock: ${CACHE_DIR}/.install.lock)"

  install_system_deps
  fetch_packages_index
  download_debs
  extract_debs
  fetch_gfx900_tensile
  build_tensile_merged
  write_profile

  echo
  log "install complete"
  log "environment for new shells: ${PROFILE_FILE}"
  log "for the current shell run: source ${PROFILE_FILE}"
  if [[ $SKIP_VERIFY -eq 1 ]]; then
    log "RESULT: installed (verification skipped via --skip-verify)"
    log "run ${SCRIPT_DIR}/tests/run-tests.sh to verify"
    return
  fi
  echo
  log "running verification tests"
  if bash "${SCRIPT_DIR}/tests/run-tests.sh"; then
    echo
    log "RESULT: PASS - ROCm is working on this Renoir APU"
  else
    echo
    log "RESULT: FAIL - verification tests failed, see output above"
    exit 1
  fi
}

# Sourcing the file only defines the pins and functions (ci/check-links.sh).
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
