# Compatibility testing with a representative C++20 CppGram-style project (tests/fixtures/cppgram_like).
#
# IMPORTANT: the fixture is a MOCK that uses CppGram's dependency set (OpenSSL, zlib, SQLite3, libcurl,
# Boost, nlohmann-json, CMake, C++20). It is not the real CppGram source and these tests do not prove
# that real CppGram builds. See CPPGRAM_INTEGRATION.md for how to run the real thing.

_source_checksum() { (cd "${APP}" && find CMakeLists.txt src Procfile -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum | awk '{print $1}'); }

test_cppgram_detection_and_standard_from_existing_cmake_config() {
    fixture cppgram_like
    detect
    assert_rc 0
    assert_contains "${DETECT_OUT}" "CMake"
    load_libs
    assert_eq "$(project::detect_standard "${APP}")" "20" "standard read from the project's CMakeLists.txt"
    config::load "${APP}" "${ENVD}"
    toolchain::select
    toolchain::decide_standard "$(project::detect_standard "${APP}")"
    assert_eq "${TOOLCHAIN_STD_INJECT}" "0" "buildpack must not override the project's standard"
    assert_eq "${TOOLCHAIN_STD_ORIGIN}" "project"
}

test_cppgram_dependency_selection_matches_its_cmake_file() {
    fixture cppgram_like
    load_libs
    config::load "${APP}" "${ENVD}"
    deps::select "${APP}"
    assert_eq "$(printf '%s\n' "${SELECTED_DEPS[@]}" | sort | tr '\n' ' ')" "boost curl nlohmann-json openssl sqlite3 zlib "
    assert_eq "${SELECTED_BOOST_COMPONENTS[*]}" "system"
}

test_cppgram_cmake_real_build_with_real_libraries() {
    command -v cmake >/dev/null 2>&1 || skip "cmake is not installed in this environment"
    pkg-config --exists openssl zlib sqlite3 libcurl 2>/dev/null || skip "real OpenSSL/zlib/SQLite3/libcurl dev packages are not installed here"
    [[ -f /usr/include/boost/version.hpp ]] || skip "real Boost dev headers are not installed here"
    fixture cppgram_like
    compile_ok
    assert_exec "${APP}/build/cppgram_mock"
}

test_cppgram_pipeline_with_mock_dependency_packages_gcc() {
    kind mock "direct build + fake dependency packages; CMake/real libraries are NOT exercised"
    use_fake_archive
    fixture cppgram_like
    local before
    before="$(_source_checksum)"
    set_cfg CPP_BUILD_SYSTEM direct          # CMake itself is unavailable offline; sources are used unchanged
    set_cfg CPP_EXECUTABLE cppgram_mock
    compile_ok
    assert_log_has "selected: openssl zlib sqlite3 curl boost nlohmann-json (boost components: system)"
    assert_log_has "libboost-dev libboost-system-dev libcurl4-openssl-dev libsqlite3-dev libssl-dev nlohmann-json3-dev zlib1g-dev"
    assert_log_has "Toolchain: gcc"
    assert_log_has "C++20 (project)"
    assert_log_lacks "Procfile process"                         # Procfile 'worker: cppgram_mock' resolves
    local out
    out="$(dyno cppgram_mock)"
    assert_contains "${out}" "cppgram_mock cplusplus=202002"
    assert_contains "${out}" '"zlib":"fake-zlib-9.9.9"'
    assert_contains "${out}" '"sqlite":"fake-sqlite-9.9.9"'
    assert_eq "$(_source_checksum)" "${before}" "the buildpack must not modify the project's sources"
    assert_eq "$(release)" "" "Procfile present -> no default process types"
}

test_cppgram_pipeline_with_mock_dependency_packages_clang_stub() {
    kind stub "clang is a GCC shim; dependencies are fake packages; verifies selection and flow only"
    use_fake_archive
    use_mock clang clang++
    export MOCK_CLANG_LOG="${T}/clang.log"; : >"${MOCK_CLANG_LOG}"
    fixture cppgram_like
    set_cfg CPP_BUILD_SYSTEM direct
    set_cfg CPP_EXECUTABLE cppgram_mock
    set_cfg CPP_COMPILER clang
    compile_ok
    assert_log_has "Toolchain: clang 18.1.3"
    grep -q '^clang++ ' "${MOCK_CLANG_LOG}" || fail "clang++ was not used"
    assert_contains "$(dyno cppgram_mock)" "cppgram_mock cplusplus=202002"
}

test_cppgram_cpp17_override_is_ignored_because_project_pins_cpp20() {
    use_fake_archive
    fixture cppgram_like
    set_cfg CPP_BUILD_SYSTEM direct
    set_cfg CPP_EXECUTABLE cppgram_mock
    set_cfg CPP_STANDARD 17
    compile_ok
    assert_log_has "request C++20"
}

test_cppgram_example_configuration_is_valid() {
    # The shipped example configuration must itself pass config validation.
    local ex="${REPO_ROOT}/examples/cppgram-integration"
    [[ -d "${ex}" ]] || fail "example missing"
    cp "${ex}/.cpp-buildpack" "${APP}/.cpp-buildpack"
    cp -a "${REPO_ROOT}/tests/fixtures/cppgram_like/." "${APP}/"
    cp "${ex}/.cpp-buildpack" "${APP}/.cpp-buildpack"
    load_libs
    config::load "${APP}" "${ENVD}"
    assert_eq "${CPP_CONFIG[CPP_COMPILER]}" "gcc"
}
