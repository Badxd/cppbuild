#!/usr/bin/env bash
# Markdown summary of a results file (for the GitHub job summary, an issue, or a message).
# Usage: tests/tools/summarize_results.sh [results.tsv]
set -uo pipefail
f="${1:-$(dirname "${BASH_SOURCE[0]}")/../results/latest.tsv}"
[[ -s "${f}" ]] || { echo "no results file: ${f}"; exit 2; }
pass=$(awk -F'\t' '$3=="PASS"' "${f}" | wc -l); fail=$(awk -F'\t' '$3=="FAIL"' "${f}" | wc -l); skip=$(awk -F'\t' '$3=="SKIP"' "${f}" | wc -l)
echo "### Test results: ${pass} passed, ${fail} failed, ${skip} skipped (of $((pass + fail + skip)))"
echo
echo "| Kind | Executed (pass+fail) |"; echo "|---|---|"
awk -F'\t' '$3!="SKIP"{k[$4]++} END{for(x in k) printf "| %s | %d |\n", x, k[x]}' "${f}" | sort
if [[ "${fail}" -gt 0 ]]; then echo; echo "**Failed:**"; awk -F'\t' '$3=="FAIL"{print "- `" $1 "/" $2 "`"}' "${f}"; fi
if [[ "${skip}" -gt 0 ]]; then echo; echo "**Skipped (NOT executed, never counted as passed):**"; awk -F'\t' '$3=="SKIP"{print "- `" $1 "/" $2 "`: " $6}' "${f}"; fi
