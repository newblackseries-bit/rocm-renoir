#!/usr/bin/env bash
# Tests the pass/fail logic of tests/ without a GPU: the error comparison in
# maxerr.h with a host compiler, then run-tests.sh against stand-ins for
# rocminfo and hipcc that produce chosen results.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ -e /etc/profile.d/rocm-gfx900.sh ]]; then
  echo "the real ROCm stack is installed here and would replace the stand-ins; run this elsewhere" >&2
  exit 2
fi
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
failures=0

cat > "${WORK}/maxerr_test.cpp" <<'EOF'
#include "maxerr.h"
#include <cstdio>

static int failures = 0;
static void check(const char* name, bool ok) {
    printf("%s: maxerr.h %s\n", ok ? "PASS" : "FAIL", name);
    if (!ok) failures++;
}

int main() {
    MaxErr same; same.add(1.5, 1.5); same.add(-2, -2);
    check("accepts equal values", same.exact());
    MaxErr off; off.add(1.005, 1.0); off.add(1, 1);
    check("rejects an error of 0.005", !off.exact());
    MaxErr tiny; tiny.add(1.0 + 1e-7, 1.0);
    check("rejects an error of 1e-7", !tiny.exact());
    MaxErr nan; nan.add(NAN, 1); nan.add(1, 1); nan.add(5, 1);
    check("keeps NaN after later values", std::isnan(nan.value) && !nan.exact());
    MaxErr inf; inf.add(INFINITY, 1);
    check("rejects infinity", !inf.exact());
    return failures != 0;
}
EOF
"${CXX:-g++}" -std=c++17 -Wall -Wextra -Werror -I"${REPO_DIR}/tests" \
  -o "${WORK}/maxerr_test" "${WORK}/maxerr_test.cpp"
"${WORK}/maxerr_test" || failures=$((failures + 1))

mkdir -p "${WORK}/rocm/bin"
cat > "${WORK}/rocm/bin/rocminfo" <<'EOF'
#!/usr/bin/env bash
echo "  Name: amdgcn-amd-amdhsa--${FAKE_AGENT}"
EOF
# Writes a "binary" to the -o path that prints the chosen line and exits with
# the chosen status.
cat > "${WORK}/rocm/bin/hipcc" <<'EOF'
#!/usr/bin/env bash
while [[ "$1" != "-o" ]]; do shift; done
case "$2" in
  */vecadd) line="$FAKE_VECADD" rc="$FAKE_VECADD_RC" ;;
  *) line="$FAKE_SGEMM" rc="$FAKE_SGEMM_RC" ;;
esac
printf '#!/usr/bin/env bash\necho "%s"\nexit %s\n' "$line" "$rc" > "$2"
chmod +x "$2"
EOF
chmod +x "${WORK}/rocm/bin/"*

expect() { # wanted-exit name [VAR=value ...]
  local want="$1" name="$2" got=0
  shift 2
  env ROCM_PATH="${WORK}/rocm" FAKE_AGENT="gfx900:xnack+" \
    FAKE_VECADD="maxerr=0 PASS" FAKE_VECADD_RC=0 \
    FAKE_SGEMM="sgemm maxerr=0 PASS" FAKE_SGEMM_RC=0 "$@" \
    "${REPO_DIR}/tests/run-tests.sh" > "${WORK}/out.txt" 2>&1 || got=$?
  if [[ $got -eq $want ]]; then
    echo "PASS: run-tests.sh $name"
  else
    echo "FAIL: run-tests.sh $name (exit $got, expected $want)"
    sed 's/^/    /' "${WORK}/out.txt"
    failures=$((failures + 1))
  fi
}

expect 0 "accepts exact results"
expect 1 "rejects vecadd maxerr=0.005" FAKE_VECADD="maxerr=0.005 PASS"
expect 1 "rejects sgemm maxerr=0.005" FAKE_SGEMM="sgemm maxerr=0.005 PASS"
expect 1 "rejects sgemm maxerr=nan" FAKE_SGEMM="sgemm maxerr=nan FAIL"
expect 1 "rejects a vecadd that prints 0 but exits nonzero" FAKE_VECADD_RC=5
expect 1 "rejects an sgemm that prints 0 but exits nonzero" FAKE_SGEMM_RC=6
expect 1 "rejects the wrong agent" FAKE_AGENT="gfx90c:xnack-"

if [[ $failures -ne 0 ]]; then
  echo "test suite logic: FAILED"
  exit 1
fi
echo "test suite logic: OK"
