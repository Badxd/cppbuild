# Heroku-24 compatibility checks and buildpack hygiene

test_stack_heroku24_is_accepted_without_warning() {
    fixture make_hello
    compile_ok
    assert_log_has "stack: heroku-24"
    assert_log_lacks "has not been verified"
}

test_stack_heroku22_and_26_are_accepted_with_untested_warning() {
    fixture make_hello
    local s
    for s in heroku-22 heroku-26; do
        rm -rf "${APP}/.heroku" "${APP}/.profile.d"
        STACK="${s}" compile_ok
        assert_log_has "The '${s}' stack has not been verified"
    done
}

test_stack_eol_stacks_are_rejected() {
    fixture make_hello
    local s
    for s in heroku-20 heroku-18 heroku-16 cedar-14; do
        STACK="${s}" compile_fails
        assert_log_has "The '${s}' stack is no longer supported"
    done
}

test_stack_unknown_is_rejected() {
    fixture make_hello
    STACK="heroku-99" compile_fails
    assert_log_has "The 'heroku-99' stack isn't recognised"
}

test_stack_missing_variable_is_reported() {
    fixture make_hello
    unset STACK
    compile_fails
    assert_log_has "The STACK environment variable is not set"
}

test_stack_os_release_mismatch_warns() {
    fixture make_hello
    printf 'NAME="Ubuntu"\nVERSION_ID="22.04"\n' >"${T}/os-release"
    export CPP_OS_RELEASE_FILE="${T}/os-release"
    compile_ok
    assert_log_has "reports Ubuntu 22.04"
}

test_heroku24_host_toolchain_supports_cpp20() {
    grep -q 'VERSION_ID="24.04"' /etc/os-release || skip "this machine is not Ubuntu 24.04 (heroku-24 base)"
    local major
    major="$(g++ -dumpversion | cut -d. -f1)"
    ((major >= 13)) || fail "heroku-24 ships GCC 13; found ${major}"
    cat >"${T}/c.cpp" <<'EOF'
#include <concepts>
#include <ranges>
#include <vector>
template <std::integral T> T f(T v) { return v; }
int main() { std::vector<int> v{1,2,3}; int s = 0; for (int x : v | std::views::filter([](int i){return i > 1;})) s += x; return f(s) == 5 ? 0 : 1; }
EOF
    g++ -std=c++20 -Wall -Werror "${T}/c.cpp" -o "${T}/c" && "${T}/c"
}

test_heroku24_multiarch_triplet_and_arch() {
    load_libs
    assert_eq "$(apt::multiarch_triplet)" "x86_64-linux-gnu"
}

test_scripts_have_executable_bit_and_portable_shebang() {
    local f
    for f in bin/detect bin/compile bin/release bin/report bin/test-compile vendor/cpp-launch; do
        [[ -x "${REPO_ROOT}/${f}" ]] || fail "${f} is not executable"
        assert_eq "$(head -n1 "${REPO_ROOT}/${f}")" "#!/usr/bin/env bash" "${f} shebang"
    done
}

test_scripts_pass_bash_syntax_check() {
    local f
    for f in "${REPO_ROOT}"/bin/* "${REPO_ROOT}"/lib/*.sh "${REPO_ROOT}"/vendor/* "${REPO_ROOT}"/tests/lib/*.sh "${REPO_ROOT}"/tests/cases/*.sh "${REPO_ROOT}"/tests/mocks/bin/*; do
        bash -n "${f}" || fail "syntax error in ${f}"
    done
}

test_scripts_use_strict_mode() {
    local f
    cd "${REPO_ROOT}"
    for f in bin/detect bin/compile bin/release bin/report lib/*.sh; do
        grep -qE '^set -[a-z]*e[a-z]*u|^set -eu|^set -euo' "${f}" || fail "${f} lacks 'set -eu'"
    done
}

test_no_extra_runtime_dependency_in_buildpack_code() {
    local hits
    hits="$(cd "${REPO_ROOT}" && grep -nE -i 'jq[[:space:]]|ruby[[:space:]]|node[[:space:]]' bin/* lib/*.sh vendor/* \
        | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' || true)"
    [[ -z "${hits}" ]] || fail "extra runtime tool referenced in buildpack code: ${hits}"
}

test_build_succeeds_without_extra_tools() {
    mkdir -p "${T}/noextra"
    local tool
    for tool in jq ruby node; do
        printf '#!/bin/sh\necho "%s was used by the buildpack" >>"%s/forbidden-tool-used"\nexit 99\n' "${tool}" "${T}" >"${T}/mockbin/${tool}"
        chmod +x "${T}/mockbin/${tool}"
    done
    fixture make_sigterm
    compile_ok
    assert_no_file "${T}/forbidden-tool-used"
    # and the produced app launches without them too
    export STARTED_FILE="${T}/started"
    dyno cpp-launch worker &
    local bg=$!
    wait_for_file "${STARTED_FILE}" || fail "worker did not start"
    kill -TERM "$(<"${STARTED_FILE}")"
    wait "${bg}" || true
    assert_no_file "${T}/forbidden-tool-used"
}

test_buildpack_has_no_hardcoded_project_paths() {
    local hits
    hits="$(cd "${REPO_ROOT}" && grep -nE '/home/claude|/mnt/user-data|cppgram|CppGram' bin/* lib/*.sh vendor/* || true)"
    [[ -z "${hits}" ]] || fail "project-specific paths in buildpack code: ${hits}"
}

test_buildpack_never_uses_unauthenticated_or_unverified_downloads() {
    local hits
    hits="$(cd "${REPO_ROOT}" && grep -nE 'allow-unauthenticated|allow-insecure|--insecure|curl .*\| *(ba)?sh|wget ' bin/* lib/*.sh vendor/* || true)"
    [[ -z "${hits}" ]] || fail "unsafe download pattern: ${hits}"
    grep -q "sha256sum --check" "${REPO_ROOT}/lib/deps.sh" || fail "ntgcalls download must be checksum verified"
    grep -q "proto '=https'" "${REPO_ROOT}/lib/deps.sh" || fail "downloads must be https only"
}

test_buildpack_has_no_eval() {
    local hits
    hits="$(cd "${REPO_ROOT}" && grep -nE '(^|[^a-z_])eval[[:space:]]' bin/* lib/*.sh vendor/* | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' || true)"
    [[ -z "${hits}" ]] || fail "eval found: ${hits}"
}

test_original_non_cpp_features_are_gone() {
    [[ ! -e "${REPO_ROOT}/lib/pip.sh" && ! -e "${REPO_ROOT}/bin/steps" ]] || fail "legacy files should have been removed"
}

test_release_files_have_executable_permissions() {
    local f
    for f in bin/detect bin/compile bin/release bin/report bin/test-compile vendor/cpp-launch \
        tests/run_tests.sh tests/gen_report.sh tests/lib/run_one.sh tests/mocks/bin/apt-get tests/mocks/bin/curl \
        tests/mocks/bin/cmake tests/mocks/bin/clang tests/mocks/bin/clang++; do
        [[ -x "${REPO_ROOT}/${f}" ]] || fail "${f} must be executable"
    done
}
