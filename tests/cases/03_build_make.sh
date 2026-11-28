# GNU Make / direct builds, C++17 & C++20, GCC and (stubbed) Clang

_run_app() { "${APP}/${1}"; }

test_make_default_standard_is_cpp20() {
    fixture make_hello
    compile_ok
    assert_log_has "Toolchain: gcc"
    assert_log_has "C++20 (default)"
    assert_contains "$(_run_app app)" "cplusplus=202002"
}

test_make_respects_project_cpp17() {
    fixture make_std17
    compile_ok
    assert_log_has "C++17 (project)"
    assert_log_lacks "-std=c++20"
    assert_contains "$(_run_app app)" "cplusplus=201703"
}

test_make_respects_project_cpp20() {
    fixture make_std20
    compile_ok
    assert_log_has "C++20 (project)"
    assert_contains "$(_run_app app)" "cplusplus=202002"
}

test_make_config_standard_17_when_project_is_silent() {
    fixture make_hello
    set_cfg CPP_STANDARD 17
    compile_ok
    assert_log_has "C++17 (config)"
    assert_contains "$(_run_app app)" "cplusplus=201703"
}

test_make_project_standard_wins_over_config_with_warning() {
    fixture make_std20
    set_cfg CPP_STANDARD 17
    compile_ok
    assert_log_has "CPP_STANDARD=17, but the project's own build files request C++20"
    assert_contains "$(_run_app app)" "cplusplus=202002"
}

test_make_jobs_and_targets_and_args_are_passed() {
    fixture make_hello
    set_cfg CPP_JOBS 3
    set_cfg CPP_MAKE_TARGETS app
    set_cfg CPP_MAKE_ARGS "V=1"
    compile_ok
    assert_log_matches '\$ make -C .* -j 3 .*V=1 app'
}

test_make_source_dir_subdirectory() {
    mkdir -p "${APP}/engine"
    cp -a "${REPO_ROOT}/tests/fixtures/make_hello/." "${APP}/engine/"
    echo "# top-level readme" >"${APP}/README.md"
    set_cfg CPP_SOURCE_DIR engine
    set_cfg CPP_BUILD_SYSTEM make
    compile_ok
    assert_exec "${APP}/engine/app"
    assert_log_has "executables: app"
}

test_make_failure_shows_compiler_error_and_report() {
    fixture make_hello
    echo 'this is not C++' >>"${APP}/main.cpp"
    compile_fails
    assert_log_has "Error: make failed"
    assert_log_has "error:"                               # compiler diagnostics are shown
    local report
    report="$("${BP}/bin/report" "${APP}" "${CACHE}" "${ENVD}")"
    assert_contains "${report}" '"failure_reason": "build::make"'
}

test_direct_compile_without_build_system_cpp20() {
    fixture direct_hello
    compile_ok
    assert_log_has "Detected build system: direct"
    assert_log_has "Compiling 2 source file(s) directly"
    assert_contains "$("${APP}/build/app")" "direct 42 cplusplus=202002"
}

test_direct_compile_cpp17_and_custom_executable() {
    fixture direct_hello
    set_cfg CPP_STANDARD 17
    set_cfg CPP_EXECUTABLE bot
    compile_ok
    assert_contains "$("${APP}/build/bot")" "cplusplus=201703"
    assert_log_has "No Procfile: default 'worker' process runs 'bot'"
}

test_make_clang_selection() {
    kind stub "clang/clang++ are shims that delegate to GCC; verifies selection logic only"
    use_mock clang clang++
    export MOCK_CLANG_LOG="${T}/clang.log"; : >"${MOCK_CLANG_LOG}"
    fixture make_hello
    set_cfg CPP_COMPILER clang
    compile_ok
    assert_log_has "Toolchain: clang 18.1.3"
    assert_log_has "CXX=clang++\\ -std=c++20"
    grep -q '^clang++ ' "${MOCK_CLANG_LOG}" || fail "clang++ was never invoked"
}

test_make_clang_missing_triggers_apt_resolution_and_clear_error() {
    hide_tools 'clang*'         # deterministic: pretend clang is not installed, whatever the host has
    use_fake_archive            # the fake archive has no 'clang' package
    fixture make_hello
    set_cfg CPP_COMPILER clang
    compile_fails
    assert_log_has "System packages needed: clang"
    assert_log_has "Could not resolve the apt packages: clang"
}

test_reproducible_builds_same_binary_in_different_directories() {
    fixture make_hello
    compile_ok
    local sum1 out1
    sum1="$(sha256sum "${APP}/app" | awk '{print $1}')"
    out1="$(_run_app app)"
    assert_contains "${out1}" "file=./main.cpp"           # build directory stripped from __FILE__

    local app2="${T}/another-build-dir-with-a-longer-name"
    mkdir -p "${app2}"
    cp -a "${REPO_ROOT}/tests/fixtures/make_hello/." "${app2}/"
    "${BP}/bin/compile" "${app2}" "${T}/cache2" "${ENVD}" >/dev/null 2>&1
    local sum2
    sum2="$(sha256sum "${app2}/app" | awk '{print $1}')"
    assert_eq "${sum1}" "${sum2}" "binaries built in different directories should be identical"
}

test_reproducibility_flags_can_be_disabled() {
    fixture make_hello
    set_cfg CPP_REPRODUCIBLE 0
    compile_ok
    assert_contains "$(_run_app app)" "file=${APP}/main.cpp"
}

test_strip_option_shrinks_binary() {
    fixture make_hello
    set_cfg CPP_STRIP 1
    compile_ok
    assert_log_has "Stripping binaries"
    ! readelf -S "${APP}/app" | grep -q '\.symtab' || fail "symbol table should be stripped"
}
