#!/usr/bin/env bash
# Runs exactly one test function in an isolated sandbox. Usage: run_one.sh <case-file> <test-function>
# Exit status: 0 pass, 77 skip, anything else fail.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "${HERE}/lib/harness.sh"
source "$1"
set -euo pipefail
setup_test
trap teardown_test EXIT
"$2"
