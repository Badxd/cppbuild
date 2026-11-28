# SONAME links created through update-alternatives (libblas.so.3, liblapack.so.3): the second FFmpeg runtime failure.
#
# Background: on Ubuntu 24.04 `ffmpeg` needs libblas.so.3 and liblapack.so.3 TRANSITIVELY
# (ffmpeg -> libavfilter9 -> libsphinxbase3t64 -> liblapack3 -> libblas3). Both packages ARE installed into the apt
# overlay, but they ship the real files in blas/ and lapack/ subdirectories and let their postinst create the
# loader-visible names with update-alternatives. `dpkg-deb -x` never runs postinst, so the names were missing.
#
# KIND COLUMN
#   mock  fake packages from tests/lib/fakerepo.sh (libfakeblas3 / libfakelapack3 with the same layout and the same
#         kind of postinst) - they prove the buildpack pipeline, not the real BLAS/LAPACK.
#   real  crafted .deb files, or the REAL Ubuntu libblas3/liblapack3/libpulse0/ffmpeg installed on this machine, repacked
#         with their REAL maintainer scripts and run in a SIMULATED run image (a mount namespace; needs root, otherwise
#         the test skips). Not a Heroku dyno.

TRIPLET_T="x86_64-linux-gnu"
source "${REPO_ROOT}/tests/lib/realpkgs.sh"

_ffmpeg_app() {
    fixture make_hello
    use_fake_archive
    hide_tools ffmpeg ffprobe
    set_cfg CPP_DEPS "ffmpeg-cli"
}
_report() { "${BP}/bin/report" "${APP}" "${CACHE}" "${ENVD}"; }
_fresh_slug() { rm -rf "${APP}/.heroku" "${APP}/.profile.d"; }
_dyno_clean() { env -u LD_LIBRARY_PATH bash -c 'cd "$1"; shift; export HOME="$PWD"; for f in .profile.d/*.sh; do source "$f"; done; exec "$@"' _ "${APP}" "$@"; }
_overlay_lib() { echo "${APP}/.heroku/cpp/apt/root/usr/lib/${TRIPLET_T}"; }

# Crafted package: _new_stage -> directory; add files; _pack <stage> <out.deb> [postinst-text]
_new_stage() {
    local st
    st="$(mktemp -d "${T}/stage.XXXXXX")"
    mkdir -p "${st}/DEBIAN"
    echo "${st}"
}
_pack() {
    local st="${1}" out="${2}" post="${3:-}"
    printf 'Package: crafted\nVersion: 1\nArchitecture: amd64\nMaintainer: test <test@example.invalid>\nDescription: crafted for tests\n' >"${st}/DEBIAN/control"
    if [[ -n "${post}" ]]; then
        printf '%s\n' "${post}" >"${st}/DEBIAN/postinst"
        chmod 755 "${st}/DEBIAN/postinst"
    fi
    dpkg-deb --build --root-owner-group "${st}" "${out}" >/dev/null
}
_break_fake_blas_package() {   # rebuild libfakeblas3 WITHOUT its library
    local deb tmp="${T}/brkblas"
    deb="$(ls "${T}"/repo/debs/libfakeblas3_*.deb)"
    rm -rf "${tmp}"
    dpkg-deb -R "${deb}" "${tmp}"
    rm -f "${tmp}"/usr/lib/*/fakeblas/libfakeblas.so.3
    dpkg-deb --build --root-owner-group "${tmp}" "${deb}" >/dev/null
}

# ---------------------------------------------------------------------------------------------
# apt::alternatives_from_deb / apt::apply_alternatives (unit tests)
# ---------------------------------------------------------------------------------------------

test_alternatives_are_read_from_postinst_including_continuation_lines() {
    kind mock "fake libblas/liblapack-like packages; postinst parsing is real"
    use_fake_archive
    load_libs
    local out
    out="$(apt::alternatives_from_deb "$(ls "${T}"/repo/debs/libfakeblas3_*.deb)")"
    assert_eq "${out}" "$(printf '/usr/lib/%s/libfakeblas.so.3\tlibfakeblas.so.3-%s\t/usr/lib/%s/fakeblas/libfakeblas.so.3\t10' "${TRIPLET_T}" "${TRIPLET_T}" "${TRIPLET_T}")"
    # the lapack postinst spreads the command over three lines with a tab-indented continuation, like Ubuntu's liblapack3
    out="$(apt::alternatives_from_deb "$(ls "${T}"/repo/debs/libfakelapack3_*.deb)")"
    assert_eq "${out}" "$(printf '/usr/lib/%s/libfakelapack.so.3\tlibfakelapack.so.3-%s\t/usr/lib/%s/fakelapack/libfakelapack.so.3\t10' "${TRIPLET_T}" "${TRIPLET_T}" "${TRIPLET_T}")"
}

test_alternatives_create_relative_links_that_survive_relocation() {
    kind mock "fake packages; symlink handling is real"
    use_fake_archive
    load_libs
    local ov="${T}/ov" deb
    mkdir -p "${ov}"
    for deb in "${T}"/repo/debs/libfakeblas3_*.deb "${T}"/repo/debs/libfakelapack3_*.deb; do dpkg-deb -x "${deb}" "${ov}"; done
    assert_no_file "${ov}/usr/lib/${TRIPLET_T}/libfakeblas.so.3"            # what dpkg-deb -x alone leaves behind
    apt::apply_alternatives "${ov}" "${T}"/repo/debs/libfakeblas3_*.deb "${T}"/repo/debs/libfakelapack3_*.deb >"${T}/apply.out" 2>&1
    assert_contains "$(<"${T}/apply.out")" "Linked 2 shared libraries declared via update-alternatives"
    local link="${ov}/usr/lib/${TRIPLET_T}/libfakeblas.so.3"
    [[ -L "${link}" ]] || fail "expected a symlink at ${link}"
    assert_eq "$(readlink "${link}")" "fakeblas/libfakeblas.so.3" "the link must be relative"
    mv "${ov}" "${T}/moved"
    [[ -e "${T}/moved/usr/lib/${TRIPLET_T}/libfakelapack.so.3" ]] || fail "link broke after the overlay was moved"
}

test_alternatives_refuse_unsafe_and_non_library_entries() {
    kind real "crafted .deb file; dpkg-deb and the parser are real"
    load_libs
    local st ov="${T}/ov"
    st="$(_new_stage)"
    mkdir -p "${st}/usr/lib/${TRIPLET_T}/good" "${ov}/usr/lib/${TRIPLET_T}/good" "${ov}/usr/bin"
    : >"${ov}/usr/lib/${TRIPLET_T}/good/libgood.so.1"; : >"${ov}/usr/bin/nano"
    _pack "${st}" "${T}/crafted.deb" '#!/bin/sh
set -e
update-alternatives --install /usr/bin/editor editor /usr/bin/nano 50
update-alternatives --install /usr/lib/x86_64-linux-gnu/libgood.so.1 libgood /usr/lib/x86_64-linux-gnu/good/libgood.so.1 10
update-alternatives --install /usr/lib/x86_64-linux-gnu/libescape.so.1 libescape /usr/lib/x86_64-linux-gnu/../../../etc/escape 10
update-alternatives --install /usr/lib/${DEB_HOST_MULTIARCH}/libvar.so.1 libvar /usr/lib/${DEB_HOST_MULTIARCH}/var/libvar.so.1 10
update-alternatives --install /etc/libetc.so.1 libetc /usr/lib/x86_64-linux-gnu/good/libgood.so.1 10
update-alternatives --install /usr/lib/x86_64-linux-gnu/libbadprio.so.1 libbadprio /usr/lib/x86_64-linux-gnu/good/libgood.so.1 high
# update-alternatives --install /usr/lib/x86_64-linux-gnu/libcommented.so.1 libcommented /usr/lib/x86_64-linux-gnu/good/libgood.so.1 10
update-alternatives --remove libold /usr/lib/x86_64-linux-gnu/old/libold.so.1'
    apt::apply_alternatives "${ov}" "${T}/crafted.deb" >"${T}/apply.out" 2>&1
    local lib="${ov}/usr/lib/${TRIPLET_T}"
    [[ -L "${lib}/libgood.so.1" ]] || fail "the valid entry should have been applied"
    local bad
    for bad in libescape.so.1 libvar.so.1 libbadprio.so.1 libcommented.so.1; do
        [[ ! -e "${lib}/${bad}" && ! -L "${lib}/${bad}" ]] || fail "${bad} must not be created"
    done
    assert_no_file "${ov}/usr/bin/editor"
    assert_no_file "${ov}/etc/libetc.so.1"
    assert_contains "$(<"${T}/apply.out")" "Not applying the update-alternatives entry for '/usr/lib/\${DEB_HOST_MULTIARCH}/libvar.so.1'"
}

test_alternatives_highest_priority_wins_and_nothing_is_overwritten() {
    kind real "crafted .deb files"
    load_libs
    local ov="${T}/ov" a b c lib="usr/lib/${TRIPLET_T}"
    mkdir -p "${ov}/${lib}/impl-a" "${ov}/${lib}/impl-b" "${ov}/${lib}/impl-c"
    : >"${ov}/${lib}/impl-a/libx.so.3"; : >"${ov}/${lib}/impl-b/libx.so.3"; : >"${ov}/${lib}/impl-c/liby.so.3"
    echo "keep me" >"${ov}/${lib}/liby.so.3"                                    # a real file already at the link name
    a="$(_new_stage)"; _pack "${a}" "${T}/a.deb" "update-alternatives --install /${lib}/libx.so.3 x /${lib}/impl-a/libx.so.3 10"
    b="$(_new_stage)"; _pack "${b}" "${T}/b.deb" "update-alternatives --install /${lib}/libx.so.3 x /${lib}/impl-b/libx.so.3 100"
    c="$(_new_stage)"; _pack "${c}" "${T}/c.deb" "update-alternatives --install /${lib}/liby.so.3 y /${lib}/impl-c/liby.so.3 10
update-alternatives --install /${lib}/libz.so.3 z /${lib}/absent/libz.so.3 10"
    apt::apply_alternatives "${ov}" "${T}/a.deb" "${T}/b.deb" "${T}/c.deb" >/dev/null 2>&1
    assert_eq "$(readlink "${ov}/${lib}/libx.so.3")" "impl-b/libx.so.3" "priority 100 must win over 10"
    assert_eq "$(<"${ov}/${lib}/liby.so.3")" "keep me" "an existing file must not be replaced"
    [[ ! -L "${ov}/${lib}/liby.so.3" ]] || fail "existing file was replaced by a link"
    assert_no_file "${ov}/${lib}/libz.so.3"                                       # target not in the overlay: system copy applies
}

test_prune_overlay_keeps_library_subdirectories() {
    kind real "plain files"
    load_libs
    local ov="${T}/ov" lib="usr/lib/${TRIPLET_T}"
    mkdir -p "${ov}/${lib}/blas" "${ov}/${lib}/lapack" "${ov}/${lib}/pulseaudio" "${ov}/usr/share/doc/x" "${ov}/var/lib/dpkg" "${ov}/etc/apt"
    : >"${ov}/${lib}/blas/libblas.so.3"; : >"${ov}/${lib}/lapack/liblapack.so.3"; : >"${ov}/${lib}/pulseaudio/libpulsecommon-16.1.so"
    apt::prune_overlay "${ov}"
    assert_file "${ov}/${lib}/blas/libblas.so.3"
    assert_file "${ov}/${lib}/lapack/liblapack.so.3"
    assert_file "${ov}/${lib}/pulseaudio/libpulsecommon-16.1.so"
    assert_no_file "${ov}/usr/share/doc"
    assert_no_file "${ov}/var"
}

# ---------------------------------------------------------------------------------------------
# Full builds (mock archive)
# ---------------------------------------------------------------------------------------------

test_blas_and_lapack_are_installed_transitively_and_linked_by_the_build() {
    kind mock "fake archive: ffmpeg -> libfakelapack3 -> libfakeblas3 (transitive), links only via postinst"
    _ffmpeg_app
    compile_ok
    local manifest="${APP}/.heroku/cpp/apt/manifest" lib
    lib="$(_overlay_lib)"
    assert_file_has "${manifest}" "libfakeblas3="
    assert_file_has "${manifest}" "libfakelapack3="
    [[ -L "${lib}/libfakeblas.so.3" && -L "${lib}/libfakelapack.so.3" ]] || fail "SONAME links are missing in the overlay"
    assert_file "${lib}/fakeblas/libfakeblas.so.3"
    assert_file "${lib}/fakelapack/libfakelapack.so.3"
    assert_log_has "Linked 2 shared libraries declared via update-alternatives"
    assert_contains "$(_report)" '"apt_alternatives_linked": 2'
    assert_log_lacks "Warning"
}

test_ffmpeg_and_ffprobe_are_both_verified_with_the_runtime_library_path() {
    kind mock "fake ffmpeg and ffprobe doubles"
    _ffmpeg_app
    compile_ok
    assert_log_has "ffmpeg: dynamically linked"
    assert_log_has "ffmpeg: launches"
    assert_log_has "ffprobe: dynamically linked"
    assert_log_has "ffprobe: launches"
    assert_contains "$(_report)" '"ffprobe_linkage": "dynamic"'
}

test_both_sonames_resolve_and_ffmpeg_starts_in_a_clean_dyno_environment() {
    kind mock "fake archive; the dyno is emulated by a clean environment + .profile.d (the host has no libfakeblas)"
    _ffmpeg_app
    compile_ok
    local out rc=0
    out="$(_dyno_clean ffmpeg -version)"
    assert_contains "${out}" "pulse=42"
    assert_contains "${out}" "fake lapack=34"            # lapack(blas()) was really called through both libraries
    assert_contains "$(_dyno_clean ffprobe -version)" "fake lapack=34"
    out="$(_dyno_clean cpp-check-libs ffmpeg ffprobe 2>&1)" || rc=$?
    assert_eq "${rc}" "0"
    assert_contains "${out}" "RESULT: no problems found"
    assert_not_contains "${out}" "NOT resolved"
}

test_alternative_links_survive_cache_restoration() {
    kind mock "fake archive; cache logic is real"
    _ffmpeg_app
    compile_ok
    assert_contains "$(_report)" '"cache_status": "empty"'
    local calls_before lib
    calls_before="$(wc -l <"${MOCK_APT_LOG}")"
    _fresh_slug
    compile_ok
    lib="$(_overlay_lib)"
    assert_log_has "Restoring cached system packages"
    assert_eq "$(wc -l <"${MOCK_APT_LOG}")" "${calls_before}" "no apt-get calls on a cache hit"
    [[ -L "${lib}/libfakeblas.so.3" && -L "${lib}/libfakelapack.so.3" ]] || fail "links lost after the cache restore"
    assert_contains "$(_dyno_clean ffmpeg -version)" "fake lapack=34"
}

test_overlay_cached_by_the_previous_buildpack_version_is_discarded() {
    kind mock "fake archive; simulates the cache the first FFmpeg patch left behind (no alternatives links)"
    _ffmpeg_app
    compile_ok
    local meta="${CACHE}/cpp/apt/meta" lib fp1 fp2
    # fingerprints computed exactly as bin/compile does for the package list 'ffmpeg', with schema 1 and 2
    fp2="$( (CACHE="${T}/scratch-cache"; load_libs; apt::fingerprint heroku-24 none ffmpeg) )"
    fp1="$( (CACHE="${T}/scratch-cache"; load_libs; APT_SCHEMA_VERSION=1; apt::fingerprint heroku-24 none ffmpeg) )"
    assert_file_has "${meta}" "fingerprint=${fp2}"                                # the helper really reproduces bin/compile's value
    [[ "${fp1}" != "${fp2}" ]] || fail "the schema version must change the fingerprint"
    # turn the cache into what the earlier patch would have saved: schema-1 fingerprint, no SONAME links
    sed -i "s/^fingerprint=.*/fingerprint=${fp1}/" "${meta}"
    rm -f "${CACHE}"/cpp/apt/root/usr/lib/*/libfakeblas.so.3 "${CACHE}"/cpp/apt/root/usr/lib/*/libfakelapack.so.3
    _fresh_slug
    compile_ok
    assert_log_has "Discarding cache since"
    assert_log_has "The set of system packages to install has changed"
    assert_log_lacks "Restoring cached system packages"
    lib="$(_overlay_lib)"
    [[ -L "${lib}/libfakeblas.so.3" ]] || fail "the rebuilt overlay should contain the links"
    assert_contains "$(_dyno_clean ffmpeg -version)" "fake lapack=34"
}

test_lockfile_builds_get_the_alternative_links_too() {
    kind mock "fake archive with a cpp-apt.lock pinning the complete closure"
    _ffmpeg_app
    printf '%s\n' "ffmpeg=7:6.1.1-3fake1" "libfakepulse0=16.1-1fake" "libfakelapack3=3.12.0-3fake" "libfakeblas3=3.12.0-3fake" >"${APP}/cpp-apt.lock"
    compile_ok
    assert_log_has "Using pinned package versions from cpp-apt.lock"
    [[ -L "$(_overlay_lib)/libfakeblas.so.3" ]] || fail "links missing in a lockfile build"
    assert_contains "$(_dyno_clean ffmpeg -version)" "fake lapack=34"
}

test_a_library_that_is_really_missing_still_fails_the_strict_build() {
    kind mock "fake libfakeblas3 rebuilt without its library: no link can be made, strict verification must still fail"
    _ffmpeg_app
    _break_fake_blas_package
    compile_fails
    assert_log_has "ffmpeg cannot load all of its shared libraries"
    assert_log_has "libfakeblas.so.3"
    assert_log_has "update-alternatives"
    assert_contains "$(_report)" "ffmpeg::unresolved-libs"
}

# ---------------------------------------------------------------------------------------------
# REAL packages (Ubuntu 24.04 libblas3 / liblapack3 / libpulse0 / ffmpeg on this machine), SIMULATED run image
# ---------------------------------------------------------------------------------------------

test_real_blas_lapack_names_are_missing_after_extraction_and_the_error_is_reproduced() {
    kind real "real libblas3/liblapack3/libpulse0 files with their real postinst scripts; run image SIMULATED (mount namespace)"
    real_ffmpeg_tools_or_skip
    real_runimage_or_skip
    load_libs
    local ov="${T}/real-ov" ld out rc=0 lib
    real_runtime_overlay "${ov}" noalt                  # exactly what the buildpack produced before this fix
    lib="${ov}/usr/lib/${REAL_TRIPLET}"
    assert_file "${lib}/blas/libblas.so.3"
    assert_file "${lib}/lapack/liblapack.so.3"
    assert_no_file "${lib}/libblas.so.3"
    assert_no_file "${lib}/liblapack.so.3"
    ld="$(real_overlay_ld "${ov}")"                      # the PulseAudio private directory is already handled
    out="$(in_runimage "${ld}" /usr/bin/ffmpeg -version 2>&1)" || rc=$?
    [[ "${rc}" != "0" ]] || fail "ffmpeg should not start without the BLAS/LAPACK names"
    assert_contains "${out}" "cannot open shared object file"
    [[ "${out}" =~ lib(blas|lapack)\.so\.3 ]] || fail "unexpected loader message: ${out}"
    local missing
    missing="$(in_runimage "${ld}" bash -c "source '${BP}/lib/output.sh'; source '${BP}/lib/apt.sh'; source '${BP}/lib/runtime.sh'; runtime::unresolved_libs /usr/bin/ffmpeg \"\${LD_LIBRARY_PATH}\"")"
    assert_eq "${missing}" "$(printf 'libblas.so.3\nliblapack.so.3')" "exactly the two libraries from the production report"
}

test_real_blas_lapack_resolve_after_alternatives_and_ffmpeg_and_ffprobe_start() {
    kind real "real libblas3/liblapack3/libpulse0 files with their real postinst scripts; run image SIMULATED (mount namespace)"
    real_ffmpeg_tools_or_skip
    real_runimage_or_skip
    load_libs
    local ov="${T}/real-ov" ld out lib
    real_runtime_overlay "${ov}"                        # with apt::apply_alternatives
    lib="${ov}/usr/lib/${REAL_TRIPLET}"
    [[ -L "${lib}/libblas.so.3" && -L "${lib}/liblapack.so.3" ]] || fail "the SONAME links were not created"
    assert_eq "$(readlink "${lib}/libblas.so.3")" "blas/libblas.so.3"
    assert_eq "$(readlink "${lib}/liblapack.so.3")" "lapack/liblapack.so.3"
    ld="$(real_overlay_ld "${ov}")"
    local missing
    missing="$(in_runimage "${ld}" bash -c "source '${BP}/lib/output.sh'; source '${BP}/lib/apt.sh'; source '${BP}/lib/runtime.sh'; runtime::unresolved_libs /usr/bin/ffmpeg \"\${LD_LIBRARY_PATH}\"")"
    assert_eq "${missing}" "" "both SONAMEs must resolve"
    out="$(in_runimage "${ld}" /usr/bin/ffmpeg -version 2>&1)"
    assert_contains "${out}" "ffmpeg version"
    out="$(in_runimage "${ld}" /usr/bin/ffprobe -version 2>&1)"
    assert_contains "${out}" "ffprobe version"
}

test_real_overlay_with_blas_lapack_works_after_relocation_and_through_cpp_check_libs() {
    kind real "real packages; run image and slug relocation are SIMULATED"
    real_ffmpeg_tools_or_skip
    real_runimage_or_skip
    load_libs
    local ov="${T}/real-ov" ld out rc=0
    real_runtime_overlay "${ov}"
    mv "${ov}" "${T}/relocated-overlay"                  # Heroku unpacks the slug at /app, not where it was built
    ov="${T}/relocated-overlay"
    ld="$(real_overlay_ld "${ov}")"
    out="$(CPP_BUILDPACK_HOME="${ov}" in_runimage "${ld}" bash "${BP}/vendor/cpp-check-libs" /usr/bin/ffmpeg /usr/bin/ffprobe 2>&1)" || rc=$?
    assert_eq "${rc}" "0"
    assert_contains "${out}" "RESULT: no problems found"
    assert_not_contains "${out}" "NOT resolved"
}
