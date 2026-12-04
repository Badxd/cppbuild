#!/usr/bin/env bash
# Gate for tests/results/latest.tsv: fails on any FAIL and on any SKIP that is not an expected "live Heroku" marker.
# Usage: tests/tools/check_results.sh [results.tsv]      ALLOWED_SKIPS=<regex of test names allowed to skip>
set -uo pipefail
f="${1:-$(dirname "${BASH_SOURCE[0]}")/../results/latest.tsv}"
allowed="${ALLOWED_SKIPS:-^(real_libntgcalls_binary_is_not_available_offline|real_heroku_dyno_is_not_available)$}"
[[ -s "${f}" ]] || { echo "no results file: ${f}"; exit 2; }
pass=$(awk -F'\t' '$3=="PASS"' "${f}" | wc -l); fail=$(awk -F'\t' '$3=="FAIL"' "${f}" | wc -l)
skip=$(awk -F'\t' '$3=="SKIP"' "${f}" | wc -l)
echo "passed=${pass} failed=${fail} skipped=${skip}"
rc=0
if [[ "${fail}" -gt 0 ]]; then echo "FAILED tests:"; awk -F'\t' '$3=="FAIL"{print "  " $1 "/" $2}' "${f}"; rc=1; fi
unexpected="$(awk -F'\t' -v re="${allowed}" '$3=="SKIP" && $2 !~ re {print "  " $1 "/" $2 "  " $6}' "${f}")"
if [[ -n "${unexpected}" ]]; then echo "UNEXPECTED skips (the environment should provide these tools):"; echo "${unexpected}"; rc=1; fi
[[ "${rc}" == "0" ]] && echo "OK: no failures and only the expected live-Heroku skips"
exit "${rc}"
