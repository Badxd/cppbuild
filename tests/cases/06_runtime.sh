# Runtime: launcher, SIGTERM handling, Procfile, release, library paths, executable detection

_start_worker() {
    export STARTED_FILE="${T}/started" MARKER_FILE="${T}/marker" ARGS_FILE="${T}/args"
    dyno cpp-launch worker one "two words" &
    BG=$!
    wait_for_file "${STARTED_FILE}" || fail "worker did not start"
    WORKER_PID="$(<"${STARTED_FILE}")"
}

test_runtime_default_process_is_a_worker_not_a_web_server() {
    fixture make_sigterm
    compile_ok
    assert_eq "$(release)" $'---\ndefault_process_types:\n  worker: .heroku/cpp/bin/cpp-launch worker'
}

test_runtime_web_process_only_when_configured() {
    fixture make_sigterm
    set_cfg CPP_PROCESS_TYPE web
    compile_ok
    assert_contains "$(release)" "  web: .heroku/cpp/bin/cpp-launch worker"
}

test_runtime_launch_exec_mode_passes_args_and_handles_sigterm() {
    fixture make_sigterm
    compile_ok
    _start_worker
    kill -TERM "${WORKER_PID}"
    local rc=0
    wait "${BG}" || rc=$?
    assert_eq "${rc}" "7" "worker exit status is propagated"
    assert_file "${MARKER_FILE}"
    assert_eq "$(<"${ARGS_FILE}")" $'one\ntwo words'
}

test_runtime_supervise_mode_forwards_sigterm_and_exit_status() {
    fixture make_sigterm
    compile_ok
    export CPP_LAUNCH_MODE=supervise
    _start_worker
    local launcher
    launcher="$(ps -o ppid= -p "${WORKER_PID}" | tr -d ' ')"
    [[ "${launcher}" != "$$" ]] || fail "worker should be a child of the launcher"
    kill -TERM "${launcher}"
    local rc=0
    wait "${BG}" || rc=$?
    assert_eq "${rc}" "7" "child exit status is propagated"
    assert_file "${MARKER_FILE}"
}

test_runtime_supervise_mode_escalates_to_sigkill_after_timeout() {
    fixture make_sigterm
    compile_ok
    export CPP_LAUNCH_MODE=supervise CPP_SHUTDOWN_TIMEOUT=1 IGNORE_TERM=1
    _start_worker
    local launcher
    launcher="$(ps -o ppid= -p "${WORKER_PID}" | tr -d ' ')"
    local start=$SECONDS
    kill -TERM "${launcher}"
    local rc=0
    wait "${BG}" || rc=$?
    assert_eq "${rc}" "137" "SIGKILL after the shutdown timeout"
    ((SECONDS - start < 10)) || fail "escalation took too long"
    assert_no_file "${MARKER_FILE}"
}

test_runtime_launcher_reports_missing_executable() {
    fixture make_sigterm
    compile_ok
    local rc=0 out
    out="$(dyno cpp-launch does-not-exist 2>&1)" || rc=$?
    assert_eq "${rc}" "127"
    assert_contains "${out}" "executable 'does-not-exist' was not found"
}

test_runtime_launcher_usage_error() {
    fixture make_sigterm
    compile_ok
    local rc=0 out
    out="$(dyno cpp-launch 2>&1)" || rc=$?
    assert_eq "${rc}" "64"
    assert_contains "${out}" "usage: cpp-launch"
}

test_runtime_executables_are_on_path_and_launcher_is_in_slug() {
    fixture make_hello
    compile_ok
    assert_exec "${APP}/.heroku/cpp/bin/cpp-launch"
    [[ -L "${APP}/.heroku/cpp/bin/app" ]] || fail "app should be exposed as a symlink"
    [[ "$(readlink "${APP}/.heroku/cpp/bin/app")" != /* ]] || fail "symlink must be relative so it survives relocation"
    assert_contains "$(dyno app)" "cplusplus=202002"
}

test_runtime_slug_can_be_relocated() {
    fixture make_hello
    compile_ok
    mv "${APP}" "${T}/moved-slug"
    APP="${T}/moved-slug"
    assert_contains "$(dyno cpp-launch app)" "cplusplus=202002"
}

# ------------------------------------------------------------------------------- bundling
test_runtime_bundles_non_core_libs_but_never_glibc() {
    fixture make_hello
    compile_ok
    assert_log_has "Bundled"
    assert_file "${APP}/.heroku/cpp/lib/libstdc++.so.6"
    assert_no_file "${APP}/.heroku/cpp/lib/libc.so.6"
    assert_no_file "${APP}/.heroku/cpp/lib/libm.so.6"
    assert_no_file "${APP}/.heroku/cpp/lib/ld-linux-x86-64.so.2"
    # the app runs with the bundled libraries first on the loader path
    assert_contains "$(env -u LD_LIBRARY_PATH bash -c "cd '${APP}'; HOME='${APP}'; for f in .profile.d/*.sh; do source \$f; done; echo \$LD_LIBRARY_PATH")" ".heroku/cpp/lib"
}

test_runtime_bundling_can_be_disabled() {
    fixture make_hello
    set_cfg CPP_BUNDLE_LIBS 0
    compile_ok
    assert_log_has "not bundled"
    assert_no_file "${APP}/.heroku/cpp/lib"
}

test_runtime_unresolved_shared_library_is_reported() {
    fixture make_hello
    mkdir -p "${APP}/libs"
    echo 'int dep_fn(){return 1;}' >"${T}/dep.c"
    gcc -shared -fPIC -o "${APP}/libs/libvanishing.so" "${T}/dep.c"
    cat >"${APP}/Makefile" <<'EOF'
app: main.cpp
	$(CXX) $(CXXFLAGS) main.cpp -o app -L$(CURDIR)/libs -Wl,--no-as-needed -lvanishing -Wl,-rpath,$(CURDIR)/libs
	rm -f libs/libvanishing.so
EOF
    # the library disappears after linking -> the loader cannot resolve it
    echo 'extern "C" int dep_fn(); int keep = dep_fn();' >>"${APP}/main.cpp"
    compile_ok
    assert_log_has "Shared libraries could not be resolved at build time"
    assert_log_has "libvanishing.so"
}

test_runtime_shared_libs_in_build_tree_are_registered() {
    fixture make_hello
    mkdir -p "${APP}/plugins"
    echo 'int plug(){return 3;}' >"${T}/p.c"
    cat >"${APP}/Makefile" <<EOF
app: main.cpp
	\$(CXX) \$(CXXFLAGS) main.cpp -o app
	gcc -shared -fPIC -o ${APP}/plugins/libplug.so ${T}/p.c
EOF
    set_cfg CPP_BUILD_DIR_NAME plugins
    compile_ok
    assert_file_has "${APP}/.profile.d/cpp.sh" '${HOME}/plugins'
}

# ---------------------------------------------------------------------- executable discovery
test_runtime_ambiguous_executables_need_explicit_choice() {
    fixture make_hello
    cat >"${APP}/Makefile" <<'EOF'
all:
	$(CXX) $(CXXFLAGS) main.cpp -o alpha
	$(CXX) $(CXXFLAGS) main.cpp -o beta
EOF
    compile_ok
    assert_log_has "several executables and none could be chosen automatically"
    assert_eq "$(release)" ""
    set_cfg CPP_EXECUTABLE beta
    rm -f "${APP}/alpha" "${APP}/beta"
    rm -rf "${APP}/.heroku" "${APP}/.profile.d"
    compile_ok
    assert_contains "$(release)" "cpp-launch beta"
}

test_runtime_test_programs_are_not_chosen_as_default() {
    fixture make_hello
    cat >"${APP}/Makefile" <<'EOF'
all:
	$(CXX) $(CXXFLAGS) main.cpp -o bot
	$(CXX) $(CXXFLAGS) main.cpp -o test_bot
EOF
    compile_ok
    assert_contains "$(release)" "cpp-launch bot"
}

test_runtime_missing_configured_executable_is_an_error() {
    fixture make_hello
    set_cfg CPP_EXECUTABLE nope
    compile_fails
    assert_log_has "CPP_EXECUTABLE='nope' was not produced by the build"
    assert_log_has "Executables found: app"
}

test_runtime_library_only_project_succeeds_without_process() {
    printf 'all:\n\ttrue\n' >"${APP}/Makefile"
    echo 'int f(){return 1;}' >"${APP}/lib.cpp"
    set_cfg CPP_BUILD_SYSTEM make
    compile_ok
    assert_log_has "No executable was found and the app has no Procfile"
    assert_eq "$(release)" ""
}

# ------------------------------------------------------------------------------- Procfile
test_procfile_present_is_respected_and_release_is_silent() {
    fixture make_hello
    echo 'worker: ./app' >"${APP}/Procfile"
    compile_ok
    assert_log_has "Procfile found: Heroku will use it"
    assert_log_lacks "Warning"
    assert_eq "$(release)" ""
}

test_procfile_bare_executable_name_resolves_via_path() {
    fixture make_hello
    echo 'worker: app --flag' >"${APP}/Procfile"
    compile_ok
    assert_log_lacks "Warning"
}

test_procfile_path_to_missing_binary_warns() {
    fixture make_hello
    echo 'worker: ./build/missing' >"${APP}/Procfile"
    compile_ok
    assert_log_has "runs './build/missing', which does not exist after the build"
}

test_procfile_unknown_command_warns() {
    fixture make_hello
    echo 'worker: nosuchprogram' >"${APP}/Procfile"
    compile_ok
    assert_log_has "'nosuchprogram', which is neither a built executable nor a known command"
}

test_procfile_env_assignment_and_exec_prefix_are_understood() {
    fixture make_hello
    echo 'worker: LOG_LEVEL=debug exec ./app' >"${APP}/Procfile"
    compile_ok
    assert_log_lacks "Warning"
}

test_procfile_malformed_line_and_crlf_and_empty() {
    fixture make_hello
    printf 'worker ./app\r\n' >"${APP}/Procfile"
    compile_ok
    assert_log_has "Windows (CRLF) line endings"
    assert_log_has "is not in 'type: command' form"
    assert_log_has "Procfile contains no valid process definitions"
}

test_procfile_web_process_reminds_about_port() {
    fixture make_hello
    echo 'web: ./app' >"${APP}/Procfile"
    compile_ok
    assert_log_has "bind to \$PORT"
}

test_procfile_types_are_recorded_in_report() {
    fixture make_hello
    printf 'worker: ./app\nclock: ./app\n' >"${APP}/Procfile"
    compile_ok
    assert_contains "$("${BP}/bin/report" "${APP}" "${CACHE}" "${ENVD}")" '"procfile_types": "worker,clock"'
}

# ------------------------------------------------------------------------------ env scripts
test_runtime_profile_and_export_files() {
    fixture make_hello
    compile_ok
    assert_file_has "${APP}/.profile.d/cpp.sh" 'CPP_BUILDPACK_HOME'
    assert_file_has "${APP}/.profile.d/cpp.sh" 'CPP_SHUTDOWN_TIMEOUT=${CPP_SHUTDOWN_TIMEOUT:-25}'
    assert_file_has "${BP}/export" "${APPROOT}/.heroku/cpp/bin"
}

test_runtime_web_concurrency_is_opt_in() {
    fixture make_hello
    compile_ok
    assert_no_file "${APP}/.profile.d/WEB_CONCURRENCY.sh"
}

test_runtime_web_concurrency_when_enabled_honours_memory_limit() {
    fixture make_hello
    set_cfg CPP_WEB_CONCURRENCY 1
    compile_ok
    assert_file "${APP}/.profile.d/WEB_CONCURRENCY.sh"
    echo 536870912 >"${T}/memlimit"                       # 512 MB -> 2 processes
    assert_eq "$(env -u WEB_CONCURRENCY CPP_MEMORY_LIMIT_FILE="${T}/memlimit" bash -c "cd '${APP}'; HOME='${APP}'; for f in .profile.d/*.sh; do source \$f; done; echo \$WEB_CONCURRENCY")" "2"
    assert_eq "$(WEB_CONCURRENCY=9 CPP_MEMORY_LIMIT_FILE="${T}/memlimit" bash -c "cd '${APP}'; HOME='${APP}'; for f in .profile.d/*.sh; do source \$f; done; echo \$WEB_CONCURRENCY")" "9" "explicit value wins"
}
