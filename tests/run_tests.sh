#!/usr/bin/env bash
# Offline test runner.  Usage: tests/run_tests.sh [--optional] [case-name-filter]
# --optional also runs tests/optional/*.sh (Clang / shellcheck tests; not part of the default suite).
#
# Every test_* function of tests/cases/*.sh runs in its own sandbox (tests/lib/run_one.sh) under a
# hard time limit (TEST_TIMEOUT seconds, default 120), so a hanging test is reported as FAIL instead of
# blocking the suite. Results go to tests/results/latest.tsv:
#   case <TAB> test <TAB> status <TAB> kind <TAB> seconds <TAB> note
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INCLUDE_OPTIONAL=0
if [[ "${1:-}" == "--optional" ]]; then INCLUDE_OPTIONAL=1; shift; fi
FILTER="${1:-}"
TEST_TIMEOUT="${TEST_TIMEOUT:-120}"
RESULTS_DIR="${HERE}/results"
mkdir -p "${RESULTS_DIR}"
RESULTS="${RESULTS_DIR}/latest.tsv"
: >"${RESULTS}"
SUITE_START=$SECONDS
# Rebuild the fake apt archive once per run so that fixture changes are always picked up.
rm -rf "/tmp/cpp-fakerepo-cache-${UID}" "/tmp/cpp-fakerepo-cache-${UID}.building"

pass=0 failed=0 skipped=0

case_files=("${HERE}"/cases/*.sh)
[[ "${INCLUDE_OPTIONAL}" == "1" ]] && case_files+=("${HERE}"/optional/*.sh)
for case_file in "${case_files[@]}"; do
    case_name="$(basename "${case_file}" .sh)"
    [[ -z "${FILTER}" || "${case_name}" == *"${FILTER}"* ]] || continue
    tests="$(grep -oE '^test_[A-Za-z0-9_]+' "${case_file}")"
    echo "== ${case_name}"
    for t in ${tests}; do
        out="$(mktemp)"
        start=$SECONDS
        KIND_FILE="${out}.kind" timeout -k 5 "${TEST_TIMEOUT}" bash "${HERE}/lib/run_one.sh" "${case_file}" "${t}" >"${out}" 2>&1
        rc=$?
        secs=$((SECONDS - start))
        kind="real"; note=""
        [[ -f "${out}.kind" ]] && kind="$(cat "${out}.kind")"
        case "${rc}" in
            0) status="PASS"; pass=$((pass + 1)) ;;
            77) status="SKIP"; skipped=$((skipped + 1)); note="$(grep -m1 . "${out}" || true)" ;;
            124 | 137) status="FAIL"; failed=$((failed + 1)); note="timed out after ${TEST_TIMEOUT}s"; echo "TIMEOUT after ${TEST_TIMEOUT}s" >>"${out}" ;;
            *) status="FAIL"; failed=$((failed + 1)) ;;
        esac
        printf '  %-4s %-62s [%s] %ss\n' "${status}" "${t#test_}" "${kind}" "${secs}"
        [[ "${status}" == "FAIL" ]] && sed 's/^/        | /' "${out}" | head -n 60
        printf '%s\t%s\t%s\t%s\t%s\t%s\n' "${case_name}" "${t#test_}" "${status}" "${kind}" "${secs}" "${note}" >>"${RESULTS}"
        rm -f "${out}" "${out}.kind" "${out}.kind.note"
    done
done

echo
echo "RESULT: ${pass} passed, ${failed} failed, ${skipped} skipped in $((SECONDS - SUITE_START))s"
[[ "${failed}" -eq 0 ]]
