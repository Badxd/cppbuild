#!/usr/bin/env bash
# Import externally produced results so BUILD_REPORT.md can show them. Validates the format first and refuses
# anything that is not a results file, so a typo cannot create evidence.
#   tests/tools/import_evidence.sh ci <latest.tsv> [<github-run-url>]     (from the CI "test-results" artifact)
#   tests/tools/import_evidence.sh heroku <heroku-live-*.tsv>             (from tests/live/heroku_live_check.sh)
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
archive="${here}/results-archive"
kind="${1:-}"; file="${2:-}"; url="${3:-}"
[[ -f "${file}" ]] || { echo "usage: $0 ci <latest.tsv> [run-url] | heroku <live.tsv>" >&2; exit 2; }
case "${kind}" in
    ci)
        awk -F'\t' 'NF >= 5 && ($3 == "PASS" || $3 == "FAIL" || $3 == "SKIP") { ok++ } END { exit !(ok > 0 && ok == NR) }' "${file}" \
            || { echo "not a CI results file (expected tab-separated: case, test, PASS|FAIL|SKIP, kind, seconds, note)" >&2; exit 1; }
        cp "${file}" "${archive}/ci-latest.tsv"
        printf '%s\n' "${url}" >"${archive}/ci-latest.url"
        echo "imported CI results: $(awk -F'\t' '$3=="PASS"' "${file}" | wc -l) passed, $(awk -F'\t' '$3=="FAIL"' "${file}" | wc -l) failed, $(awk -F'\t' '$3=="SKIP"' "${file}" | wc -l) skipped" ;;
    heroku)
        awk -F'\t' 'NF >= 4 && ($3 == "PASS" || $3 == "FAIL" || $3 == "SKIPPED" || $3 == "MANUAL-PENDING") { ok++ } END { exit !(ok > 0 && ok == NR) }' "${file}" \
            || { echo "not a live-check results file (expected: id, name, PASS|FAIL|SKIPPED|MANUAL-PENDING, detail)" >&2; exit 1; }
        cp "${file}" "${archive}/heroku-live-latest.tsv"
        echo "imported live Heroku results: $(awk -F'\t' '$3=="PASS"' "${file}" | wc -l) pass, $(awk -F'\t' '$3=="FAIL"' "${file}" | wc -l) fail, $(awk -F'\t' '$3!="PASS" && $3!="FAIL"' "${file}" | wc -l) not executed" ;;
    *) echo "first argument must be 'ci' or 'heroku'" >&2; exit 2 ;;
esac
echo "Now run: make evidence   (regenerates BUILD_REPORT.md without re-running the tests)"
