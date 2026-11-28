# Error handling, secrets, hooks, diagnostics

_set_secrets() {
    set_cfg BOT_TOKEN "123456:FAKE-TEST-BOT-TOKEN-abcdef"
    set_cfg MONGO_URI "mongodb://dbuser:s3cr3tpass@db.example.invalid/music"
    set_cfg API_HASH "0123456789abcdef0123456789abcdef"
    set_cfg PLAIN_SETTING "visible-value"
}

test_secrets_are_redacted_from_hook_output() {
    fixture make_hello
    _set_secrets
    mkdir -p "${APP}/bin"
    cat >"${APP}/bin/pre_compile" <<'EOF'
#!/usr/bin/env bash
echo "token=${BOT_TOKEN}"
echo "uri=${MONGO_URI}"
echo "hash=${API_HASH}"
echo "plain=${PLAIN_SETTING}"
echo "inline credential mongodb://other:hunter22@host/db"
EOF
    compile_ok
    assert_log_has "token=[REDACTED]"
    assert_log_has "uri=[REDACTED]"
    assert_log_has "hash=[REDACTED]"
    assert_log_has "plain=visible-value"                         # non-secret names are not masked
    assert_log_has "mongodb://other:[REDACTED]@host/db"          # URL credentials are masked
    assert_log_lacks "FAKE-TEST-BOT-TOKEN"
    assert_log_lacks "s3cr3tpass"
    assert_log_lacks "hunter22"
}

test_secrets_are_redacted_from_failing_build_output() {
    fixture make_hello
    _set_secrets
    cat >"${APP}/Makefile" <<'EOF'
app:
	@echo "connecting with $$BOT_TOKEN" >&2; false
EOF
    mkdir -p "${APP}/bin"
    printf '#!/usr/bin/env bash\ntrue\n' >"${APP}/bin/pre_compile"
    # build commands do not receive config vars unless passed through
    set_cfg CPP_BUILD_ENV_VARS "BOT_TOKEN"
    compile_fails
    assert_log_has "Error: make failed"
    assert_log_has "connecting with [REDACTED]"
    assert_log_lacks "FAKE-TEST-BOT-TOKEN"
}

test_secrets_config_vars_are_not_leaked_into_build_environment_by_default() {
    fixture make_hello
    _set_secrets
    cat >"${APP}/Makefile" <<'EOF'
app:
	@test -z "$$BOT_TOKEN" || { echo "LEAKED"; exit 1; }
	$(CXX) $(CXXFLAGS) main.cpp -o app
EOF
    compile_ok
}

test_secrets_buildpack_does_not_print_config_values() {
    fixture make_hello
    _set_secrets
    set_cfg CPP_JOBS 2
    compile_ok
    assert_log_lacks "visible-value"
    assert_log_lacks "mongodb://"
    assert_log_has "CPP_JOBS=2 (config var)"
}

test_secrets_xtrace_warns_about_exposure() {
    fixture make_hello
    export BUILDPACK_XTRACE=1
    compile_ok
    assert_log_has "BUILDPACK_XTRACE=1 is set. The trace output is NOT redacted"
}

# ------------------------------------------------------------------------------------- hooks
test_hooks_pre_compile_can_generate_the_project() {
    mkdir -p "${APP}/bin"
    cp "${REPO_ROOT}/tests/fixtures/make_hello/main.cpp" "${APP}/"
    cat >"${APP}/bin/pre_compile" <<'EOF'
#!/usr/bin/env bash
printf 'CXX ?= g++\napp: main.cpp\n\t$(CXX) $(CXXFLAGS) main.cpp -o app\n' > Makefile
EOF
    compile_ok
    assert_log_has "Running bin/pre_compile hook"
    assert_exec "${APP}/app"
}

test_hooks_post_compile_runs_after_the_build() {
    fixture make_hello
    mkdir -p "${APP}/bin"
    cat >"${APP}/bin/post_compile" <<'EOF'
#!/usr/bin/env bash
test -x ./app && echo "app exists in post_compile"
EOF
    compile_ok
    assert_log_has "app exists in post_compile"
}

test_hooks_failure_fails_build_with_reason() {
    fixture make_hello
    mkdir -p "${APP}/bin"
    printf '#!/usr/bin/env bash\necho boom >&2\nexit 3\n' >"${APP}/bin/pre_compile"
    compile_fails
    assert_log_has "boom"
    assert_log_has "Failed to run the bin/pre_compile script"
    assert_contains "$("${BP}/bin/report" "${APP}" "${CACHE}" "${ENVD}")" '"failure_reason": "hooks::pre_compile"'
}

# ---------------------------------------------------------------------- project diagnostics
test_error_meson_project_is_rejected_with_explanation() {
    fixture meson_only
    compile_fails
    assert_log_has "This project uses Meson"
    assert_log_has "does not support"
    assert_contains "$("${BP}/bin/report" "${APP}" "${CACHE}" "${ENVD}")" '"failure_reason": "build::meson-unsupported"'
}

test_error_no_build_system_lists_directory_contents() {
    fixture empty_app
    compile_fails
    assert_log_has "No supported C++ build system was found"
    assert_log_has "README.md"
}

test_error_missing_source_dir() {
    fixture make_hello
    set_cfg CPP_SOURCE_DIR nothere
    compile_fails
    assert_log_has "CPP_SOURCE_DIR='nothere' does not exist"
}

test_error_existing_cpp_dir_in_source() {
    fixture make_hello
    mkdir -p "${APP}/.heroku/cpp"
    echo x >"${APP}/.heroku/cpp/leftover"
    compile_fails
    assert_log_has "Existing '.heroku/cpp/' directory found"
}

test_error_duplicate_buildpack_run() {
    fixture make_hello
    mkdir -p "${APP}/.heroku/cpp"
    touch "${APP}/.heroku/cpp/.buildpack-ran"
    export CPP_BUILDPACK_HOME="${APPROOT}/.heroku/cpp"
    compile_fails
    assert_log_has "has already been run during this build"
}

test_error_compiler_failure_contains_diagnostics_and_hint() {
    fixture direct_hello
    echo 'int broken( {' >>"${APP}/src/util.cpp"
    compile_fails
    assert_log_has "Error: direct compilation failed"
    assert_log_has "Set CPP_VERBOSE=1 for the full log"
    assert_log_has "util.cpp"
}

test_error_verbose_mode_streams_full_output() {
    fixture make_hello
    set_cfg CPP_VERBOSE 1
    compile_ok
    assert_log_has "g++"
}

test_error_standard_too_new_for_compiler() {
    kind stub "fake 'old gcc' via a g++ shim reporting version 9"
    printf '#!/bin/sh\ncase "$1" in -dumpfullversion|-dumpversion) echo 9.4.0;; *) exec /usr/bin/g++ "$@";; esac\n' >"${T}/mockbin/g++"
    chmod +x "${T}/mockbin/g++"
    fixture make_std20
    compile_fails
    assert_log_has "C++20 requires gcc 10 or newer, but gcc 9.4.0 is installed"
}

test_error_old_compiler_falls_back_to_cpp17_when_standard_is_defaulted() {
    kind stub "fake 'old gcc' via a g++ shim reporting version 9"
    printf '#!/bin/sh\ncase "$1" in -dumpfullversion|-dumpversion) echo 9.4.0;; *) exec /usr/bin/g++ "$@";; esac\n' >"${T}/mockbin/g++"
    chmod +x "${T}/mockbin/g++"
    fixture make_hello
    compile_ok
    assert_log_has "too old for the default C++20; falling back to C++17"
    assert_contains "$("${APP}/app")" "cplusplus=201703"
}

test_report_is_valid_json_for_success_and_failure() {
    fixture make_hello
    compile_ok
    local json
    json="$("${BP}/bin/report" "${APP}" "${CACHE}" "${ENVD}")"
    [[ "$(head -c1 <<<"${json}")" == "{" && "$(tail -n1 <<<"${json}")" == "}" ]] || fail "not a JSON object"
    assert_contains "${json}" '"build_system": "make"'
    assert_contains "${json}" '"compiler": "gcc"'
    # no trailing comma before the closing brace
    ! tail -n2 <<<"${json}" | head -n1 | grep -q ',$' || fail "trailing comma"
}

test_report_without_any_build_is_empty_object() {
    assert_eq "$("${BP}/bin/report" "${APP}" "${CACHE}" "${ENVD}")" "{}"
}

test_test_compile_builds_with_tests_enabled() {
    fixture make_hello
    "${BP}/bin/test-compile" "${APP}" "${CACHE}" "${ENVD}" >"${T}/compile.raw" 2>&1 || fail "test-compile failed"
    strip_ansi <"${T}/compile.raw" >"${LOG}"
    assert_log_has "CPP_BUILD_TESTS=1 (environment variable)"
}
