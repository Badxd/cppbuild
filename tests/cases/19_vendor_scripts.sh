# Tests for the scripts that ship into the slug: vendor/WEB_CONCURRENCY.sh, vendor/cpp-launch, vendor/cpp-check-libs.
# They run the real scripts; WEB_CONCURRENCY is driven through its documented CPP_MEMORY_LIMIT_FILE override and an
# `nproc` shim so the result does not depend on the machine running the suite.

_wc() {   # _wc <memory-bytes> <cores> [VAR=value ...]  -> one line: WC=<n|unset> BY=<..> RAM=<..> plus any stderr message
    printf '%s' "${1}" >"${T}/mem"
    mkdir -p "${T}/shim"
    printf '#!/bin/sh\necho %s\n' "${2}" >"${T}/shim/nproc"
    chmod +x "${T}/shim/nproc"
    # BASH_ENV/COV_DIR are passed through only so tests/coverage.sh can trace the script; they are unset normally
    env -i PATH="${T}/shim:/usr/bin:/bin" DYNO="${DYNO_UNDER_TEST:-web.1}" CPP_MEMORY_LIMIT_FILE="${T}/mem" \
        ${BASH_ENV:+BASH_ENV="${BASH_ENV}"} ${COV_DIR:+COV_DIR="${COV_DIR}"} "${@:3}" \
        bash -c 'source "$1"; echo "WC=${WEB_CONCURRENCY:-unset} BY=${WEB_CONCURRENCY_SET_BY:-} RAM=${DYNO_RAM:-}"' _ "${REPO_ROOT}/vendor/WEB_CONCURRENCY.sh" 2>&1
}

test_web_concurrency_is_limited_by_memory_when_ram_is_the_smaller_bound() {
    local out; out="$(_wc 536870912 64)"            # 512 MB / 256 = 2 processes; 64 cores would allow 129
    assert_contains "${out}" "WC=2 BY=heroku/cpp RAM=512"
    assert_contains "${out}" "based on the available memory"
}

test_web_concurrency_is_limited_by_cores_when_cpu_is_the_smaller_bound() {
    local out; out="$(_wc 8589934592 2)"            # 8 GB would allow 32 processes; 2 cores allow 5
    assert_contains "${out}" "WC=5 BY=heroku/cpp RAM=8192"
    assert_contains "${out}" "based on the number of CPU cores"
}

test_web_concurrency_never_drops_below_one_process() {
    assert_contains "$(_wc 104857600 8)" "WC=1 "     # 100 MB is below the 256 MB per-process minimum
}

test_web_concurrency_respects_a_value_the_app_already_set() {
    local out; out="$(_wc 536870912 4 WEB_CONCURRENCY=7)"
    assert_contains "${out}" "WC=7 BY= "
    assert_contains "${out}" "already set"
}

test_web_concurrency_stays_quiet_on_non_web_dynos() {
    DYNO_UNDER_TEST="worker.1" assert_not_contains "$(DYNO_UNDER_TEST=worker.1 _wc 536870912 64)" "C++ buildpack:"
    assert_contains "$(DYNO_UNDER_TEST=worker.1 _wc 536870912 64)" "WC=2 "
}

test_web_concurrency_ignores_an_unlimited_memory_value() {
    # 2 TB is above the 1 TB sanity limit (cgroup v1 reports a huge number when unlimited): it must not be used
    assert_not_contains "$(_wc 2199023255552 4)" "RAM=2097152"
    assert_not_contains "$(_wc max 4)" "RAM=max"
}

# ---------------------------------------------------------------------------------------------- cpp-launch

_prog() {   # _prog <name> <body>
    printf '#!/usr/bin/env bash\n%s\n' "${2}" >"${T}/${1}"
    chmod +x "${T}/${1}"
}

test_launcher_runs_a_program_given_by_path_and_passes_its_arguments() {
    _prog hello 'echo "args: $*"'
    assert_eq "$(bash "${REPO_ROOT}/vendor/cpp-launch" "${T}/hello" one "two words")" "args: one two words"
}

test_launcher_usage_and_missing_program_have_distinct_exit_codes() {
    local rc=0
    bash "${REPO_ROOT}/vendor/cpp-launch" >/dev/null 2>&1 || rc=$?
    assert_eq "${rc}" "64"
    rc=0
    bash "${REPO_ROOT}/vendor/cpp-launch" definitely-not-here >"${T}/o" 2>&1 || rc=$?
    assert_eq "${rc}" "127"
    assert_contains "$(<"${T}/o")" "set CPP_EXECUTABLE at build time or fix your Procfile"
}

test_launcher_supervise_mode_passes_through_the_exit_status_even_with_a_bad_timeout() {
    _prog fails 'exit 5'
    local rc=0
    CPP_LAUNCH_MODE=supervise CPP_SHUTDOWN_TIMEOUT=abc bash "${REPO_ROOT}/vendor/cpp-launch" "${T}/fails" || rc=$?
    assert_eq "${rc}" "5"
}

test_launcher_kills_a_program_that_ignores_sigterm_after_the_shutdown_timeout() {
    kind real "real processes and real signals; the program refuses SIGTERM, so only the SIGKILL timer can stop it"
    _prog stubborn "trap '' TERM; while true; do sleep 1; done"
    CPP_LAUNCH_MODE=supervise CPP_SHUTDOWN_TIMEOUT=1 bash "${REPO_ROOT}/vendor/cpp-launch" "${T}/stubborn" &
    local pid=$! start rc=0
    sleep 1
    start="${SECONDS}"
    kill -TERM "${pid}"
    wait "${pid}" || rc=$?
    assert_eq "${rc}" "137" "exit status of a SIGKILLed child is 128+9"
    ((SECONDS - start <= 8)) || fail "the launcher took $((SECONDS - start))s to enforce the 1s shutdown timeout"
}

# ---------------------------------------------------------------------------------------------- cpp-check-libs

_shared_lib_pair() {   # builds ${T}/libs/libaudb.so.1 (the dependency) and ${T}/libs/libauda.so (needs it)
    mkdir -p "${T}/libs"
    echo 'int audb(void){ return 2; }' >"${T}/b.c"
    gcc -shared -fPIC -Wl,-soname,libaudb.so.1 -o "${T}/libs/libaudb.so.1" "${T}/b.c"
    echo 'int audb(void); int auda(void){ return audb() + 1; }' >"${T}/a.c"
    gcc -shared -fPIC -o "${T}/libs/libauda.so" "${T}/a.c" -L"${T}/libs" -l:libaudb.so.1
}

test_check_libs_treats_a_shared_library_as_one_not_as_static() {
    kind real "real shared libraries (this is how libntgcalls is checked on a dyno)"
    _shared_lib_pair
    chmod 600 "${T}/libs/libauda.so"
    local out rc=0
    out="$(LD_LIBRARY_PATH="${T}/libs" bash "${REPO_ROOT}/vendor/cpp-check-libs" "${T}/libs/libauda.so" 2>&1)" || rc=$?
    assert_eq "${rc}" "0"
    assert_contains "${out}" "linkage: shared-library"
    assert_not_contains "${out}" "statically linked"
    assert_contains "${out}" "libraries: all resolved"
    assert_contains "${out}" "RESULT: no problems found"
}

test_check_libs_reports_an_unresolved_dependency_of_a_shared_library() {
    kind real "real shared libraries; the dependency is deleted"
    _shared_lib_pair
    rm -f "${T}/libs/libaudb.so.1"
    local out rc=0
    out="$(LD_LIBRARY_PATH="" CPP_BUILDPACK_HOME="${T}/empty" bash "${REPO_ROOT}/vendor/cpp-check-libs" "${T}/libs/libauda.so" 2>&1)" || rc=$?
    assert_eq "${rc}" "1"
    assert_contains "${out}" "linkage: shared-library"
    assert_contains "${out}" "libaudb.so.1"
    assert_contains "${out}" "not present anywhere under"
}

test_check_libs_says_so_when_the_target_is_not_an_elf_file() {
    printf '#!/bin/sh\necho hi\n' >"${T}/script.sh"; chmod +x "${T}/script.sh"
    local out rc=0
    out="$(bash "${REPO_ROOT}/vendor/cpp-check-libs" "${T}/script.sh" 2>&1)" || rc=$?
    assert_eq "${rc}" "0"
    assert_contains "${out}" "linkage: not-elf"
    assert_contains "${out}" "not an ELF executable; nothing to check"
}
