#!/usr/bin/env bash
# Static checks. Usage: tests/lint.sh        (set STRICT_SHELLCHECK=1 to make ShellCheck findings fatal)
#   1. bash -n on every shell script            (always)
#   2. tests/tools/lint_scan.py                  (always; a small ShellCheck-style scan, NOT a replacement for it)
#   3. ShellCheck                                (only if installed; advisory unless STRICT_SHELLCHECK=1)
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
rc=0
files=(bin/* lib/*.sh vendor/* tests/*.sh tests/lib/*.sh tests/cases/*.sh tests/optional/*.sh tests/mocks/bin/*)

echo "== bash -n"
for f in "${files[@]}"; do
    [[ -f "${f}" ]] || continue
    bash -n "${f}" || { echo "SYNTAX ERROR: ${f}"; rc=1; }
done
echo "ok"

echo "== tests/tools/lint_scan.py"
python3 tests/tools/lint_scan.py || rc=1

echo "== ShellCheck"
if command -v shellcheck >/dev/null 2>&1; then
    shellcheck --version | sed -n 2p
    if shellcheck -x -s bash --severity=warning -e SC1090,SC1091 bin/* lib/*.sh vendor/*; then
        echo "ShellCheck: no findings at severity warning"
    else
        echo "ShellCheck reported findings (see above)."
        [[ "${STRICT_SHELLCHECK:-0}" == "1" ]] && rc=1
    fi
else
    echo "ShellCheck is not installed here: NOT RUN"
fi
exit "${rc}"
