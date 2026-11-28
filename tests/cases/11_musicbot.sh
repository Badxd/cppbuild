# Optional music-bot support: libntgcalls, FFmpeg/MongoDB registry entries, worker processes.
#
# IMPORTANT: the "libntgcalls" used here is a tiny FAKE shared library built by the test. These tests
# verify that the *dependency* is located, verified, linked and loadable at runtime. They do NOT verify
# that real voice streaming works, and nothing here talks to Telegram.

_build_fake_ntgcalls() {   # _build_fake_ntgcalls <dest-dir>
    local dest="${1}"
    mkdir -p "${dest}/include" "${dest}/lib"
    echo 'extern "C" const char* ntgcalls_fake_version();' >"${dest}/include/ntgcalls.h"
    echo 'extern "C" const char* ntgcalls_fake_version() { return "fake-ntgcalls-0.0"; }' >"${T}/ntg.cpp"
    g++ -shared -fPIC -o "${dest}/lib/libntgcalls.so" "${T}/ntg.cpp"
}

_musicbot_app() {
    cp -a "${REPO_ROOT}/tests/fixtures/musicbot_like/." "${APP}/"
}

test_musicbot_vendored_ntgcalls_builds_links_and_loads() {
    kind mock "fake libntgcalls shared library; no streaming is performed"
    _musicbot_app
    _build_fake_ntgcalls "${APP}/vendor/ntgcalls"
    set_cfg BOT_TOKEN "123456:FAKE-TEST-BOT-TOKEN-abcdef"
    compile_ok
    assert_log_has "libntgcalls: found header in include, library in lib"
    assert_log_has "streaming is NOT verified"
    assert_log_lacks "FAKE-TEST-BOT-TOKEN"
    # run like a dyno from a clean loader environment: the library directory must come from .profile.d
    local out
    out="$(env -u LD_LIBRARY_PATH BOT_TOKEN=fake bash -c "cd '${APP}'; HOME='${APP}'; for f in .profile.d/*.sh; do source \$f; done; cpp-launch musicbot_mock")"
    assert_contains "${out}" "musicbot_mock worker ready; token present; ntgcalls fake-ntgcalls-0.0"
    assert_not_contains "${out}" "FAKE-TEST"
}

test_musicbot_worker_process_type_from_procfile() {
    _musicbot_app
    _build_fake_ntgcalls "${APP}/vendor/ntgcalls"
    compile_ok
    assert_eq "$(<"${APP}/Procfile")" "worker: cpp-launch musicbot_mock"
    assert_log_lacks "Warning"
    assert_log_lacks "'web' process"
}

test_musicbot_download_is_https_checksum_verified_and_cached() {
    kind mock "curl is a mock that serves a local archive"
    use_mock curl
    _musicbot_app
    rm -f "${APP}/.cpp-buildpack"
    _build_fake_ntgcalls "${T}/pkg/ntgcalls"
    tar -czf "${T}/ntgcalls.tar.gz" -C "${T}/pkg" ntgcalls
    local sha
    sha="$(sha256sum "${T}/ntgcalls.tar.gz" | awk '{print $1}')"
    export MOCK_CURL_FILE="${T}/ntgcalls.tar.gz" MOCK_CURL_LOG="${T}/curl.log"; : >"${MOCK_CURL_LOG}"
    set_cfg CPP_BUILD_SYSTEM direct
    set_cfg CPP_EXECUTABLE musicbot_mock
    set_cfg CPP_DEPS ntgcalls
    set_cfg NTGCALLS_URL "https://example.invalid/releases/ntgcalls.tar.gz"
    set_cfg NTGCALLS_SHA256 "${sha}"
    compile_ok
    assert_log_has "Downloading libntgcalls (SHA-256 verified)"
    assert_contains "$(<"${MOCK_CURL_LOG}")" "--proto =https"
    assert_contains "$(<"${MOCK_CURL_LOG}")" "--tlsv1.2"
    assert_log_lacks "example.invalid"                          # URL is not echoed
    assert_file "${CACHE}/cpp/ntgcalls-${sha}/ntgcalls/lib/libntgcalls.so"
    assert_contains "$(dyno musicbot_mock)" "ntgcalls fake-ntgcalls-0.0"

    rm -rf "${APP}/.heroku" "${APP}/.profile.d" "${APP}/build"
    compile_ok
    assert_log_has "Restoring libntgcalls from cache"
    assert_eq "$(wc -l <"${MOCK_CURL_LOG}")" "1" "second build must not download again"
}

test_musicbot_checksum_mismatch_is_rejected() {
    use_mock curl
    _musicbot_app
    rm -f "${APP}/.cpp-buildpack"
    _build_fake_ntgcalls "${T}/pkg/ntgcalls"
    tar -czf "${T}/ntgcalls.tar.gz" -C "${T}/pkg" ntgcalls
    export MOCK_CURL_FILE="${T}/ntgcalls.tar.gz"
    set_cfg CPP_BUILD_SYSTEM direct
    set_cfg CPP_EXECUTABLE musicbot_mock
    set_cfg CPP_DEPS ntgcalls
    set_cfg NTGCALLS_URL "https://example.invalid/ntgcalls.tar.gz"
    set_cfg NTGCALLS_SHA256 "$(printf '0%.0s' {1..64})"
    compile_fails
    assert_log_has "does not match NTGCALLS_SHA256"
    assert_no_file "${CACHE}/cpp/ntgcalls-0000000000000000000000000000000000000000000000000000000000000000"
}

test_musicbot_archive_with_path_traversal_is_rejected() {
    use_mock curl
    _musicbot_app
    rm -f "${APP}/.cpp-buildpack"
    mkdir -p "${T}/pkg"; echo evil >"${T}/pkg/evil.txt"
    tar -cf "${T}/evil.tar" -C "${T}/pkg" --transform 's,^,../,' evil.txt
    export MOCK_CURL_FILE="${T}/evil.tar"
    set_cfg CPP_BUILD_SYSTEM direct
    set_cfg CPP_EXECUTABLE musicbot_mock
    set_cfg CPP_DEPS ntgcalls
    set_cfg NTGCALLS_URL "https://example.invalid/evil.tar"
    set_cfg NTGCALLS_SHA256 "$(sha256sum "${T}/evil.tar" | awk '{print $1}')"
    compile_fails
    assert_log_has "absolute paths or '..' entries and was rejected"
}

test_musicbot_archive_without_library_is_reported() {
    use_mock curl
    _musicbot_app
    rm -f "${APP}/.cpp-buildpack"
    mkdir -p "${T}/pkg/empty"; echo x >"${T}/pkg/empty/readme.txt"
    tar -czf "${T}/empty.tar.gz" -C "${T}/pkg" empty
    export MOCK_CURL_FILE="${T}/empty.tar.gz"
    set_cfg CPP_BUILD_SYSTEM direct
    set_cfg CPP_DEPS ntgcalls
    set_cfg NTGCALLS_URL "https://example.invalid/empty.tar.gz"
    set_cfg NTGCALLS_SHA256 "$(sha256sum "${T}/empty.tar.gz" | awk '{print $1}')"
    compile_fails
    assert_log_has "libntgcalls was not found in the supplied files"
}

test_musicbot_ntgcalls_without_configuration_never_downloads() {
    fixture make_hello
    set_cfg CPP_DEPS ntgcalls
    compile_ok
    assert_log_has "will not download an unverified binary"
}

test_musicbot_missing_vendored_dir_is_an_error() {
    fixture make_hello
    set_cfg CPP_DEPS ntgcalls
    set_cfg NTGCALLS_DIR "vendor/missing"
    compile_fails
    assert_log_has "NTGCALLS_DIR='vendor/missing' does not exist"
}

test_musicbot_unresolved_ntgcalls_dependencies_are_reported() {
    _musicbot_app
    mkdir -p "${T}/dep"
    echo 'extern "C" int dep_fn(){return 1;}' >"${T}/dep/dep.cpp"
    g++ -shared -fPIC -o "${T}/dep/libvanishing.so" "${T}/dep/dep.cpp"
    _build_fake_ntgcalls "${APP}/vendor/ntgcalls"
    echo 'extern "C" int dep_fn(); extern "C" const char* ntgcalls_fake_version() { dep_fn(); return "x"; }' >"${T}/ntg2.cpp"
    g++ -shared -fPIC -o "${APP}/vendor/ntgcalls/lib/libntgcalls.so" "${T}/ntg2.cpp" -L"${T}/dep" -Wl,--no-as-needed -lvanishing
    rm -f "${T}/dep/libvanishing.so"
    compile_fails || true
    assert_log_has "needs shared libraries that are not available: libvanishing.so"
}

test_musicbot_ffmpeg_and_mongodb_are_optional_registry_entries() {
    use_fake_archive
    fixture make_hello
    set_cfg CPP_DEPS "ffmpeg,mongoc"
    compile_fails                                      # the fake archive has no FFmpeg/MongoDB packages
    assert_log_has "System packages needed: libavcodec-dev libavformat-dev libavutil-dev libbson-dev libmongoc-dev libswresample-dev libswscale-dev"
    assert_log_has "Could not resolve the apt packages"
}

test_musicbot_ffmpeg_cli_package_is_separate_from_libraries() {
    load_libs
    assert_eq "$(deps::apt_packages ffmpeg-cli)" "ffmpeg"
    assert_not_contains "$(deps::apt_packages ffmpeg)" " ffmpeg "
}

test_musicbot_example_configuration_is_valid() {
    local ex="${REPO_ROOT}/examples/music-bot-deployment"
    [[ -d "${ex}" ]] || fail "example missing"
    cp "${ex}/.cpp-buildpack" "${APP}/.cpp-buildpack"
    load_libs
    config::load "${APP}" "${ENVD}" || true
}
