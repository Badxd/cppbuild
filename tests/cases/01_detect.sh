# Buildpack detection (bin/detect)

test_detect_cmake_project() {
    fixture cmake_hello
    detect
    assert_rc 0
    assert_contains "${DETECT_OUT}" "C++ (CMake)"
}

test_detect_makefile_cpp_project() {
    fixture make_hello
    detect
    assert_rc 0
    assert_contains "${DETECT_OUT}" "C++ (Make)"
}

test_detect_plain_cpp_sources() {
    fixture direct_hello
    detect
    assert_rc 0
    assert_contains "${DETECT_OUT}" "C++"
}

test_detect_nested_sources_within_depth_limit() {
    mkdir -p "${APP}/src/net"
    echo 'int main(){}' >"${APP}/src/net/main.cpp"   # 3 path components: found
    detect
    assert_rc 0
}

test_detect_sources_deeper_than_limit_need_a_build_file() {
    mkdir -p "${APP}/a/b/c"
    echo 'int main(){}' >"${APP}/a/b/c/main.cpp"      # 4 path components: not scanned
    detect
    assert_rc 1
}

test_detect_meson_is_detected_so_compile_can_explain() {
    fixture meson_only
    detect
    assert_rc 0
    assert_contains "${DETECT_OUT}" "Meson"
}

test_detect_rejects_empty_app_with_diagnostics() {
    fixture empty_app
    detect
    assert_rc 1
    local err
    err="$(<"${T}/detect.err.plain")"
    assert_contains "${err}" "couldn't find any supported C++ project files"
    assert_contains "${err}" "CMakeLists.txt"
    assert_contains "${err}" "README.md"    # lists what the root directory contains
}

test_detect_rejects_non_cpp_project_even_with_makefile() {
    fixture non_cpp
    detect
    assert_rc 1
}

test_detect_ignores_vendored_sources() {
    mkdir -p "${APP}/third_party/lib" "${APP}/vendor"
    echo 'int f(){return 1;}' >"${APP}/third_party/lib/x.cpp"
    echo 'int g(){return 1;}' >"${APP}/vendor/y.cpp"
    detect
    assert_rc 1
}

test_detect_makefile_with_cxx_variable_but_no_sources() {
    printf 'CXX=g++\nall:\n\t$(CXX) --version\n' >"${APP}/Makefile"
    detect
    assert_rc 0
}
