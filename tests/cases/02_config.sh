# Environment variable / configuration validation

_bad_config() {   # _bad_config KEY VALUE EXPECTED-SUBSTRING
    fixture make_hello
    set_cfg "${1}" "${2}"
    compile_fails
    assert_log_has "Error: Invalid configuration."
    assert_log_has "${3}"
    assert_log_lacks "-----> Detected build system"   # fails before doing any work
}

test_config_rejects_unsupported_standard() { _bad_config CPP_STANDARD 23 "CPP_STANDARD must be one of: auto 17 20"; }
test_config_rejects_unknown_compiler() { _bad_config CPP_COMPILER msvc "CPP_COMPILER must be one of"; }
test_config_rejects_unknown_dependency() { _bad_config CPP_DEPS "openssl,leftpad" "unknown dependency 'leftpad'"; }
test_config_rejects_jobs_out_of_range() { _bad_config CPP_JOBS 0 "CPP_JOBS must be an integer from 1 to 64"; }
test_config_rejects_parent_dir_source_dir() { _bad_config CPP_SOURCE_DIR "../etc" "CPP_SOURCE_DIR must be a relative path"; }
test_config_rejects_absolute_source_dir() { _bad_config CPP_SOURCE_DIR "/etc" "CPP_SOURCE_DIR must be a relative path"; }
test_config_rejects_dot_build_dir_name() { _bad_config CPP_BUILD_DIR_NAME ".." "CPP_BUILD_DIR_NAME must be a single directory name"; }
test_config_rejects_executable_with_path() { _bad_config CPP_EXECUTABLE "bin/app" "CPP_EXECUTABLE must be a file name"; }
test_config_rejects_uppercase_process_type() { _bad_config CPP_PROCESS_TYPE "Web" "CPP_PROCESS_TYPE must be a Heroku process type"; }
test_config_rejects_command_substitution_in_run_args() { _bad_config CPP_RUN_ARGS '$(id)' "CPP_RUN_ARGS may only contain"; }
test_config_rejects_backticks_in_cmake_args() { _bad_config CPP_CMAKE_ARGS '`id`' "CPP_CMAKE_ARGS may only contain"; }
test_config_rejects_ampersand_in_make_args() { _bad_config CPP_MAKE_ARGS 'A=1 && id' "CPP_MAKE_ARGS may only contain"; }
test_config_rejects_bad_apt_package_name() { _bad_config CPP_APT_PACKAGES 'libfoo;id' "invalid Debian package name"; }
test_config_rejects_http_ntgcalls_url() { _bad_config NTGCALLS_URL "http://example.invalid/x.tgz" "must be an https:// URL"; }
test_config_rejects_bad_sha256() { _bad_config NTGCALLS_SHA256 "1234" "64 character hexadecimal"; }
test_config_rejects_reserved_passthrough_var() { _bad_config CPP_BUILD_ENV_VARS "PATH" "reserved variable 'PATH'"; }
test_config_rejects_bad_boolean() { _bad_config CPP_STRIP yes "CPP_STRIP must be one of: 0 1"; }

test_config_ntgcalls_url_requires_checksum() {
    fixture make_hello
    set_cfg NTGCALLS_URL "https://example.invalid/ntgcalls.tar.gz"
    compile_fails
    assert_log_has "NTGCALLS_SHA256 is not"
    assert_log_has "refuses to install a downloaded binary"
}

test_config_injection_attempt_does_not_execute() {
    fixture make_hello
    set_cfg CPP_CMAKE_ARGS "x \$(touch ${T}/PWNED)"
    compile_fails
    assert_no_file "${T}/PWNED"
}

test_config_unknown_cpp_var_is_warning_not_error() {
    fixture make_hello
    set_cfg CPP_STANDRAD 17
    compile_ok
    assert_log_has "Ignoring unknown config var 'CPP_STANDRAD'"
}

test_config_file_is_parsed_with_comments_and_quotes() {
    fixture make_hello
    cat >"${APP}/.cpp-buildpack" <<'EOF'
# comment
CPP_BUILD_TYPE = Debug
CPP_JOBS="2"
EOF
    compile_ok
    assert_log_has "CPP_BUILD_TYPE=Debug (.cpp-buildpack line 2)"
    assert_log_has "CPP_JOBS=2 (.cpp-buildpack line 3)"
}

test_config_file_rejects_unknown_key() {
    fixture make_hello
    echo 'CPP_NOPE=1' >"${APP}/.cpp-buildpack"
    compile_fails
    assert_log_has "Unknown setting 'CPP_NOPE'"
}

test_config_file_rejects_malformed_line() {
    fixture make_hello
    echo 'this is not a setting' >"${APP}/.cpp-buildpack"
    compile_fails
    assert_log_has "expected KEY=VALUE"
}

test_config_precedence_config_var_beats_file() {
    fixture make_hello
    echo 'CPP_BUILD_TYPE=Debug' >"${APP}/.cpp-buildpack"
    set_cfg CPP_BUILD_TYPE Release
    compile_ok
    assert_log_has "CPP_BUILD_TYPE=Release (config var)"
}

test_config_valid_run_args_with_port_reference() {
    fixture make_hello
    set_cfg CPP_RUN_ARGS '--port ${PORT}'
    set_cfg CPP_PROCESS_TYPE web
    compile_ok
    local out
    out="$(release)"
    assert_contains "${out}" 'web: .heroku/cpp/bin/cpp-launch app --port ${PORT}'
}
