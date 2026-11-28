#!/usr/bin/env bash
# Test harness: per-test sandbox, assertions, helpers. Sourced by tests/run_tests.sh.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "${REPO_ROOT}/tests/lib/fakerepo.sh"

ORIG_PATH="${PATH}"
ANSI_RE=$'\e\\[[0-9;]*m'

fail() { echo "ASSERTION FAILED: $*" >&2; exit 1; }
skip() { echo "$*"; exit 77; }
kind() { echo "$1" >"${KIND_FILE}"; echo "${2:-}" >"${KIND_FILE}.note"; }

strip_ansi() { sed -E "s/${ANSI_RE}//g"; }

assert_eq() { [[ "${1}" == "${2}" ]] || fail "${3:-values differ}: expected '${2}', got '${1}'"; }
assert_rc() { [[ "${RC}" == "${1}" ]] || { show_log; fail "expected exit status ${1}, got ${RC}"; }; }
assert_contains() { grep -qF -- "${2}" <<<"${1}" || fail "${3:-text}: expected to contain '${2}'"; }
assert_not_contains() { ! grep -qF -- "${2}" <<<"${1}" || fail "${3:-text}: must not contain '${2}'"; }
assert_log_has() { grep -qF -- "${1}" "${LOG}" || { show_log; fail "log should contain: ${1}"; }; }
assert_log_lacks() { ! grep -qF -- "${1}" "${LOG}" || { show_log; fail "log must not contain: ${1}"; }; }
assert_log_matches() { grep -qE -- "${1}" "${LOG}" || { show_log; fail "log should match: ${1}"; }; }
assert_file() { [[ -f "${1}" ]] || fail "missing file: ${1}"; }
assert_no_file() { [[ ! -e "${1}" ]] || fail "unexpected path: ${1}"; }
assert_exec() { [[ -x "${1}" ]] || fail "not executable: ${1}"; }
assert_file_has() { grep -qF -- "${2}" "${1}" || fail "${1} should contain: ${2}"; }

show_log() { echo "----- compile output (rc=${RC:-?}) -----" >&2; cat "${LOG}" >&2 2>/dev/null || true; echo "-----------------------------------" >&2; }

# ---- sandbox ---------------------------------------------------------------------------------
setup_test() {
    T="$(mktemp -d /tmp/cpptest.XXXXXX)"
    APP="${T}/app"; CACHE="${T}/cache"; ENVD="${T}/env"; APPROOT="${T}/approot"; BP="${T}/bp"
    export TMPDIR="${T}/tmp"
    mkdir -p "${APP}" "${CACHE}" "${ENVD}" "${APPROOT}" "${BP}" "${TMPDIR}" "${T}/mockbin"
    cp -a "${REPO_ROOT}/bin" "${REPO_ROOT}/lib" "${REPO_ROOT}/vendor" "${BP}/"
    local v
    for v in $(compgen -v | grep -E '^(CPP_|NTGCALLS_|MOCK_)' || true); do unset "${v}"; done
    unset SOURCE_DATE_EPOCH CPP_BUILDPACK_HOME BUILDPACK_XTRACE
    export STACK="heroku-24" CPP_APP_ROOT="${APPROOT}"
    export PATH="${T}/mockbin:${ORIG_PATH}"
    LOG="${T}/compile.log"
    RC=0
}
teardown_test() { [[ -n "${T:-}" && "${T}" == /tmp/cpptest.* ]] && rm -rf "${T}"; }

# use_mock <name>...  : put offline mock tools on PATH for this test
use_mock() {
    local m
    for m in "$@"; do
        cp "${REPO_ROOT}/tests/mocks/bin/${m}" "${T}/mockbin/${m}"
        case "${m}" in
            cmake | clang | clang++) [[ -s "${KIND_FILE}" ]] || kind stub "${m} is a stand-in tool" ;;
            *) [[ -s "${KIND_FILE}" ]] || kind mock "${m} is a mock tool" ;;
        esac
    done
}

# hide_tools <glob>... : make host tools invisible to PATH lookups for this test (deterministic regardless of
# what is installed on the machine running the suite). Builds a PATH directory of symlinks to every
# executable found on the original PATH except the hidden names. Mock tools (use_mock) still take precedence.
hide_tools() {
    mkdir -p "${T}/hidebin"
    local -a dirs=()
    IFS=: read -r -a dirs <<<"${ORIG_PATH}"
    local d f n p skip
    for d in "${dirs[@]}"; do
        [[ -d "${d}" ]] || continue
        for f in "${d}"/*; do
            [[ -f "${f}" && -x "${f}" ]] || continue
            n="${f##*/}"
            skip=0
            for p in "$@"; do
                # shellcheck disable=SC2053
                [[ "${n}" == ${p} ]] && skip=1
            done
            [[ "${skip}" == "1" || -e "${T}/hidebin/${n}" ]] && continue
            ln -s "${f}" "${T}/hidebin/${n}"
        done
    done
    export PATH="${T}/mockbin:${T}/hidebin"
}

# Offline fake apt archive + isolation from the build machine's real dev packages.
use_fake_archive() {
    use_mock apt-get
    # The fake archive is built once per suite run (dpkg-deb + gcc, ~1s) and copied for each test.
    local cache="${FAKE_REPO_CACHE:-/tmp/cpp-fakerepo-cache-${UID}}"
    if [[ ! -f "${cache}/.complete" ]]; then
        rm -rf "${cache}.building"
        build_fake_repo "${cache}.building"
        touch "${cache}.building/.complete"
        rm -rf "${cache}"
        mv "${cache}.building" "${cache}"
    fi
    cp -a "${cache}" "${T}/repo"
    export MOCK_APT_REPO="${T}/repo" MOCK_APT_LOG="${T}/apt.log"
    : >"${MOCK_APT_LOG}"
    mkdir -p "${T}/empty-pc" "${T}/empty-inc" "${T}/empty-lib"
    export PKG_CONFIG_LIBDIR="${T}/empty-pc" CPP_SYSTEM_INCLUDE_DIRS="${T}/empty-inc" CPP_SYSTEM_LIB_DIRS="${T}/empty-lib"
}

fixture() { cp -a "${REPO_ROOT}/tests/fixtures/${1}/." "${APP}/"; }
set_cfg() { printf '%s' "${2}" >"${ENVD}/${1}"; }

# Runs bin/compile (copy of the buildpack inside the sandbox).
compile() {
    RC=0
    "${BP}/bin/compile" "${APP}" "${CACHE}" "${ENVD}" >"${T}/compile.raw" 2>&1 || RC=$?
    strip_ansi <"${T}/compile.raw" >"${LOG}"
}
compile_ok() { compile; assert_rc 0; }
compile_fails() { compile; [[ "${RC}" != "0" ]] || { show_log; fail "expected the build to fail"; }; }

detect() { RC=0; DETECT_OUT="$("${BP}/bin/detect" "${APP}" 2>"${T}/detect.err")" || RC=$?; strip_ansi <"${T}/detect.err" >"${T}/detect.err.plain"; }
release() { "${BP}/bin/release" "${APP}"; }

# Emulates how Heroku starts a process: HOME is the app root, .profile.d scripts are sourced.
dyno() {
    ( cd "${APP}" && HOME="${APP}" bash -c 'for f in .profile.d/*.sh; do source "$f"; done; exec "$@"' _ "$@" )
}

# Source the buildpack libraries for unit tests (inside the sandbox copy).
load_libs() {
    export BUILD_DIR="${APP}" CACHE_DIR="${CACHE}" ENV_DIR="${ENVD}" BUILDPACK_DIR="${BP}"
    export CPP_TMP="${T}/tmp" CPP_REAL_DIR="${APP}/.heroku/cpp" CPP_VIEW_DIR="${APPROOT}/.heroku/cpp" APP_ROOT="${APPROOT}"
    local f
    for f in output build_data utils checks config project apt deps toolchain build runtime cache hooks; do
        # shellcheck disable=SC1090
        source "${BP}/lib/${f}.sh"
    done
    build_data::setup
}

wait_for_file() {
    local file="${1}" tries="${2:-100}"
    while ((tries-- > 0)); do [[ -e "${file}" ]] && return 0; sleep 0.1; done
    return 1
}
