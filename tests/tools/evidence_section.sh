#!/usr/bin/env bash
# Prints the "external evidence" section of BUILD_REPORT.md from tests/results-archive/{ci,heroku-live}-latest.tsv.
# When a file is absent it says NOT COLLECTED: nothing is implied.
set -uo pipefail
a="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/results-archive"
echo "| Source | Status |"; echo "|---|---|"
if [[ -s "${a}/ci-latest.tsv" ]]; then
    p=$(awk -F'\t' '$3=="PASS"' "${a}/ci-latest.tsv" | wc -l); f=$(awk -F'\t' '$3=="FAIL"' "${a}/ci-latest.tsv" | wc -l); s=$(awk -F'\t' '$3=="SKIP"' "${a}/ci-latest.tsv" | wc -l)
    u="$(cat "${a}/ci-latest.url" 2>/dev/null)"
    echo "| GitHub Actions (imported) | ${p} passed, ${f} failed, ${s} skipped ${u:+(run: ${u})} |"
else
    echo "| GitHub Actions | **NOT COLLECTED**: the workflow has not been run, or its results have not been imported |"
fi
if [[ -s "${a}/heroku-live-latest.tsv" ]]; then
    p=$(awk -F'\t' '$3=="PASS"' "${a}/heroku-live-latest.tsv" | wc -l); f=$(awk -F'\t' '$3=="FAIL"' "${a}/heroku-live-latest.tsv" | wc -l); n=$(awk -F'\t' '$3!="PASS" && $3!="FAIL"' "${a}/heroku-live-latest.tsv" | wc -l)
    echo "| Live Heroku checks (imported) | ${p} pass, ${f} fail, ${n} not executed (skipped or manual) |"
    echo; echo "| # | Check | Status | Detail |"; echo "|---|---|---|---|"
    awk -F'\t' '{ printf "| %s | %s | %s | %s |\n", $1, $2, $3, $4 }' "${a}/heroku-live-latest.tsv"
else
    echo "| Live Heroku checks | **NOT COLLECTED**: tests/live/heroku_live_check.sh has not been run and imported |"
fi
