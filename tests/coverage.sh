#!/usr/bin/env bash
# Approximate code coverage of bin/, lib/ and vendor/ using Bash's own xtrace (no kcov required).
#   tests/coverage.sh [case-name-filter]       -> tests/results/coverage/{summary.txt,uncovered-functions.txt}
#
# How it works: BASH_ENV points at a tiny script that every bash started by the test suite sources. It opens a
# per-process trace file (BASH_XTRACEFD) and enables xtrace with a PS4 that records "<file>:<line>:<function>".
# tests/tools/coverage_report.py then maps the sandbox copies of the scripts back to the repository files.
#
# Honest limits: FUNCTION coverage is exact. LINE coverage is APPROXIMATE (the executable-line count is estimated
# from the source text, multi-line constructs are under-counted) and is a lower bound. The suite is run slower and
# with xtrace on, so its pass/fail result here is not the official result; use tests/run_tests.sh for that.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${HERE}/.." && pwd)"
OUT="${HERE}/results/coverage"
rm -rf "${OUT}"
mkdir -p "${OUT}/raw"

cat >"${OUT}/trace-env.sh" <<'EOF'
if [[ -n "${COV_DIR:-}" ]]; then
    # NOTE: a redirection on `exec` applies to the shell itself and permanently, so the 2>/dev/null must be on a
    # group around it, otherwise the traced shell would lose its own stderr.
    if { exec {COV_FD}>>"${COV_DIR}/$$.log"; } 2>/dev/null; then
        BASH_XTRACEFD="${COV_FD}"
        PS4='@@${BASH_SOURCE[0]:-?}:${LINENO}:${FUNCNAME[0]:-main}@@ '
        set -x
    fi
fi
EOF

export COV_DIR="${OUT}/raw"
export BASH_ENV="${OUT}/trace-env.sh"
export TEST_TIMEOUT="${TEST_TIMEOUT:-600}"
bash "${HERE}/run_tests.sh" ${1:+"$1"} >"${OUT}/suite-under-trace.log" 2>&1
suite_rc=$?
unset BASH_ENV COV_DIR
tail -n 2 "${OUT}/suite-under-trace.log"
echo "suite exit status under tracing: ${suite_rc}"
python3 "${HERE}/tools/coverage_report.py" "${ROOT}" "${OUT}"
