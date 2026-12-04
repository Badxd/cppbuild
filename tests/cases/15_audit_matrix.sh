# Production-readiness audit matrix: C++ standards 17/20/23 with the REAL GCC (23 is selected by the project itself:
# CPP_STANDARD intentionally accepts only auto|17|20, see tests/cases/02_config.sh) on this machine, and static versus
# dynamic linking, built through the buildpack. Every test compiles and runs real programs. Clang and CMake are NOT
# exercised here: they are not installed in the environment this suite was written in (see tests/cases/04_build_cmake.sh
# and 03_build_make.sh for the CMake / stubbed Clang tests, which skip or use shims when those tools are missing).
#
# The "negative control" tests prove that a passing test cannot be vacuous: the older standard must really reject newer
# code, and a dynamically linked program must really fail without the library path the buildpack generates.

_dyno_clean() { env -u LD_LIBRARY_PATH bash -c 'cd "$1"; shift; export HOME="$PWD"; for f in .profile.d/*.sh; do source "$f"; done; exec "$@"' _ "${APP}" "$@"; }

_cxx_sources() {   # <level>: a tiny program that needs at least that standard
    case "${1}" in
        17) cat >"${APP}/main.cpp" <<'EOF'
#include <iostream>
#include <optional>
int main() {
    std::optional<int> v = 17;
    auto [a, b] = std::pair{1, 2};
    std::cout << "level=17 v=" << *v << " sum=" << a + b << " cplusplus=" << __cplusplus << "\n";
}
EOF
        ;;
        20) cat >"${APP}/main.cpp" <<'EOF'
#include <concepts>
#include <iostream>
#include <span>
template <std::integral T> T twice(T x) { return x * 2; }
int main() {
    int data[] = {1, 2, 3};
    std::span<int> s{data};
    std::cout << "level=20 twice=" << twice(21) << " span=" << s.size() << " cplusplus=" << __cplusplus << "\n";
}
EOF
        ;;
        23) cat >"${APP}/main.cpp" <<'EOF'
#include <expected>
#include <iostream>
std::expected<int, int> half(int x) { return x % 2 == 0 ? std::expected<int, int>{x / 2} : std::unexpected(x); }
int main() {
    std::cout << "level=23 half=" << half(42).value() << " cplusplus=" << __cplusplus << "\n";
}
EOF
        ;;
    esac
}

# ---- standards ------------------------------------------------------------------------------------------------

test_standard_17_builds_cpp17_code_with_real_gcc() {
    kind real "real GCC, direct build"
    _cxx_sources 17
    set_cfg CPP_STANDARD 17
    compile_ok
    assert_log_has "C++17 (config)"
    assert_contains "$("${APP}/build/app")" "level=17 v=17 sum=3 cplusplus=201703"
}

test_standard_20_builds_cpp20_code_with_real_gcc() {
    kind real "real GCC, direct build"
    _cxx_sources 20
    set_cfg CPP_STANDARD 20
    compile_ok
    assert_log_has "C++20 (config)"
    assert_contains "$("${APP}/build/app")" "level=20 twice=42 span=3 cplusplus=202002"
}

test_standard_23_makefile_project_compiles_real_cpp23_features() {
    kind real "real GCC; C++23 is selected by the PROJECT (-std=c++23), which the buildpack detects and respects (13 defines __cplusplus as 202100, 14+ as 202302)"
    _cxx_sources 23
    printf 'CXX ?= g++\nall: app\napp: main.cpp\n\t$(CXX) $(CXXFLAGS) -std=c++23 $(CURDIR)/main.cpp -o app\n' >"${APP}/Makefile"
    compile_ok
    assert_log_has "C++23 (project)"
    local out
    out="$("${APP}/app")"
    assert_contains "${out}" "level=23 half=21"
    [[ "${out}" =~ cplusplus=(202100|202302) ]] || fail "unexpected __cplusplus for C++23: ${out}"
}

test_standard_23_requested_by_the_project_is_respected() {
    kind real "real GCC, Makefile project"
    fixture make_std20
    sed -i 's/c++20/c++23/g' "${APP}/Makefile"
    compile_ok
    assert_log_has "C++23 (project)"
    [[ "$("${APP}/app")" =~ cplusplus=(202100|202302) ]] || fail "the project's C++23 request was not honoured"
}

test_standard_23_is_deliberately_not_selectable_through_cpp_standard() {
    kind real "documents the public contract: CPP_STANDARD accepts auto|17|20; C++23 comes from the project's own build files"
    _cxx_sources 17
    set_cfg CPP_STANDARD 23
    compile_fails
    assert_log_has "CPP_STANDARD must be one of: auto 17 20"
}

test_negative_control_older_standards_reject_newer_code() {
    kind real "real GCC: each build is EXPECTED to fail to compile"
    _cxx_sources 20                       # needs <span>/concepts
    set_cfg CPP_STANDARD 17
    compile_fails
    assert_log_has "C++17 (config)"
    rm -rf "${APP}/.heroku"               # the buildpack (rightly) refuses to run over a previous build's .heroku/cpp
    _cxx_sources 23                       # needs <expected>
    set_cfg CPP_STANDARD 20
    compile_fails
    assert_log_has "C++20 (config)"
}

test_invalid_standards_are_rejected_with_a_clear_error() {
    kind real "config validation"
    _cxx_sources 17
    set_cfg CPP_STANDARD 26
    compile_fails
    assert_log_has "CPP_STANDARD"
}

# ---- static versus dynamic linking ---------------------------------------------------------------------------------

test_static_linking_builds_runs_and_is_classified_static() {
    kind real "real GCC + libstdc++/libc static archives, real readelf"
    printf '#include <iostream>\nint main(){ std::cout << "static-ok\\n"; }\n' >"${APP}/main.cpp"
    printf 'CXX ?= g++\nall: app\napp: main.cpp\n\t$(CXX) $(CXXFLAGS) -static $(CURDIR)/main.cpp -o app\n' >"${APP}/Makefile"
    compile_ok
    assert_log_lacks "could not be resolved"
    [[ "$(readelf -lW "${APP}/app" | grep -c INTERP)" == "0" ]] || fail "expected a statically linked program (it has an interpreter)"
    assert_eq "$(env -i "${APP}/app")" "static-ok"
    local out
    out="$(_dyno_clean cpp-check-libs "${APP}/app" 2>&1)"
    assert_contains "${out}" "linkage: static"
    assert_contains "${out}" "RESULT: no problems found"
}

_dynamic_project() {
    mkdir -p "${APP}/build"
    printf 'const char* greet() { return "dynamic-ok"; }\n' >"${APP}/greet.cpp"
    printf 'const char* greet();\n#include <iostream>\nint main(){ std::cout << greet() << "\\n"; }\n' >"${APP}/main.cpp"
    printf 'CXX ?= g++\nall: build/app\nbuild/libgreet.so: greet.cpp\n\t$(CXX) $(CXXFLAGS) -fPIC -shared $(CURDIR)/greet.cpp -o build/libgreet.so\nbuild/app: main.cpp build/libgreet.so\n\t$(CXX) $(CXXFLAGS) $(CURDIR)/main.cpp -Lbuild -lgreet -o build/app\n' >"${APP}/Makefile"
}

test_dynamic_linking_project_shared_library_is_found_through_the_generated_library_path() {
    kind real "real GCC, real shared library, real dynamic loader, clean dyno-like environment"
    _dynamic_project
    compile_ok
    assert_file "${APP}/build/libgreet.so"
    assert_contains "$(readelf -d "${APP}/build/app")" "libgreet.so"
    assert_file_has "${APP}/.profile.d/cpp.sh" '${HOME}/build'
    assert_eq "$(_dyno_clean "${APP}/build/app")" "dynamic-ok"
    # negative control: without the buildpack's library path the loader cannot find the program's own library
    local rc=0
    env -i "${APP}/build/app" >/dev/null 2>&1 || rc=$?
    [[ "${rc}" != "0" ]] || fail "negative control failed: the program started without LD_LIBRARY_PATH, so this test proves nothing"
    local out
    out="$(_dyno_clean cpp-check-libs "${APP}/build/app" 2>&1)"
    assert_contains "${out}" "linkage: dynamic"
    assert_contains "${out}" "libraries: all resolved"
}

# ---- tools that are not installed in every environment ---------------------------------------------------------------
# These tests REALLY run wherever the tool exists (the CI workflow installs both) and are reported as SKIPPED, never as
# passed, where it does not. Nothing here is simulated.

test_real_cmake_builds_cpp17_20_and_23_when_the_project_requests_them() {
    command -v cmake >/dev/null 2>&1 || skip "cmake is not installed in this environment (the CI workflow installs it)"
    local std out
    for std in 17 20 23; do
        rm -rf "${APP}" "${CACHE}"; mkdir -p "${APP}" "${CACHE}"
        fixture cmake_nostd
        printf 'cmake_minimum_required(VERSION 3.20)\nproject(nostd CXX)\nset(CMAKE_CXX_STANDARD %s)\nset(CMAKE_CXX_STANDARD_REQUIRED ON)\nadd_executable(nostd main.cpp)\n' "${std}" >"${APP}/CMakeLists.txt"
        compile_ok
        assert_log_has "C++${std} (project)"
        out="$("${APP}/build/nostd")"
        case "${std}" in
            17) [[ "${out}" == *cplusplus=201703* ]] || fail "C++17 build reported: ${out}" ;;
            20) [[ "${out}" == *cplusplus=202002* ]] || fail "C++20 build reported: ${out}" ;;
            23) [[ "${out}" =~ cplusplus=(202100|202302) ]] || fail "C++23 build reported: ${out}" ;;
        esac
    done
}

test_real_clang_builds_cpp17_20_and_23() {
    command -v clang++ >/dev/null 2>&1 || skip "clang++ is not installed in this environment (the CI workflow installs it)"
    local std out
    for std in 17 20 23; do
        rm -rf "${APP}" "${CACHE}"; mkdir -p "${APP}" "${CACHE}"
        _cxx_sources "${std}"
        set_cfg CPP_COMPILER clang
        if [[ "${std}" == "23" ]]; then      # C++23 is requested by the project, as CPP_STANDARD does not offer it
            printf 'CXX ?= clang++\nall: app\napp: main.cpp\n\t$(CXX) $(CXXFLAGS) -std=c++23 $(CURDIR)/main.cpp -o app\n' >"${APP}/Makefile"
            compile_ok
            out="$("${APP}/app")"
        else
            set_cfg CPP_STANDARD "${std}"
            compile_ok
            out="$("${APP}/build/app")"
        fi
        assert_log_has "Toolchain: clang"
        [[ "${out}" == *"level=${std}"* ]] || fail "clang C++${std} build reported: ${out}"
    done
}
