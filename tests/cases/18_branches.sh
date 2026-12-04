# Regression tests for behaviours that the coverage run showed were never exercised: configuration validation,
# build-system and toolchain edge cases, the FFmpeg verification messages, executable selection, apt edge cases, cache
# invalidation, and the error trap. Each test names the behaviour it protects. Real GCC and real files throughout;
# the only mocks are apt/curl/cmake where a test says so.

TRIPLET_T="x86_64-linux-gnu"
_bad() {   # _bad KEY VALUE EXPECTED-SUBSTRING
    fixture make_hello
    set_cfg "${1}" "${2}"
    compile_fails
    assert_log_has "Error: Invalid configuration."
    assert_log_has "${3}"
}

# ---------------------------------------------------------------------------------------------- configuration

test_config_rejects_values_longer_than_1000_characters() { _bad CPP_MAKE_ARGS "$(printf 'a%.0s' {1..1001})" "is too long (maximum 1000 characters)"; }
test_config_rejects_a_malformed_dependency_list() { _bad CPP_DEPS "OpenSSL,zlib" "must be 'auto', 'none' or a comma-separated list"; }
test_config_rejects_more_than_forty_apt_packages() {
    local pkgs; pkgs="$(printf 'pkg%d,' {1..41})"
    _bad CPP_APT_PACKAGES "${pkgs%,}" "lists 41 packages; the maximum is 40"
}
test_config_rejects_lowercase_build_env_var_names() { _bad CPP_BUILD_ENV_VARS "my_token" "must list upper-case variable names"; }
test_config_rejects_an_unknown_cmake_generator() { _bad CPP_GENERATOR bogus "CPP_GENERATOR must be one of: auto ninja make"; }

test_config_accepts_the_make_generator_for_a_non_cmake_project() {
    fixture make_hello
    set_cfg CPP_GENERATOR make
    compile_ok
}

test_config_extra_cxxflags_reach_the_compiler_and_shell_syntax_is_refused() {
    printf '#include <iostream>\nint main(){ std::cout << "flag=" << AUDIT_FLAG << "\\n"; }\n' >"${APP}/main.cpp"
    set_cfg CPP_EXTRA_CXXFLAGS "-DAUDIT_FLAG=7"
    compile_ok
    assert_eq "$("${APP}/build/app")" "flag=7"
    rm -rf "${APP}/.heroku" "${APP}/build"
    set_cfg CPP_EXTRA_CXXFLAGS '-DX=$(id)'
    compile_fails
    assert_log_has "may only contain letters, digits"
}

test_config_relative_path_helper_accepts_dot_and_refuses_escapes() {
    load_libs
    local rc=0
    config::_relative_path K "." || rc=$?;           assert_eq "${rc}" "0"
    config::_relative_path K "vendor/ntgcalls" || rc=$?; assert_eq "${rc}" "0"
    rc=0; config::_relative_path K "../x" || rc=$?;  assert_eq "${rc}" "1"
    assert_contains "${CONFIG_ERROR}" "no '..'"
    rc=0; config::_relative_path K "/abs" || rc=$?;  assert_eq "${rc}" "1"
}

test_config_validate_refuses_an_unknown_key_defensively() {
    load_libs
    local rc=0
    config::validate NOT_A_REAL_KEY value || rc=$?
    assert_eq "${rc}" "1"
    assert_contains "${CONFIG_ERROR}" "is not a recognised setting"
}

# ---------------------------------------------------------------------------------------------- build systems

test_build_meson_requested_by_configuration_gets_a_clear_error() {
    fixture make_hello
    set_cfg CPP_BUILD_SYSTEM meson
    compile_fails
    assert_log_has "which this buildpack does not support"
}

test_build_make_requested_without_a_makefile_is_an_error() {
    fixture direct_hello
    set_cfg CPP_BUILD_SYSTEM make
    compile_fails
    assert_log_has "No Makefile found"
}

test_build_direct_requested_without_sources_is_an_error() {
    fixture empty_app
    set_cfg CPP_BUILD_SYSTEM direct
    compile_fails
    assert_log_has "No C++ source files found for direct compilation"
}

test_build_type_selects_the_matching_optimisation_and_debug_flags() {
    kind real "a logging wrapper around the real g++ records the arguments the buildpack passes"
    local real_cxx; real_cxx="$(command -v g++)"
    mkdir -p "${T}/wrap"
    printf '#!/bin/sh\necho "$@" >>"%s"\nexec %s "$@"\n' "${T}/cxx.log" "${real_cxx}" >"${T}/wrap/g++"
    chmod +x "${T}/wrap/g++"
    export PATH="${T}/wrap:${PATH}"
    printf 'int main(){}\n' >"${APP}/main.cpp"
    local type flags
    for type in Debug RelWithDebInfo MinSizeRel; do
        case "${type}" in Debug) flags="-O0 -g" ;; RelWithDebInfo) flags="-O2 -g" ;; MinSizeRel) flags="-Os" ;; esac
        rm -rf "${APP}/.heroku" "${APP}/build"; : >"${T}/cxx.log"
        set_cfg CPP_BUILD_TYPE "${type}"
        compile_ok
        grep -q -- "main.cpp.*${flags}\|${flags}.*main.cpp" "${T}/cxx.log" || fail "${type}: expected '${flags}' in the compile line: $(cat "${T}/cxx.log")"
    done
}

test_project_std_aliases_are_understood() {
    local alias expected
    for alias in "2a:20" "2b:23" "1z:17"; do
        rm -rf "${APP}" "${CACHE}"; mkdir -p "${APP}" "${CACHE}"
        fixture make_std20
        sed -i "s/c++20/c++${alias%%:*}/g" "${APP}/Makefile"
        compile_ok
        assert_log_has "C++${alias##*:} (project)"
    done
}

test_reproducible_builds_take_the_timestamp_from_the_last_git_commit() {
    kind real "real git and real GCC (__DATE__/__TIME__ honour SOURCE_DATE_EPOCH)"
    command -v git >/dev/null 2>&1 || skip "git is not installed"
    printf '#include <iostream>\nint main(){ std::cout << __DATE__ << " " << __TIME__ << "\\n"; }\n' >"${APP}/main.cpp"
    git -C "${APP}" init -q
    git -C "${APP}" add main.cpp
    GIT_AUTHOR_DATE="2001-02-03T04:05:06+00:00" GIT_COMMITTER_DATE="2001-02-03T04:05:06+00:00" \
        git -C "${APP}" -c user.name=t -c user.email=t@example.invalid commit -q -m c
    unset SOURCE_DATE_EPOCH
    compile_ok
    assert_eq "$("${APP}/build/app")" "Feb  3 2001 04:05:06"
    # negative control: with reproducibility off the embedded date is the build time, not the commit time
    rm -rf "${APP}/.heroku" "${APP}/build"
    set_cfg CPP_REPRODUCIBLE 0
    compile_ok
    assert_not_contains "$("${APP}/build/app")" "2001"
}

test_a_missing_compiler_is_reported_before_any_work() {
    fixture make_hello
    hide_tools gcc g++
    compile_fails
    assert_log_has "The C++ compiler 'gcc' was not found"
}

test_toolchain_minimum_compiler_versions_per_standard() {
    load_libs
    assert_eq "$(toolchain::_min_major_for_std gcc 17)" "8"
    assert_eq "$(toolchain::_min_major_for_std gcc 20)" "10"
    assert_eq "$(toolchain::_min_major_for_std gcc 23)" "11"
    assert_eq "$(toolchain::_min_major_for_std clang 17)" "6"
    assert_eq "$(toolchain::_min_major_for_std clang 20)" "10"
    assert_eq "$(toolchain::_min_major_for_std clang 23)" "14"
    assert_eq "$(toolchain::_min_major_for_std tcc 20)" "0"
}

test_toolchain_names_the_apt_packages_for_missing_build_tools() {
    load_libs
    hide_tools cmake ninja make clang++
    assert_eq "$(toolchain::missing_packages cmake gcc ninja | tr '\n' ' ')" "cmake ninja-build "
    assert_eq "$(toolchain::missing_packages make gcc auto | tr '\n' ' ')" "make "
    assert_eq "$(toolchain::missing_packages direct clang auto | tr '\n' ' ')" "clang "
    assert_eq "$(toolchain::missing_packages direct gcc auto)" ""
}

test_cmake_generator_setting_maps_to_the_cmake_generator_name() {
    kind real "real mapping function; cmake itself is not needed"
    load_libs
    config::load "${APP}" "${ENVD}"
    CPP_CONFIG[CPP_GENERATOR]=ninja; assert_eq "$(build::cmake_generator)" "Ninja"
    CPP_CONFIG[CPP_GENERATOR]=make;  assert_eq "$(build::cmake_generator)" "Unix Makefiles"
    CPP_CONFIG[CPP_GENERATOR]=auto
    hide_tools ninja;                 assert_eq "$(build::cmake_generator)" "Unix Makefiles"
}

# ---------------------------------------------------------------------------------------------- dependencies, apt, cache

test_boost_components_setting_alone_selects_boost_and_its_packages() {
    use_fake_archive
    fixture make_hello
    set_cfg CPP_DEPS none
    set_cfg CPP_BOOST_COMPONENTS system
    compile_ok
    assert_log_has "System packages needed: libboost-dev libboost-system-dev"
}

test_apt_packages_the_stack_already_has_are_not_downloaded() {
    use_fake_archive
    fixture make_hello
    set_cfg CPP_APT_PACKAGES libfakeinstalled
    compile_ok
    assert_log_has "All requested packages are already part of the stack image"
    ! grep -q " download " "${MOCK_APT_LOG}" || fail "apt-get download was called for a package the stack already has"
}

test_apt_download_that_yields_too_few_files_fails_clearly() {
    use_fake_archive
    export MOCK_APT_DOWNLOAD_SKIP="libfakepulse0"
    fixture make_hello
    set_cfg CPP_APT_PACKAGES libfakepulse0
    compile_fails
    assert_log_has "Expected 1 downloaded package(s) but found 0"
    assert_contains "$("${BP}/bin/report" "${APP}" "${CACHE}" "${ENVD}")" "apt::download-incomplete"
}

test_multiarch_triplet_follows_the_machine_architecture() {
    load_libs
    mkdir -p "${T}/shim"
    printf '#!/bin/sh\necho arm64\n' >"${T}/shim/dpkg"; chmod +x "${T}/shim/dpkg"
    assert_eq "$(PATH="${T}/shim:${PATH}" apt::multiarch_triplet)" "aarch64-linux-gnu"
    printf '#!/bin/sh\necho amd64\n' >"${T}/shim/dpkg"
    assert_eq "$(PATH="${T}/shim:${PATH}" apt::multiarch_triplet)" "x86_64-linux-gnu"
}

test_cache_is_discarded_when_the_buildpack_major_version_changes() {
    use_fake_archive
    fixture make_hello
    set_cfg CPP_DEPS zlib
    compile_ok
    sed -i 's/^buildpack=.*/buildpack=0.9.0/' "${CACHE}/cpp/apt/meta"
    rm -rf "${APP}/.heroku" "${APP}/.profile.d"
    compile_ok
    assert_log_has "Discarding cache since"
    assert_log_has "The buildpack major version has changed from 0.9.0 to"
    assert_log_lacks "Restoring cached system packages"
}

test_detect_reports_the_build_system() {
    fixture make_hello
    assert_eq "$("${BP}/bin/detect" "${APP}")" "C++ (Make)"
    rm -rf "${APP}"; mkdir -p "${APP}"; fixture cmake_hello
    assert_eq "$("${BP}/bin/detect" "${APP}")" "C++ (CMake)"
    rm -rf "${APP}"; mkdir -p "${APP}"; fixture non_cpp
    local rc=0
    "${BP}/bin/detect" "${APP}" >/dev/null 2>&1 || rc=$?
    [[ "${rc}" != "0" ]] || fail "a non-C++ project must not be detected"
}

# ---------------------------------------------------------------------------------------------- runtime helpers

test_lib_dirs_outside_the_build_or_with_odd_characters_are_not_registered() {
    load_libs
    mkdir -p "${CPP_REAL_DIR}" "${APP}/good" "${APP}/odd dir"
    runtime::register_lib_dir "${T}/somewhere-else"
    runtime::register_lib_dir "${APP}/odd dir" >"${T}/warn.out" 2>&1
    runtime::register_lib_dir "${APP}/good"
    assert_contains "$(<"${T}/warn.out")" "unusual characters in the path"
    assert_eq "$(cat "$(runtime::libdirs_file)")" "good"
}

test_two_executables_with_one_name_warn_and_only_the_first_is_exposed() {
    load_libs
    mkdir -p "${APP}/a" "${APP}/b" "${CPP_REAL_DIR}"
    printf '#!/bin/sh\n' >"${APP}/a/tool"; printf '#!/bin/sh\n' >"${APP}/b/tool"; chmod +x "${APP}/a/tool" "${APP}/b/tool"
    DISCOVERED_EXECUTABLES=("${APP}/a/tool" "${APP}/b/tool")
    runtime::link_executables >"${T}/warn.out" 2>&1
    assert_contains "$(<"${T}/warn.out")" "Two executables are named 'tool'"
    assert_eq "$(readlink "${CPP_REAL_DIR}/bin/tool")" "../../../a/tool"
}

test_default_executable_prefers_the_cmake_project_name_then_drops_test_programs() {
    load_libs
    config::load "${APP}" "${ENVD}"
    mkdir -p "${APP}/build"
    printf 'cmake_minimum_required(VERSION 3.20)\nproject(MyTool CXX)\n' >"${APP}/CMakeLists.txt"
    local n; for n in other mytool unit_tests; do printf '#!/bin/sh\n' >"${APP}/build/${n}"; chmod +x "${APP}/build/${n}"; done
    DISCOVERED_EXECUTABLES=("${APP}/build/other" "${APP}/build/mytool" "${APP}/build/unit_tests")
    runtime::select_default_executable "${APP}"
    assert_eq "${DEFAULT_EXECUTABLE_NAME}" "mytool"
    # without a project name two plain programs remain after the test program is dropped: no automatic choice
    rm -f "${APP}/CMakeLists.txt"
    runtime::select_default_executable "${APP}" >"${T}/warn.out" 2>&1
    assert_eq "${DEFAULT_EXECUTABLE_NAME}" ""
    assert_contains "$(<"${T}/warn.out")" "none could be chosen automatically"
}

test_procfile_process_types_with_unusual_names_get_a_warning() {
    fixture direct_hello
    printf 'Worker: build/app\n' >"${APP}/Procfile"
    compile_ok
    assert_log_has "Procfile process type 'Worker' should be lower-case"
}

# ---------------------------------------------------------------------------------------------- FFmpeg verification messages

_media_unit() {   # sets up globals for runtime::_verify_media_tool / verify_ffmpeg unit tests
    load_libs
    config::load "${APP}" "${ENVD}"
    mkdir -p "${CPP_REAL_DIR}" "${T}/bin"
}

test_a_static_ffmpeg_outside_the_slug_is_accepted_with_a_warning() {
    kind real "real static ELF named ffmpeg on PATH, real launch"
    _media_unit
    printf '#include <cstdio>\nint main(){ std::puts("ffmpeg version static-9.9"); }\n' >"${T}/s.cpp"
    g++ -static -o "${T}/bin/ffmpeg" "${T}/s.cpp"
    SELECTED_DEPS=(ffmpeg-cli)
    PATH="${T}/bin:${PATH}" runtime::verify_ffmpeg >"${T}/v.out" 2>&1
    local out; out="$(<"${T}/v.out")"
    assert_contains "${out}" "Verifying FFmpeg runtime libraries"
    assert_contains "${out}" "ffmpeg: statically linked, no shared libraries to resolve"
    assert_contains "${out}" "belongs to the build image and NOT to your slug"
    assert_contains "${out}" "ffmpeg: launches (ffmpeg version static-9.9"
}

test_an_ffmpeg_that_is_not_an_elf_file_is_reported_but_not_fatal() {
    _media_unit
    printf '#!/bin/sh\necho "ffmpeg wrapper"\n' >"${T}/bin/ffmpeg"; chmod +x "${T}/bin/ffmpeg"
    runtime::_verify_media_tool ffmpeg "${T}/bin/ffmpeg" "" >"${T}/v.out" 2>&1
    assert_contains "$(<"${T}/v.out")" "is not an ELF executable (not-elf); its libraries cannot be checked"
}

_ffmpeg_needing() {   # <missing-soname> : an ffmpeg-like program whose library has been deleted
    local soname="${1}"
    mkdir -p "${T}/stub"
    echo 'int stub_fn(void){ return 1; }' >"${T}/stub.c"
    gcc -shared -fPIC -Wl,-soname,"${soname}" -o "${T}/stub/${soname}" "${T}/stub.c"
    printf 'int stub_fn(void);\n#include <stdio.h>\nint main(void){ printf("ffmpeg version x %%d\\n", stub_fn()); return 0; }\n' >"${T}/p.c"
    gcc -o "${T}/bin/ffmpeg" "${T}/p.c" -L"${T}/stub" -l:"${soname}"
    rm -f "${T}/stub/${soname}"
}

test_missing_pulseaudio_library_error_explains_libpulsecommon() {
    kind real "real ELF whose library is deleted; the failure message and hint are the real ones"
    _media_unit
    _ffmpeg_needing "libpulsefake-99.so"
    CPP_CONFIG[CPP_STRICT_DEPS]=1
    local rc=0
    ( runtime::_verify_media_tool ffmpeg "${T}/bin/ffmpeg" "" ) >"${T}/v.out" 2>&1 || rc=$?
    [[ "${rc}" != "0" ]] || fail "a strict build must fail"
    assert_contains "$(<"${T}/v.out")" "Unresolved libraries: libpulsefake-99.so"
    assert_contains "$(<"${T}/v.out")" "belongs to the libpulse0 package"
}

test_missing_blas_library_error_explains_update_alternatives() {
    kind real "real ELF whose library is deleted"
    _media_unit
    _ffmpeg_needing "libblasfake.so.9"
    CPP_CONFIG[CPP_STRICT_DEPS]=1
    local rc=0
    ( runtime::_verify_media_tool ffmpeg "${T}/bin/ffmpeg" "" ) >"${T}/v.out" 2>&1 || rc=$?
    [[ "${rc}" != "0" ]] || fail "a strict build must fail"
    assert_contains "$(<"${T}/v.out")" "provided through update-alternatives"
}

test_with_strict_deps_off_a_broken_ffmpeg_only_warns_and_says_so() {
    kind real "real ELF whose library is deleted"
    _media_unit
    _ffmpeg_needing "libpulsefake-98.so"
    CPP_CONFIG[CPP_STRICT_DEPS]=0
    runtime::_verify_media_tool ffmpeg "${T}/bin/ffmpeg" "" >"${T}/v.out" 2>&1
    assert_contains "$(<"${T}/v.out")" "continuing because CPP_STRICT_DEPS=0"
}

# ---------------------------------------------------------------------------------------------- error trap

test_unhandled_errors_print_one_stack_trace_and_record_the_reason() {
    load_libs
    cat >"${T}/trap.sh" <<'EOF'
for f in output build_data utils checks config project apt deps toolchain build runtime cache hooks; do source "${BUILDPACK_DIR}/lib/${f}.sh"; done
build_data::setup
set -Eeuo pipefail
utils::install_traps
inner_failure() { false; }
outer_caller() { inner_failure; }
outer_caller
echo not-reached
EOF
    local out rc=0
    out="$(bash "${T}/trap.sh" 2>&1)" || rc=$?
    [[ "${rc}" != "0" ]] || fail "the shell should have exited with an error"
    assert_contains "${out}" "Internal Error: An unhandled buildpack error occurred."
    assert_contains "${out}" "inner_failure @"
    assert_contains "${out}" "outer_caller @"      # the stack trace shows the whole call chain
    assert_eq "$(grep -c 'Internal Error:' <<<"${out}")" "1" "the trap must report a failure only once"
    assert_not_contains "${out}" "not-reached"
    assert_eq "$(build_data::get failure_reason)" "internal-error::unhandled"
}

test_a_missing_required_tool_is_reported_with_its_hint_and_recorded() {
    load_libs
    local out rc=0
    out="$( (checks::command_present definitely-not-a-tool "Install it with apt.") 2>&1 )" || rc=$?
    assert_eq "${rc}" "1"
    assert_contains "${out}" "Required tool 'definitely-not-a-tool' was not found on the build image."
    assert_contains "${out}" "Install it with apt."
    assert_eq "$(build_data::get failure_reason)" "checks::missing-tool"
    rc=0; checks::command_present bash "unused" || rc=$?
    assert_eq "${rc}" "0"
}
