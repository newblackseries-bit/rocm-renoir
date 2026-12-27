#!/usr/bin/env bash
# Verification for the rocm-renoir recipe. Three levels, each must pass:
#   1. rocminfo reports the GPU agent as gfx900:xnack+
#   2. a HIP vector-add kernel built for gfx900 runs with maxerr=0
#   3. a rocBLAS sgemm built for gfx900 runs with maxerr=0
set -uo pipefail

PROFILE_FILE="/etc/profile.d/rocm-gfx900.sh"
if [[ -f "$PROFILE_FILE" ]]; then
  # shellcheck disable=SC1090,SC1091
  . "$PROFILE_FILE"
fi
# Fallbacks so the tests also run in a shell where install.sh was unpacked
# manually and the profile file does not exist yet.
export ROCM_PATH="${ROCM_PATH:-/opt/rocm-7.2.4}"
export HIP_PATH="${HIP_PATH:-$ROCM_PATH}"
export HSA_OVERRIDE_GFX_VERSION="${HSA_OVERRIDE_GFX_VERSION:-9.0.0}"
export ROCBLAS_TENSILE_LIBPATH="${ROCBLAS_TENSILE_LIBPATH:-/opt/rocm-gfx900/tensile-merged}"
export LD_LIBRARY_PATH="${ROCM_PATH}/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
case ":$PATH:" in
  *":${ROCM_PATH}/bin:"*) ;;
  *) PATH="${ROCM_PATH}/bin:$PATH" ;;
esac
export PATH

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

failures=0
report() { # name rc
  if [[ "$2" -eq 0 ]]; then
    echo "PASS: $1"
  else
    echo "FAIL: $1"
    failures=$((failures + 1))
  fi
}
show_log() { sed 's/^/    /' "$1"; }

for tool in rocminfo hipcc; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "FAIL: $tool not found under ${ROCM_PATH}/bin - run install.sh first"
    exit 1
  fi
done

echo "== 1/3 rocminfo agent identity =="
rocminfo >"${WORK}/rocminfo.txt" 2>&1
rc=0
grep -qF 'gfx900:xnack+' "${WORK}/rocminfo.txt" || rc=1
report "rocminfo reports agent gfx900:xnack+" "$rc"
if [[ $rc -ne 0 ]]; then
  echo "  rocminfo output (first 25 lines):"
  head -25 "${WORK}/rocminfo.txt" | sed 's/^/    /'
fi

echo "== 2/3 HIP vecadd 1M floats (gfx900) =="
rc=1
if hipcc --offload-arch=gfx900 -o "${WORK}/vecadd" "${TESTS_DIR}/vecadd.hip.cpp" \
      >"${WORK}/vecadd-build.log" 2>&1; then
  if "${WORK}/vecadd" >"${WORK}/vecadd-run.log" 2>&1 \
      && grep -qxF 'maxerr=0 PASS' "${WORK}/vecadd-run.log"; then
    rc=0
  fi
fi
report "vecadd maxerr=0" "$rc"
grep -E 'device0|maxerr' "${WORK}/vecadd-run.log" 2>/dev/null | sed 's/^/    /' || true
if [[ $rc -ne 0 ]]; then
  echo "  build log:"; show_log "${WORK}/vecadd-build.log"
  echo "  run log:"; show_log "${WORK}/vecadd-run.log"
fi

echo "== 3/3 rocBLAS sgemm 256x256x256 (gfx900) =="
rc=1
if hipcc --offload-arch=gfx900 -I"${ROCM_PATH}/include" \
      -o "${WORK}/gemm_test" "${TESTS_DIR}/gemm_test.cpp" \
      -L"${ROCM_PATH}/lib" -lrocblas -Wl,-rpath,"${ROCM_PATH}/lib" \
      >"${WORK}/gemm-build.log" 2>&1; then
  if "${WORK}/gemm_test" >"${WORK}/gemm-run.log" 2>&1 \
      && grep -qxF 'sgemm maxerr=0 PASS' "${WORK}/gemm-run.log"; then
    rc=0
  fi
fi
report "sgemm maxerr=0" "$rc"
grep -E 'device0|maxerr' "${WORK}/gemm-run.log" 2>/dev/null | sed 's/^/    /' || true
if [[ $rc -ne 0 ]]; then
  echo "  build log:"; show_log "${WORK}/gemm-build.log"
  echo "  run log:"; show_log "${WORK}/gemm-run.log"
fi

echo
if [[ $failures -eq 0 ]]; then
  echo "ALL TESTS PASSED"
  exit 0
fi
echo "${failures} of 3 tests FAILED"
exit 1
