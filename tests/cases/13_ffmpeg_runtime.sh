# FFmpeg runtime dependencies: PulseAudio private library directories, linkage detection, loader diagnostics,
# LD_LIBRARY_PATH generation, cache restoration and slug relocation.
#
# HOW TO READ THE KIND COLUMN
#   mock  the packages come from the offline fake apt archive (tests/lib/fakerepo.sh): a fake "ffmpeg" program
#         and a fake PulseAudio-like library (libfakepulse.so.0 -> libfakepulsecommon-16.1.so in a private
#         directory found via an absolute RUNPATH). They prove the buildpack's install / relocate / LD_LIBRARY_PATH
#         / diagnostic pipeline. They are NOT the real FFmpeg or PulseAudio.
#   real  real ELF files, the real ldd/readelf/dynamic loader, and (tests named real_*) the real Ubuntu FFmpeg and
#         libpulse0 packages installed on this machine. Still NOT a Heroku dyno: the "run image" is simulated
#         with a private mount namespace (tests/lib/runimage.sh), which needs root and skips itself otherwise.
# Nothing in this file talks to Telegram, and nothing proves that voice streaming works.

TRIPLET_T="x86_64-linux-gnu"

_ffmpeg_app() {
    fixture make_hello
    use_fake_archive
    hide_tools ffmpeg ffprobe        # a host ffmpeg must not satisfy the dependency
    set_cfg CPP_DEPS "ffmpeg-cli"
}
_report() { "${BP}/bin/report" "${APP}" "${CACHE}" "${ENVD}"; }
_fresh_slug() { rm -rf "${APP}/.heroku" "${APP}/.profile.d"; }

# Rebuild the fake libfakepulse0 package WITHOUT its companion library: the library is then genuinely absent
# from the slug (not merely hidden in a private directory).
_break_fake_pulse_package() {
    local deb tmp="${T}/brk"
    deb="$(ls "${T}"/repo/debs/libfakepulse0_*.deb)"
    rm -rf "${tmp}"
    dpkg-deb -R "${deb}" "${tmp}"
    rm -f "${tmp}"/usr/lib/*/fakepulseaudio/libfakepulsecommon-16.1.so
    dpkg-deb --build --root-owner-group "${tmp}" "${deb}" >/dev/null
}

# Run a command the way a dyno would: only what .profile.d/cpp.sh provides, no inherited loader variables.
_dyno_clean() { env -u LD_LIBRARY_PATH bash -c 'cd "$1"; shift; export HOME="$PWD"; for f in .profile.d/*.sh; do source "$f"; done; exec "$@"' _ "${APP}" "$@"; }

_unpack_fake_pulse_and_ffmpeg() {   # <dest>
    local dest="${1}" deb
    mkdir -p "${dest}"
    for deb in "${T}"/repo/debs/libfakepulse0_*.deb "${T}"/repo/debs/ffmpeg_*.deb; do dpkg-deb -x "${deb}" "${dest}"; done
}

# ---------------------------------------------------------------------------------------------
# Unit tests of the building blocks
# ---------------------------------------------------------------------------------------------

test_ffmpeg_private_lib_dir_is_found_from_runpath() {
    kind mock "fake libpulse-like package; the RUNPATH mechanism and ELF parsing are real"
    use_fake_archive
    load_libs
    _unpack_fake_pulse_and_ffmpeg "${T}/ov"
    assert_eq "$(apt::private_lib_dirs "${T}/ov")" "/usr/lib/${TRIPLET_T}/fakepulseaudio"
    assert_eq "$(apt::private_lib_dirs "${T}/does-not-exist")" ""
}

test_ffmpeg_private_lib_dirs_ignore_origin_standard_and_foreign_paths() {
    kind real "real ELF files built by this test"
    load_libs
    local root="${T}/ov"
    mkdir -p "${root}/usr/lib/${TRIPLET_T}/sub" "${root}/usr/lib/${TRIPLET_T}/other" "${root}/opt/evil" "${root}/usr/bin"
    echo 'int f(void){return 1;}' >"${T}/l.c"
    # $ORIGIN-relative, standard directory, a directory outside /usr/lib and /lib, a ".." escape, and one valid private dir
    gcc -shared -fPIC -o "${root}/usr/lib/${TRIPLET_T}/libx.so.1" "${T}/l.c" \
        -Wl,--enable-new-dtags -Wl,-rpath,"\$ORIGIN/sub:/usr/lib/${TRIPLET_T}:/opt/evil:/usr/lib/${TRIPLET_T}/../../../opt/evil:/usr/lib/${TRIPLET_T}/other"
    assert_eq "$(apt::private_lib_dirs "${root}")" "/usr/lib/${TRIPLET_T}/other"
}

test_ffmpeg_linkage_detection_dynamic_static_script_missing() {
    kind real "real ELF files (dynamic and static) built by this test"
    load_libs
    printf 'int main(void){return 0;}\n' >"${T}/m.c"
    gcc -o "${T}/dyn" "${T}/m.c"
    gcc -static -o "${T}/stat" "${T}/m.c"
    printf '#!/bin/sh\nexit 0\n' >"${T}/scr"; chmod +x "${T}/scr"
    assert_eq "$(runtime::elf_linkage "${T}/dyn")" "dynamic"
    assert_eq "$(runtime::elf_linkage "${T}/stat")" "static"
    assert_eq "$(runtime::elf_linkage "${T}/scr")" "not-elf"
    assert_eq "$(runtime::elf_linkage "${T}/nothing")" "missing"
    assert_eq "$(runtime::unresolved_libs "${T}/stat" "")" "" "a static executable has nothing to resolve"
}

test_ffmpeg_missing_companion_library_is_detected_and_resolved_by_private_dir() {
    kind mock "fake libpulse-like libraries; ldd and the loader are real"
    use_fake_archive
    load_libs
    _unpack_fake_pulse_and_ffmpeg "${T}/ov"
    local base="${T}/ov/usr/lib/${TRIPLET_T}"
    # exactly the production failure: the main library is found, its private companion is not
    assert_eq "$(runtime::unresolved_libs "${T}/ov/usr/bin/ffmpeg" "${base}")" "libfakepulsecommon-16.1.so"
    # with the private directory on the path everything resolves
    assert_eq "$(runtime::unresolved_libs "${T}/ov/usr/bin/ffmpeg" "${base}:${base}/fakepulseaudio")" ""
}

test_ffmpeg_ld_library_path_is_generated_relative_to_home_without_build_paths() {
    kind mock "fake archive"
    _ffmpeg_app
    compile_ok
    local profile="${APP}/.profile.d/cpp.sh"
    assert_file "${profile}"
    assert_file_has "${profile}" '${HOME}/.heroku/cpp/apt/root/usr/lib/x86_64-linux-gnu/fakepulseaudio'
    assert_file_has "${profile}" '${HOME}/.heroku/cpp/apt/root/usr/lib/x86_64-linux-gnu:'
    # no developer-machine or build-machine path may leak into the runtime environment
    ! grep -qF -- "${T}" "${profile}" || fail "profile.d script contains a build-machine path: $(grep -F "${T}" "${profile}")"
    ! grep -qF -- "/tmp/cpptest" "${profile}" || fail "profile.d script contains a test sandbox path"
}

# ---------------------------------------------------------------------------------------------
# Full builds with the fake FFmpeg package
# ---------------------------------------------------------------------------------------------

test_ffmpeg_cli_build_succeeds_and_launches_from_a_clean_dyno_environment() {
    kind mock "fake ffmpeg + fake libpulse-like package from the mock archive"
    _ffmpeg_app
    compile_ok
    assert_log_has "Verifying FFmpeg runtime libraries"
    assert_log_has "ffmpeg: dynamically linked"
    assert_log_has "ffmpeg: launches"
    assert_log_lacks "Warning"
    assert_contains "$(_report)" '"ffmpeg_linkage": "dynamic"'
    local out
    out="$(_dyno_clean ffmpeg -version)"
    assert_contains "${out}" "ffmpeg version fake-6.1.1 (test double, pulse=42)"
}

test_ffmpeg_cli_install_pulls_no_audio_server_and_no_recommends() {
    kind mock "fake archive; real apt enforces Install-Recommends itself"
    _ffmpeg_app
    compile_ok
    assert_file_has "${MOCK_APT_LOG}" "APT::Install-Recommends=false"
    local manifest="${APP}/.heroku/cpp/apt/manifest"
    assert_file "${manifest}"
    ! grep -q '^pulseaudio' "${manifest}" || fail "the PulseAudio server must not be installed: $(cat "${manifest}")"
    assert_file_has "${manifest}" "libfakepulse0="
    assert_no_file "${APP}/.heroku/cpp/apt/root/usr/bin/pulseaudio"
}

test_ffmpeg_cli_build_fails_clearly_when_a_runtime_library_is_missing() {
    kind mock "fake package rebuilt without its companion library"
    _ffmpeg_app
    _break_fake_pulse_package
    compile_fails
    assert_log_has "ffmpeg cannot load all of its shared libraries"
    assert_log_has "Unresolved libraries: libfakepulsecommon-16.1.so"
    assert_log_has "cpp-check-libs ffmpeg"
    assert_log_has "CPP_APT_PACKAGES"
    assert_contains "$(_report)" "ffmpeg::unresolved-libs"
}

test_ffmpeg_cli_missing_library_only_warns_with_strict_deps_off_and_is_recorded() {
    kind mock "fake package rebuilt without its companion library"
    _ffmpeg_app
    set_cfg CPP_STRICT_DEPS 0
    _break_fake_pulse_package
    compile_ok
    assert_log_has "Warning: ffmpeg cannot load all of its shared libraries"
    assert_log_has "continuing because CPP_STRICT_DEPS=0"
    assert_contains "$(_report)" "libfakepulsecommon-16.1.so"
}

test_ffmpeg_cli_private_lib_dir_survives_cache_restoration() {
    kind mock "fake archive; cache logic is real"
    _ffmpeg_app
    compile_ok
    assert_contains "$(_report)" '"cache_status": "empty"'
    local calls_before
    calls_before="$(wc -l <"${MOCK_APT_LOG}")"
    _fresh_slug                                   # Heroku starts every build from a clean slug
    compile_ok
    assert_log_has "Restoring cached system packages"
    assert_contains "$(_report)" '"cache_status": "reused"'
    assert_eq "$(wc -l <"${MOCK_APT_LOG}")" "${calls_before}" "no apt-get calls on a cache hit"
    assert_file_has "${APP}/.profile.d/cpp.sh" 'apt/root/usr/lib/x86_64-linux-gnu/fakepulseaudio'
    assert_contains "$(_dyno_clean ffmpeg -version)" "pulse=42"
}

test_ffmpeg_cli_slug_can_be_relocated_and_still_finds_its_libraries() {
    kind mock "fake archive; relocation of the slug directory is simulated, not a real dyno"
    _ffmpeg_app
    compile_ok
    # Heroku unpacks the slug at /app, not where it was built: copy it somewhere else and delete the original.
    local slug="${T}/slug-at-runtime"
    cp -a "${APP}" "${slug}"
    rm -rf "${APP}"
    local out
    out="$(env -u LD_LIBRARY_PATH bash -c 'cd "$1"; export HOME="$1"; for f in .profile.d/*.sh; do source "$f"; done; ffmpeg -version' _ "${slug}")"
    assert_contains "${out}" "pulse=42"
}

test_ffmpeg_cli_coexists_with_other_dependencies() {
    kind mock "fake archive"
    _ffmpeg_app
    set_cfg CPP_DEPS "zlib,ffmpeg-cli"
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
    compile_ok
    assert_contains "$("${APP}/app")" "zlib=fake-zlib-9.9.9"
    assert_contains "$(_dyno_clean ffmpeg -version)" "pulse=42"
}

test_ffmpeg_not_selected_means_no_ffmpeg_checks_and_no_behaviour_change() {
    kind mock "fake archive"
    fixture make_hello
    use_fake_archive
    compile_ok
    assert_log_lacks "Verifying FFmpeg"
    assert_no_file "${APP}/.heroku/cpp/libdirs"
}

# ---------------------------------------------------------------------------------------------
# cpp-check-libs (runtime diagnostic command)
# ---------------------------------------------------------------------------------------------

test_check_libs_reports_success_for_a_healthy_ffmpeg() {
    kind mock "fake ffmpeg"
    _ffmpeg_app
    compile_ok
    local out rc=0
    out="$(_dyno_clean cpp-check-libs ffmpeg 2>&1)" || rc=$?
    assert_eq "${rc}" "0"
    assert_contains "${out}" "linkage: dynamic"
    assert_contains "${out}" "libraries: all resolved"
    assert_contains "${out}" "launch:  ok"
    assert_contains "${out}" "RESULT: no problems found"
}

test_check_libs_explains_a_library_that_is_in_the_slug_but_not_on_ld_library_path() {
    kind mock "fake ffmpeg; this is the original production failure"
    _ffmpeg_app
    compile_ok
    local real="${APP}/.heroku/cpp" out rc=0
    out="$(env PATH="${real}/apt/root/usr/bin:${real}/bin:${PATH}" CPP_BUILDPACK_HOME="${real}" \
        LD_LIBRARY_PATH="${real}/apt/root/usr/lib/${TRIPLET_T}" cpp-check-libs ffmpeg 2>&1)" || rc=$?
    assert_eq "${rc}" "1"
    assert_contains "${out}" "libfakepulsecommon-16.1.so"
    assert_contains "${out}" "present in the slug at"
    assert_contains "${out}" "is not on LD_LIBRARY_PATH"
    assert_contains "${out}" "launch:  FAILED"
}

test_check_libs_explains_a_library_that_is_absent_from_the_slug() {
    kind mock "fake package rebuilt without its companion library"
    _ffmpeg_app
    set_cfg CPP_STRICT_DEPS 0
    _break_fake_pulse_package
    compile_ok
    local out rc=0
    out="$(_dyno_clean cpp-check-libs ffmpeg 2>&1)" || rc=$?
    assert_eq "${rc}" "1"
    assert_contains "${out}" "not present anywhere under"
    assert_contains "${out}" "CPP_APT_PACKAGES"
}

test_check_libs_handles_static_programs_missing_programs_and_usage() {
    kind real "real static ELF built by this test"
    _ffmpeg_app
    compile_ok
    printf 'int main(void){return 0;}\n' >"${T}/m.c"
    gcc -static -o "${T}/stat" "${T}/m.c"
    local out rc=0
    out="$(_dyno_clean cpp-check-libs "${T}/stat" 2>&1)" || rc=$?
    assert_eq "${rc}" "0"
    assert_contains "${out}" "linkage: static"
    assert_contains "${out}" "no shared libraries are needed"
    rc=0
    out="$(_dyno_clean cpp-check-libs definitely-not-installed 2>&1)" || rc=$?
    assert_eq "${rc}" "2"
    assert_contains "${out}" "NOT FOUND on PATH"
    out="$(_dyno_clean cpp-check-libs --help 2>&1)"
    assert_contains "${out}" "cpp-check-libs"
}

test_check_libs_gives_correct_answers_on_a_run_image_without_readelf() {
    kind real "real ELF files and the real ldd; readelf is hidden from PATH to mimic a minimal run image"
    printf 'int main(void){return 0;}\n' >"${T}/m.c"
    gcc -o "${T}/dyn" "${T}/m.c"
    gcc -static -o "${T}/stat" "${T}/m.c"
    hide_tools readelf
    ! command -v readelf >/dev/null 2>&1 || fail "readelf should be hidden for this test"
    local out rc=0
    out="$(bash "${REPO_ROOT}/vendor/cpp-check-libs" "${T}/dyn" 2>&1)" || rc=$?
    assert_eq "${rc}" "0"
    assert_contains "${out}" "linkage: dynamic"
    assert_contains "${out}" "libraries: all resolved"
    out="$(bash "${REPO_ROOT}/vendor/cpp-check-libs" "${T}/stat" 2>&1)" || rc=$?
    assert_contains "${out}" "linkage: static"
}

# ---------------------------------------------------------------------------------------------
# Bundling and libntgcalls (mock libraries)
# ---------------------------------------------------------------------------------------------

test_ffmpeg_overlay_binary_has_build_image_only_libraries_bundled() {
    kind mock "a fake library that exists only outside the slug stands in for a build-image-only library"
    load_libs
    config::load "${APP}" "${ENVD}"
    mkdir -p "${T}/outside" "${CPP_REAL_DIR}/apt/root/usr/bin"
    echo 'int outside_value(void){ return 7; }' >"${T}/o.c"
    gcc -shared -fPIC -Wl,-soname,libfakeoutside.so.1 -o "${T}/outside/libfakeoutside.so.1" "${T}/o.c"
    printf 'int outside_value(void); int main(void){ return outside_value() == 7 ? 0 : 1; }\n' >"${T}/p.c"
    gcc -o "${CPP_REAL_DIR}/apt/root/usr/bin/ffmpeg" "${T}/p.c" -L"${T}/outside" -l:libfakeoutside.so.1
    DISCOVERED_EXECUTABLES=()
    export LD_LIBRARY_PATH="${T}/outside"
    runtime::bundle_libraries >"${T}/bundle.out" 2>&1
    assert_file "${CPP_REAL_DIR}/lib/libfakeoutside.so.1"
}

_build_ntgcalls_needing_fake_pulse() {   # <dest>: a fake libntgcalls whose own dependency is the fake PulseAudio-like library
    local dest="${1}" ov="${T}/ntg-ov"
    _unpack_fake_pulse_and_ffmpeg "${ov}"
    mkdir -p "${dest}/include" "${dest}/lib"
    echo 'extern "C" const char* ntgcalls_fake_version();' >"${dest}/include/ntgcalls.h"
    echo 'extern "C" int fakepulse_value(void); extern "C" const char* ntgcalls_fake_version() { return fakepulse_value() == 42 ? "fake-ntgcalls-0.0" : "broken"; }' >"${T}/ntg.cpp"
    g++ -shared -fPIC -o "${dest}/lib/libntgcalls.so" "${T}/ntg.cpp" \
        -L"${ov}/usr/lib/${TRIPLET_T}" -l:libfakepulse.so.0 -Wl,-rpath-link,"${ov}/usr/lib/${TRIPLET_T}/fakepulseaudio"
}

test_ffmpeg_fake_ntgcalls_finds_its_pulse_like_dependency_through_the_private_dir() {
    kind mock "fake libntgcalls and fake PulseAudio-like library; real libntgcalls was NOT available"
    _ffmpeg_app
    set_cfg CPP_DEPS "ffmpeg-cli,ntgcalls"
    set_cfg NTGCALLS_DIR "vendor/ntgcalls"
    _build_ntgcalls_needing_fake_pulse "${APP}/vendor/ntgcalls"
    compile_ok
    assert_log_lacks "needs shared libraries that are not available"
    assert_log_has "libntgcalls: found header"
}

# ---------------------------------------------------------------------------------------------
# REAL integration: the real Ubuntu FFmpeg and libpulse0 packages on this machine.
# ---------------------------------------------------------------------------------------------

_real_ffmpeg_tools_or_skip() {
    command -v dpkg >/dev/null 2>&1 || skip "dpkg is not available"
    dpkg -s ffmpeg >/dev/null 2>&1 || skip "the Ubuntu ffmpeg package is not installed on this machine"
    [[ -x /usr/bin/ffmpeg && -x /usr/bin/ffprobe ]] || skip "/usr/bin/ffmpeg and /usr/bin/ffprobe are required"
    [[ "$(head -c 4 /usr/bin/ffmpeg | od -An -c | tr -d ' ')" == "177ELF" ]] || skip "/usr/bin/ffmpeg is not an ELF executable"
}

_runimage_or_skip() {
    [[ "$(id -u)" == "0" ]] || skip "needs root for a private mount namespace (simulated run image)"
    unshare -m true 2>/dev/null || skip "mount namespaces are not available here"
    dpkg -s libpulse0 >/dev/null 2>&1 || skip "libpulse0 is not installed on this machine"
    [[ -f "/usr/lib/${TRIPLET_T}/pulseaudio/libpulsecommon-16.1.so" ]] || skip "this libpulse0 does not use libpulsecommon-16.1.so"
}

# Copy the REAL libpulse0 files into an overlay, as apt::install's `dpkg-deb -x` would.
_real_pulse_overlay() {   # <dest>
    local dest="${1}" f
    while IFS= read -r f; do
        [[ -f "${f}" || -L "${f}" ]] || continue
        mkdir -p "${dest}$(dirname "${f}")"
        cp -a "${f}" "${dest}${f}"
    done < <(dpkg -L libpulse0 | grep -E '\.so')
}

# Run a command inside the simulated run image with a given LD_LIBRARY_PATH.
_in_runimage() {   # <ld-library-path> <command...>
    local ld="${1}"; shift
    unshare -m bash "${REPO_ROOT}/tests/lib/runimage.sh" env LD_LIBRARY_PATH="${ld}" "$@"
}

test_real_ffmpeg_is_dynamic_and_launches() {
    kind real "real Ubuntu ffmpeg package on this machine"
    _real_ffmpeg_tools_or_skip
    load_libs
    assert_eq "$(runtime::elf_linkage /usr/bin/ffmpeg)" "dynamic"
    assert_eq "$(runtime::elf_linkage /usr/bin/ffprobe)" "dynamic"
    assert_contains "$(/usr/bin/ffmpeg -version 2>&1 | head -n 1)" "ffmpeg version"
    assert_eq "$(runtime::unresolved_libs /usr/bin/ffmpeg "")" "" "all libraries resolve on this machine"
}

test_real_libpulsecommon_failure_is_reproduced_and_fixed() {
    kind real "real ffmpeg + real libpulse0 files; the run image is SIMULATED with a mount namespace, not a Heroku dyno"
    _real_ffmpeg_tools_or_skip
    _runimage_or_skip
    load_libs
    local ov="${T}/real-ov" base
    _real_pulse_overlay "${ov}"
    base="${ov}/usr/lib/${TRIPLET_T}"
    assert_file "${base}/libpulse.so.0"
    assert_file "${base}/pulseaudio/libpulsecommon-16.1.so"

    # 1. WITHOUT the fix (the old LD_LIBRARY_PATH): the exact error from the production log
    local out rc=0
    out="$(_in_runimage "${base}" /usr/bin/ffmpeg -version 2>&1)" || rc=$?
    [[ "${rc}" != "0" ]] || fail "expected ffmpeg to fail without the private directory on LD_LIBRARY_PATH"
    assert_contains "${out}" "libpulsecommon-16.1.so: cannot open shared object file"

    # 2. the buildpack detects exactly that library (real ldd inside the simulated run image)
    local missing
    missing="$(unshare -m bash "${REPO_ROOT}/tests/lib/runimage.sh" bash -c "source '${BP}/lib/output.sh'; source '${BP}/lib/apt.sh'; source '${BP}/lib/runtime.sh'; runtime::unresolved_libs /usr/bin/ffmpeg '${base}'")"
    assert_eq "${missing}" "libpulsecommon-16.1.so"

    # 3. the buildpack's own discovery finds the directory
    local dirs
    dirs="$(apt::private_lib_dirs "${ov}")"
    assert_eq "${dirs}" "/usr/lib/${TRIPLET_T}/pulseaudio"

    # 4. WITH the fix: ffmpeg starts
    out="$(_in_runimage "${ov}${dirs}:${base}" /usr/bin/ffmpeg -version 2>&1)"
    assert_contains "${out}" "ffmpeg version"
}

test_real_ffmpeg_reads_decodes_and_encodes_audio_after_runtime_setup() {
    kind real "real ffmpeg/ffprobe + real libpulse0 files in a SIMULATED run image; offline, nothing is sent to Telegram"
    _real_ffmpeg_tools_or_skip
    _runimage_or_skip
    load_libs
    local ov="${T}/real-ov" base dirs ld
    _real_pulse_overlay "${ov}"
    base="${ov}/usr/lib/${TRIPLET_T}"
    dirs="$(apt::private_lib_dirs "${ov}")"
    ld="${ov}${dirs}:${base}"
    local work="${T}/media"; mkdir -p "${work}"

    # 1. produce a 2 s, 440 Hz, 48 kHz stereo input file (FFmpeg produces output)
    _in_runimage "${ld}" /usr/bin/ffmpeg -nostdin -loglevel error -f lavfi -i "sine=frequency=440:duration=2:sample_rate=48000" \
        -ac 2 -c:a pcm_s16le "${work}/in.wav"
    assert_file "${work}/in.wav"

    # 2. FFmpeg can READ the media input
    local probe
    probe="$(_in_runimage "${ld}" /usr/bin/ffprobe -v error -select_streams a:0 \
        -show_entries stream=codec_name,sample_rate,channels:format=duration -of default=nw=1 "${work}/in.wav")"
    assert_contains "${probe}" "codec_name=pcm_s16le"
    assert_contains "${probe}" "sample_rate=48000"
    assert_contains "${probe}" "channels=2"
    assert_contains "${probe}" "duration=2.0"

    # 3. FFmpeg can DECODE it to raw PCM: 2 s * 48000 Hz * 2 channels * 2 bytes = 384000 bytes, and not silence
    _in_runimage "${ld}" /usr/bin/ffmpeg -nostdin -loglevel error -i "${work}/in.wav" -f s16le -ar 48000 -ac 2 "${work}/out.pcm"
    assert_eq "$(stat -c %s "${work}/out.pcm")" "384000" "decoded PCM size"
    [[ "$(tr -d '\000' <"${work}/out.pcm" | wc -c)" -gt 1000 ]] || fail "decoded audio is silent"

    # 4. FFmpeg can produce the expected ENCODED output (Opus in Ogg, what voice-chat pipelines commonly use)
    if /usr/bin/ffmpeg -hide_banner -encoders 2>/dev/null | grep -q 'libopus'; then
        _in_runimage "${ld}" /usr/bin/ffmpeg -nostdin -loglevel error -i "${work}/in.wav" -c:a libopus -b:a 64k "${work}/out.opus"
        probe="$(_in_runimage "${ld}" /usr/bin/ffprobe -v error -select_streams a:0 -show_entries stream=codec_name -of default=nw=1 "${work}/out.opus")"
        assert_contains "${probe}" "codec_name=opus"
        _in_runimage "${ld}" /usr/bin/ffmpeg -nostdin -loglevel error -i "${work}/out.opus" -f s16le -ar 48000 -ac 2 "${work}/round.pcm"
        local size
        size="$(stat -c %s "${work}/round.pcm")"
        ((size >= 380000 && size <= 392000)) || fail "round-tripped Opus has an unexpected size: ${size}"
    fi
}

test_real_check_libs_diagnoses_the_real_failure_and_the_fix() {
    kind real "real ffmpeg + real libpulse0 files in a SIMULATED run image"
    _real_ffmpeg_tools_or_skip
    _runimage_or_skip
    load_libs
    local ov="${T}/real-ov" base dirs out rc=0
    _real_pulse_overlay "${ov}"
    base="${ov}/usr/lib/${TRIPLET_T}"
    dirs="$(apt::private_lib_dirs "${ov}")"
    out="$(CPP_BUILDPACK_HOME="${ov}" _in_runimage "${base}" bash "${BP}/vendor/cpp-check-libs" /usr/bin/ffmpeg 2>&1)" || rc=$?
    assert_eq "${rc}" "1"
    assert_contains "${out}" "libpulsecommon-16.1.so"
    assert_contains "${out}" "is not on LD_LIBRARY_PATH"
    rc=0
    out="$(CPP_BUILDPACK_HOME="${ov}" _in_runimage "${ov}${dirs}:${base}" bash "${BP}/vendor/cpp-check-libs" /usr/bin/ffmpeg 2>&1)" || rc=$?
    assert_eq "${rc}" "0"
    assert_contains "${out}" "RESULT: no problems found"
}

# ---------------------------------------------------------------------------------------------
# Things that cannot be tested here. They are SKIPPED on purpose so that the report shows the gap.
# ---------------------------------------------------------------------------------------------

test_real_libntgcalls_binary_is_not_available_offline() {
    skip "NOT TESTED: no real libntgcalls binary is available in this offline environment (only fakes are used)"
}

test_real_heroku_dyno_is_not_available() {
    skip "NOT TESTED: no Heroku account, network or dyno is available; the run image is only simulated"
}
