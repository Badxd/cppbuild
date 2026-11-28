# CMake builds. Real-CMake tests are skipped when cmake is not installed; the "stub" tests exercise the
# buildpack's CMake code path with a recording stand-in for cmake (they do not prove CMake works).

_need_real_cmake() { command -v cmake >/dev/null 2>&1 || skip "cmake is not installed in this environment (run on a machine/image with CMake)"; }

test_cmake_real_cpp20_project() {
    _need_real_cmake
    fixture cmake_hello
    compile_ok
    assert_log_has "Detected build system: cmake"
    assert_contains "$("${APP}/build/hello")" "cplusplus=202002"
}

test_cmake_real_default_standard_is_cpp20() {
    _need_real_cmake
    fixture cmake_nostd
    compile_ok
    assert_contains "$("${APP}/build/nostd")" "cplusplus=202002"
}

test_cmake_real_shared_library_with_install_rules() {
    _need_real_cmake
    fixture cmake_shared_lib
    compile_ok
    assert_log_has "Installing CMake install targets"
    assert_exec "${APP}/.heroku/cpp/install/bin/greeter"
    # run from a clean environment like a dyno: libgreet.so must be found through LD_LIBRARY_PATH
    assert_contains "$(env -u LD_LIBRARY_PATH bash -c "cd '${APP}'; HOME='${APP}'; for f in .profile.d/*.sh; do source \$f; done; greeter")" "hello from libgreet.so"
}

# ------------------------------------------------------------------------------------ stub tests
_stub_cmake_env() {
    kind stub "cmake is a recording stub; verifies command construction and buildpack flow only"
    hide_tools ninja            # a host Ninja would change the generator; tests opt in explicitly
    use_mock cmake
    export MOCK_CMAKE_LOG="${T}/cmake.log"; : >"${MOCK_CMAKE_LOG}"
}

test_cmake_stub_default_arguments() {
    _stub_cmake_env
    fixture cmake_nostd
    compile_ok
    local calls
    calls="$(<"${MOCK_CMAKE_LOG}")"
    assert_contains "${calls}" "-G Unix Makefiles"
    assert_contains "${calls}" "-DCMAKE_BUILD_TYPE=Release"
    assert_contains "${calls}" "-DCMAKE_C_COMPILER=gcc"
    assert_contains "${calls}" "-DCMAKE_CXX_COMPILER=g++"
    assert_contains "${calls}" "-DCMAKE_CXX_STANDARD=20"           # project is silent -> default
    assert_contains "${calls}" "-DCMAKE_CXX_STANDARD_REQUIRED=ON"
    assert_contains "${calls}" "-DBUILD_TESTING=OFF"
    assert_contains "${calls}" "-DCMAKE_INSTALL_PREFIX=${APPROOT}/.heroku/cpp/install"
    local jobs; jobs="$(nproc 2>/dev/null || echo 1)"; ((jobs > 4)) && jobs=4
    assert_contains "${calls}" "--build ${APP}/build --parallel ${jobs}"
    assert_not_contains "${calls}" "--install"                    # no install() rules in the project
    assert_exec "${APP}/build/nostd"
    assert_no_file "${APP}/build/CMakeFiles"                      # pruned
    assert_log_has "default 'worker' process runs 'nostd'"
}

test_cmake_stub_project_standard_is_not_overridden() {
    _stub_cmake_env
    fixture cmake_hello      # sets CMAKE_CXX_STANDARD 20 itself
    compile_ok
    assert_not_contains "$(<"${MOCK_CMAKE_LOG}")" "-DCMAKE_CXX_STANDARD="
    assert_log_has "C++20 (project)"
}

test_cmake_stub_cpp17_project() {
    _stub_cmake_env
    fixture cmake_nostd
    sed -i 's/project(nostd CXX)/project(nostd CXX)\nset(CMAKE_CXX_STANDARD 17)/' "${APP}/CMakeLists.txt"
    compile_ok
    assert_log_has "C++17 (project)"
    assert_not_contains "$(<"${MOCK_CMAKE_LOG}")" "-DCMAKE_CXX_STANDARD="
}

test_cmake_stub_config_standard_17() {
    _stub_cmake_env
    fixture cmake_nostd
    set_cfg CPP_STANDARD 17
    compile_ok
    assert_contains "$(<"${MOCK_CMAKE_LOG}")" "-DCMAKE_CXX_STANDARD=17"
}

test_cmake_stub_extra_args_targets_and_tests() {
    _stub_cmake_env
    fixture cmake_nostd
    set_cfg CPP_CMAKE_ARGS "-DFOO=bar -DUSE_X=ON"
    set_cfg CPP_CMAKE_TARGETS "nostd other"
    set_cfg CPP_BUILD_TESTS 1
    set_cfg CPP_BUILD_TYPE RelWithDebInfo
    set_cfg CPP_JOBS 4
    compile_ok
    local calls
    calls="$(<"${MOCK_CMAKE_LOG}")"
    assert_contains "${calls}" "-DFOO=bar -DUSE_X=ON"
    assert_contains "${calls}" "--target nostd --target other"
    assert_contains "${calls}" "--parallel 4"
    assert_contains "${calls}" "-DCMAKE_BUILD_TYPE=RelWithDebInfo"
    assert_not_contains "${calls}" "-DBUILD_TESTING=OFF"
}

test_cmake_stub_semicolon_in_args_is_data_not_a_command() {
    _stub_cmake_env
    fixture cmake_nostd
    set_cfg CPP_CMAKE_ARGS "-DX=a;touch ${T}/PWNED2"
    compile_ok
    assert_no_file "${T}/PWNED2"
    assert_contains "$(<"${MOCK_CMAKE_LOG}")" "-DX=a;touch"
}

test_cmake_stub_install_runs_when_project_has_install_rules() {
    _stub_cmake_env
    fixture cmake_nostd
    echo 'install(TARGETS nostd RUNTIME DESTINATION bin)' >>"${APP}/CMakeLists.txt"
    compile_ok
    assert_contains "$(<"${MOCK_CMAKE_LOG}")" "--install ${APP}/build --prefix ${APPROOT}/.heroku/cpp/install"
}

test_cmake_stub_install_can_be_forced() {
    _stub_cmake_env
    fixture cmake_nostd
    set_cfg CPP_CMAKE_INSTALL 1
    compile_ok
    assert_contains "$(<"${MOCK_CMAKE_LOG}")" "--install"
}

test_cmake_stub_install_can_be_disabled() {
    _stub_cmake_env
    fixture cmake_nostd
    echo 'install(TARGETS nostd RUNTIME DESTINATION bin)' >>"${APP}/CMakeLists.txt"
    set_cfg CPP_CMAKE_INSTALL 0
    compile_ok
    assert_not_contains "$(<"${MOCK_CMAKE_LOG}")" "--install"
}

test_cmake_stub_prefers_ninja_when_present() {
    _stub_cmake_env
    printf '#!/bin/sh\nexit 0\n' >"${T}/mockbin/ninja"; chmod +x "${T}/mockbin/ninja"
    fixture cmake_nostd
    compile_ok
    assert_contains "$(<"${MOCK_CMAKE_LOG}")" "-G Ninja"
}

test_cmake_missing_tool_triggers_install_attempt_and_clear_error() {
    hide_tools cmake           # deterministic: pretend cmake is not installed, whatever the host has
    use_fake_archive          # the fake archive has no cmake package
    fixture cmake_nostd
    compile_fails
    assert_log_has "System packages needed: cmake"
    assert_log_has "Could not resolve the apt packages: cmake"
}

test_cmake_requested_without_cmakelists_is_explained() {
    _stub_cmake_env
    fixture make_hello
    set_cfg CPP_BUILD_SYSTEM cmake
    compile_fails
    assert_log_has "No CMakeLists.txt found"
}
