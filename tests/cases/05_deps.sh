# Dependency detection, selection and installation (offline fake apt archive)

# Makefile app that uses zlib through pkg-config.
_zlib_app() {
    cat >"${APP}/main.cpp" <<'EOF'
#include <iostream>
#include <zlib.h>
int main() { std::cout << "zlib=" << zlibVersion() << " bound=" << compressBound(1000) << "\n"; }
EOF
    cat >"${APP}/Makefile" <<'EOF'
CXX ?= g++
CXXFLAGS += $(shell pkg-config --cflags zlib)
app: main.cpp
	$(CXX) $(CXXFLAGS) main.cpp -o app $(shell pkg-config --libs zlib)
EOF
}

_overlay() { echo "${APP}/.heroku/cpp/apt/root"; }

# ----------------------------------------------------------------------------- detection (unit)
test_deps_auto_detection_from_cmake_find_package() {
    fixture cppgram_like
    load_libs
    local deps
    deps="$(project::detect_deps "${APP}" | tr '\n' ' ')"
    for d in openssl zlib sqlite3 curl boost nlohmann-json; do
        assert_contains "${deps}" "${d}" "detected dependencies"
    done
    assert_not_contains "${deps}" "mongoc"
    assert_not_contains "${deps}" "ffmpeg"
    assert_not_contains "${deps}" "ntgcalls"
    assert_eq "$(project::detect_boost_components "${APP}")" "system" "boost components"
}

test_deps_auto_detection_from_includes_and_link_flags() {
    cat >"${APP}/a.cpp" <<'EOF'
#include <mongoc/mongoc.h>
#include <libavcodec/avcodec.h>
#include <curl/curl.h>
EOF
    printf 'LDLIBS=-lsqlite3 -lz\n' >"${APP}/Makefile"
    load_libs
    local deps
    deps="$(project::detect_deps "${APP}" | tr '\n' ' ')"
    for d in mongoc ffmpeg curl sqlite3 zlib; do assert_contains "${deps}" "${d}"; done
    assert_not_contains "${deps}" "openssl"
}

test_deps_detects_ntgcalls_reference() {
    echo '#include <ntgcalls.h>' >"${APP}/a.cpp"
    load_libs
    assert_contains "$(project::detect_deps "${APP}")" "ntgcalls"
}

test_deps_registry_maps_to_ubuntu_packages() {
    load_libs
    assert_eq "$(deps::apt_packages openssl)" "libssl-dev"
    assert_eq "$(deps::apt_packages zlib)" "zlib1g-dev"
    assert_eq "$(deps::apt_packages sqlite3)" "libsqlite3-dev"
    assert_eq "$(deps::apt_packages curl)" "libcurl4-openssl-dev"
    assert_eq "$(deps::apt_packages boost)" "libboost-dev"
    assert_eq "$(deps::apt_packages nlohmann-json)" "nlohmann-json3-dev"
    assert_eq "$(deps::apt_packages mongoc)" "libmongoc-dev libbson-dev"
    assert_contains "$(deps::apt_packages ffmpeg)" "libavcodec-dev"
    assert_eq "$(deps::apt_packages ffmpeg-cli)" "ffmpeg"
    assert_eq "$(deps::apt_packages ntgcalls)" "" "libntgcalls is never an apt package"
}

test_deps_presence_check_uses_pkg_config_and_headers() {
    mkdir -p "${T}/pc" "${T}/inc/nlohmann"
    printf 'Name: zlib\nDescription: x\nVersion: 1\n' >"${T}/pc/zlib.pc"
    touch "${T}/inc/nlohmann/json.hpp"
    export PKG_CONFIG_LIBDIR="${T}/pc" CPP_SYSTEM_INCLUDE_DIRS="${T}/inc"
    load_libs
    deps::is_present zlib || fail "zlib should be present (pkg-config module exists)"
    ! deps::is_present openssl || fail "openssl should be missing"
    deps::is_present nlohmann-json || fail "nlohmann-json should be present (header found)"
    ! deps::is_present boost || fail "boost should be missing"
}

# ------------------------------------------------------------------ "do not install blindly"
test_deps_nothing_installed_for_app_without_dependencies() {
    use_fake_archive
    fixture make_hello
    compile_ok
    assert_log_has "No additional system packages needed"
    [[ ! -s "${MOCK_APT_LOG}" ]] || fail "apt must not be invoked: $(cat "${MOCK_APT_LOG}")"
}

test_deps_none_disables_detection() {
    use_fake_archive
    _zlib_app
    set_cfg CPP_DEPS none
    compile_fails                                    # no zlib => link/compile error, but no apt call
    [[ ! -s "${MOCK_APT_LOG}" ]] || fail "apt must not be invoked"
}

test_deps_present_on_stack_are_not_installed() {
    use_fake_archive
    mkdir -p "${T}/syspc"
    printf 'Name: zlib\nDescription: x\nVersion: 1\n' >"${T}/syspc/zlib.pc"
    export PKG_CONFIG_LIBDIR="${T}/syspc"
    fixture make_hello
    set_cfg CPP_DEPS zlib
    compile_ok
    assert_log_has "No additional system packages needed"
    [[ ! -s "${MOCK_APT_LOG}" ]] || fail "apt must not be invoked"
}

# ---------------------------------------------------------- installation pipeline (mock archive)
test_deps_auto_installs_only_missing_dependency_and_links() {
    kind mock "fake zlib package from a mock apt archive; proves the install/relocate/link pipeline"
    use_fake_archive
    _zlib_app
    compile_ok
    assert_log_has "selected: zlib"
    assert_log_has "System packages needed: zlib1g-dev"
    assert_log_has "zlib: found"
    assert_contains "$("${APP}/app")" "zlib=fake-zlib-9.9.9"
    # apt flow: update, simulate, download -- never a real install and never unauthenticated
    local aptlog
    aptlog="$(<"${MOCK_APT_LOG}")"
    assert_contains "${aptlog}" " update"
    assert_contains "${aptlog}" " -s install zlib1g-dev"
    assert_contains "${aptlog}" " download "
    assert_not_contains "${aptlog}" "allow-unauthenticated"
    assert_not_contains "${aptlog}" "allow-insecure"
}

test_deps_overlay_relocates_pkgconfig_and_prunes_docs() {
    use_fake_archive
    _zlib_app
    compile_ok
    local pc="$(_overlay)/usr/lib/x86_64-linux-gnu/pkgconfig/zlib.pc"
    assert_file "${pc}"
    assert_file_has "${pc}" "prefix=${APPROOT}/.heroku/cpp/apt/root/usr"
    assert_no_file "$(_overlay)/usr/share/doc"                        # documentation pruned
    assert_file "$(_overlay)/usr/share/fakeruntime/marker"            # dependency closure installed
}

test_deps_core_system_packages_are_never_overlaid() {
    use_fake_archive
    _zlib_app
    compile_ok
    assert_log_has "Not overlaying core system package 'libc6'"
    ! grep -q '^libc6=' "${APP}/.heroku/cpp/apt/manifest" || fail "libc6 must not be in the overlay manifest"
    assert_file_has "${APP}/.heroku/cpp/apt/manifest" "zlib1g-dev=1:1.3.dfsg-3.1ubuntu2.3"
    assert_log_has "Resolved packages (copy into cpp-apt.lock"
}

test_deps_runtime_path_includes_overlay() {
    use_fake_archive
    _zlib_app
    compile_ok
    local profile
    profile="$(<"${APP}/.profile.d/cpp.sh")"
    assert_contains "${profile}" 'apt/root/usr/lib/x86_64-linux-gnu'
    assert_contains "$(<"${BP}/export")" "${APPROOT}/.heroku/cpp/apt/root"
}

test_deps_explicit_apt_packages_are_installed() {
    use_fake_archive
    fixture make_hello
    set_cfg CPP_APT_PACKAGES "libtestextra-dev"
    compile_ok
    assert_file "$(_overlay)/usr/share/extra/file"
}

test_deps_unknown_apt_package_reports_resolution_error() {
    use_fake_archive
    fixture make_hello
    set_cfg CPP_APT_PACKAGES "no-such-package"
    compile_fails
    assert_log_has "Could not resolve the apt packages: no-such-package"
    assert_log_has "Unable to locate package no-such-package"
}

test_deps_apt_update_failure_is_reported() {
    use_fake_archive
    export MOCK_APT_FAIL=update
    fixture make_hello
    set_cfg CPP_APT_PACKAGES "libtestextra-dev"
    compile_fails
    assert_log_has "'apt-get update' failed"
}

test_deps_boost_components_map_to_packages() {
    use_fake_archive
    fixture make_hello
    set_cfg CPP_DEPS boost
    set_cfg CPP_BOOST_COMPONENTS system
    compile_ok
    assert_log_has "System packages needed: libboost-dev libboost-system-dev"
    assert_file "$(_overlay)/usr/lib/x86_64-linux-gnu/libboost_system.a"
}

test_deps_unknown_boost_component_warns() {
    use_fake_archive
    fixture make_hello
    set_cfg CPP_DEPS boost
    set_cfg CPP_BOOST_COMPONENTS frobnicate
    compile_ok
    assert_log_has "Boost component 'frobnicate' has no known Ubuntu package name"
}

test_deps_strict_mode_fails_when_dependency_still_missing() {
    load_libs
    config::load "${APP}" "${ENVD}"
    export PKG_CONFIG_LIBDIR="${T}/none" CPP_SYSTEM_INCLUDE_DIRS="${T}/none"
    SELECTED_DEPS=(zlib)
    SELECTED_BOOST_COMPONENTS=()
    local out rc=0
    out="$( (deps::verify) 2>&1)" || rc=$?
    assert_eq "${rc}" "1" "verify exit status"
    assert_contains "${out}" "Dependencies are still missing after installation: zlib"
    CPP_CONFIG[CPP_STRICT_DEPS]=0
    out="$( (deps::verify) 2>&1)" || fail "non-strict verify must not fail"
    assert_contains "${out}" "Continuing with missing dependencies"
}

# ------------------------------------------------------------------------- pinning (lockfile)
test_deps_lockfile_pins_versions_and_skips_resolution() {
    use_fake_archive
    _zlib_app
    printf '%s\n' "zlib1g-dev=1:1.3.dfsg-3.1ubuntu2.3" "libfakeruntime1=1.0-1" >"${APP}/cpp-apt.lock"
    compile_ok
    assert_log_has "Using pinned package versions from cpp-apt.lock"
    local aptlog
    aptlog="$(<"${MOCK_APT_LOG}")"
    assert_contains "${aptlog}" "download zlib1g-dev=1:1.3.dfsg-3.1ubuntu2.3 libfakeruntime1=1.0-1"
    assert_not_contains "${aptlog}" " -s install"
}

test_deps_lockfile_with_unavailable_version_fails_clearly() {
    use_fake_archive
    _zlib_app
    printf '%s\n' "zlib1g-dev=0.0-old" "libfakeruntime1=1.0-1" >"${APP}/cpp-apt.lock"
    compile_fails
    assert_log_has "Downloading packages failed"
    assert_log_has "pinned version may no longer be available"
}

test_deps_lockfile_must_cover_requested_packages() {
    use_fake_archive
    _zlib_app
    echo "libfakeruntime1=1.0-1" >"${APP}/cpp-apt.lock"
    compile_fails
    assert_log_has "'zlib1g-dev' is required but is not listed in cpp-apt.lock"
}

test_deps_lockfile_required_but_missing() {
    use_fake_archive
    _zlib_app
    set_cfg CPP_APT_LOCKFILE 1
    compile_fails
    assert_log_has "CPP_APT_LOCKFILE=1 but cpp-apt.lock was not found"
}

# ------------------------------------------------------------------------------- helper units
test_deps_dangling_dev_symlinks_are_repointed_to_system_libs() {
    load_libs
    local root="${T}/root" target
    mkdir -p "${root}/usr/lib/x86_64-linux-gnu"
    target="$(basename "$(readlink -f /usr/lib/x86_64-linux-gnu/libm.so.6)")"
    ln -s "libm.so.6" "${root}/usr/lib/x86_64-linux-gnu/libm-test.so"          # dangling inside the overlay
    [[ ! -e "${root}/usr/lib/x86_64-linux-gnu/libm-test.so" ]] || fail "precondition: link should dangle"
    apt::fix_dangling_symlinks "${root}"
    [[ -e "${root}/usr/lib/x86_64-linux-gnu/libm-test.so" ]] || fail "link should now resolve to the system library"
}

test_deps_clang_versioned_binaries_get_unversioned_names() {
    load_libs
    local root="${T}/root"
    mkdir -p "${root}/usr/bin"
    touch "${root}/usr/bin/clang-18"
    apt::link_compiler_names "${root}"
    [[ "$(readlink "${root}/usr/bin/clang")" == "clang-18" ]] || fail "clang symlink missing"
    [[ "$(readlink "${root}/usr/bin/clang++")" == "clang-18" ]] || fail "clang++ symlink missing"
}
