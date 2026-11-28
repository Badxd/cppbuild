# OPTIONAL tests: they need tools that are not part of the Heroku build target (Clang, shellcheck).
# They are NOT run by default; run them with:  tests/run_tests.sh --optional
# Reason: the default compiler is GCC and nothing in a GCC/CMake deployment depends on them; they are kept for
# anyone who uses CPP_COMPILER=clang or wants a lint pass.

_need_real_cmake() { command -v cmake >/dev/null 2>&1 || skip "cmake is not installed in this environment"; }
_run_app() { "${APP}/${1}"; }

test_make_real_clang() {
    command -v clang++ >/dev/null 2>&1 || skip "clang++ is not installed in this environment"
    fixture make_hello
    set_cfg CPP_COMPILER clang
    compile_ok
    assert_contains "$(_run_app app)" "cplusplus=202002"
}

test_cmake_real_gcc_and_clang_if_available() {
    _need_real_cmake
    command -v clang++ >/dev/null 2>&1 || skip "clang++ is not installed in this environment"
    fixture cmake_hello
    set_cfg CPP_COMPILER clang
    compile_ok
    assert_contains "$("${APP}/build/hello")" "cplusplus=202002"
}

test_scripts_shellcheck_if_available() {
    command -v shellcheck >/dev/null 2>&1 || skip "shellcheck is not installed in this environment"
    shellcheck -x -S warning "${REPO_ROOT}"/bin/* "${REPO_ROOT}"/lib/*.sh "${REPO_ROOT}"/vendor/cpp-launch
}
