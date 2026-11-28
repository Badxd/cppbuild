# Cache restoration, invalidation and interrupted builds

_zlib_app() {
    cat >"${APP}/main.cpp" <<'EOF'
#include <iostream>
#include <zlib.h>
int main() { std::cout << "zlib=" << zlibVersion() << "\n"; }
EOF
    cat >"${APP}/Makefile" <<'EOF'
CXX ?= g++
CXXFLAGS += $(shell pkg-config --cflags zlib)
app: main.cpp
	$(CXX) $(CXXFLAGS) main.cpp -o app $(shell pkg-config --libs zlib)
EOF
}
_report() { "${BP}/bin/report" "${APP}" "${CACHE}" "${ENVD}"; }
_fresh_slug() { rm -rf "${APP}/.heroku" "${APP}/.profile.d" "${APP}/app"; }

test_cache_first_build_empty_second_build_reused_without_network() {
    kind mock "fake apt archive"
    use_fake_archive
    _zlib_app
    compile_ok
    assert_contains "$(_report)" '"cache_status": "empty"'
    assert_file "${CACHE}/cpp/apt/root/usr/include/zlib.h"
    assert_file "${CACHE}/cpp/apt/meta"
    local calls_before
    calls_before="$(wc -l <"${MOCK_APT_LOG}")"

    _fresh_slug                                   # Heroku starts every build from a clean slug
    compile_ok
    assert_log_has "Restoring cached system packages"
    assert_contains "$(_report)" '"cache_status": "reused"'
    assert_eq "$(wc -l <"${MOCK_APT_LOG}")" "${calls_before}" "no apt-get calls on a cache hit"
    assert_contains "$("${APP}/app")" "zlib=fake-zlib-9.9.9"
}

test_cache_discarded_when_package_set_changes() {
    use_fake_archive
    _zlib_app
    compile_ok
    _fresh_slug
    set_cfg CPP_APT_PACKAGES "libtestextra-dev"
    compile_ok
    assert_log_has "Discarding cache since:"
    assert_log_has "The set of system packages to install has changed"
    assert_contains "$(_report)" '"cache_status": "discarded"'
    assert_file "${CACHE}/cpp/apt/root/usr/share/extra/file"
}

test_cache_discarded_when_stack_changes() {
    use_fake_archive
    _zlib_app
    compile_ok
    _fresh_slug
    STACK=heroku-26 compile_ok
    assert_log_has "The stack has changed from heroku-24 to heroku-26"
}

test_cache_discarded_when_lockfile_changes() {
    use_fake_archive
    _zlib_app
    printf '%s\n' "zlib1g-dev=1:1.3.dfsg-3.1ubuntu2.3" "libfakeruntime1=1.0-1" >"${APP}/cpp-apt.lock"
    compile_ok
    _fresh_slug
    echo "# edited" >>"${APP}/cpp-apt.lock"
    compile_ok
    assert_log_has "Discarding cache since:"
}

test_cache_removed_when_overlay_no_longer_needed() {
    use_fake_archive
    _zlib_app
    compile_ok
    assert_file "${CACHE}/cpp/apt/meta"
    _fresh_slug
    rm -f "${APP}/Makefile" "${APP}/main.cpp"
    fixture make_hello
    compile_ok
    assert_no_file "${CACHE}/cpp/apt"
}

test_cache_corrupt_entry_is_treated_as_empty() {
    use_fake_archive
    _zlib_app
    compile_ok
    rm -f "${CACHE}/cpp/apt/meta"                 # simulate a damaged cache
    _fresh_slug
    compile_ok
    assert_contains "$(_report)" '"cache_status": "empty"'
    assert_file "${CACHE}/cpp/apt/meta"
}

test_cache_stale_temporary_directories_are_removed() {
    fixture make_hello
    mkdir -p "${CACHE}/cpp/.apt-tmp.99999/junk"
    compile_ok
    assert_no_file "${CACHE}/cpp/.apt-tmp.99999"
}

test_cache_has_no_temporary_leftovers_after_success() {
    use_fake_archive
    _zlib_app
    compile_ok
    [[ -z "$(find "${CACHE}" -name '.*-tmp.*')" ]] || fail "temporary cache dirs left behind"
    [[ -z "$(find "${TMPDIR}" -maxdepth 1 -name 'cpp-buildpack.*')" ]] || fail "scratch dir left behind"
}

test_cache_build_data_previous_build_is_kept() {
    fixture make_hello
    compile_ok
    _fresh_slug
    compile_ok
    assert_file "${CACHE}/build-data/cpp-prev.tsv"
}

# -------------------------------------------------------------------- interrupted builds
test_interrupted_build_cleans_up_and_next_build_succeeds() {
    use_fake_archive
    _zlib_app
    mkdir -p "${APP}/bin"
    cat >"${APP}/bin/pre_compile" <<EOF
#!/usr/bin/env bash
touch "${T}/hook-started"
sleep 60
EOF
    chmod +x "${APP}/bin/pre_compile"

    setsid "${BP}/bin/compile" "${APP}" "${CACHE}" "${ENVD}" >"${T}/compile.raw" 2>&1 &
    local pid=$!
    wait_for_file "${T}/hook-started" || fail "hook never started"
    kill -TERM -- "-${pid}"
    local rc=0
    wait "${pid}" || rc=$?
    strip_ansi <"${T}/compile.raw" >"${LOG}"
    assert_eq "${rc}" "143" "exit status after SIGTERM"
    assert_log_has "The build was interrupted (SIGTERM)"
    [[ -z "$(find "${TMPDIR}" -maxdepth 1 -name 'cpp-buildpack.*')" ]] || fail "scratch dir left behind"
    [[ -z "$(find "${CACHE}" -name '.*-tmp.*' 2>/dev/null)" ]] || fail "partial cache write left behind"
    assert_contains "$("${BP}/bin/report" "${APP}" "${CACHE}" "${ENVD}")" '"failure_reason": "interrupted::TERM"'

    # recover: remove the hook and rebuild from the same (dirty) directories
    rm -f "${APP}/bin/pre_compile"
    rm -rf "${APP}/.heroku" "${APP}/.profile.d"
    compile_ok
    assert_contains "$("${APP}/app")" "zlib=fake-zlib-9.9.9"
}

test_interrupted_during_apt_phase_leaves_no_partial_cache() {
    use_fake_archive
    _zlib_app
    # make the mock 'download' step hang so the signal arrives mid-install
    cat >"${T}/mockbin/apt-get.slow" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do [[ "\$a" == download ]] && { touch "${T}/download-started"; sleep 60; }; done
exec "${REPO_ROOT}/tests/mocks/bin/apt-get" "\$@"
EOF
    chmod +x "${T}/mockbin/apt-get.slow"
    mv "${T}/mockbin/apt-get.slow" "${T}/mockbin/apt-get"

    setsid "${BP}/bin/compile" "${APP}" "${CACHE}" "${ENVD}" >"${T}/compile.raw" 2>&1 &
    local pid=$!
    wait_for_file "${T}/download-started" || fail "download never started"
    kill -TERM -- "-${pid}"
    local rc=0
    wait "${pid}" || rc=$?
    assert_eq "${rc}" "143"
    assert_no_file "${CACHE}/cpp/apt"            # nothing half-written was published to the cache
    [[ -z "$(find "${TMPDIR}" -maxdepth 1 -name 'cpp-buildpack.*')" ]] || fail "scratch dir left behind"
}
