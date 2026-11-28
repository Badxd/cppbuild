#!/usr/bin/env bash
# Helpers for the tests that use the REAL Ubuntu packages installed on the machine running the suite
# (ffmpeg, libpulse0, libblas3, liblapack3) in a SIMULATED run image (tests/lib/runimage.sh).
# Sourced by tests/cases/13_ffmpeg_runtime.sh and tests/cases/14_apt_alternatives.sh.

REAL_TRIPLET="x86_64-linux-gnu"

real_ffmpeg_tools_or_skip() {
    command -v dpkg >/dev/null 2>&1 || skip "dpkg is not available"
    dpkg -s ffmpeg >/dev/null 2>&1 || skip "the Ubuntu ffmpeg package is not installed on this machine"
    [[ -x /usr/bin/ffmpeg && -x /usr/bin/ffprobe ]] || skip "/usr/bin/ffmpeg and /usr/bin/ffprobe are required"
    [[ "$(head -c 4 /usr/bin/ffmpeg | od -An -c | tr -d ' ')" == "177ELF" ]] || skip "/usr/bin/ffmpeg is not an ELF executable"
}

real_runimage_or_skip() {
    [[ "$(id -u)" == "0" ]] || skip "needs root for a private mount namespace (simulated run image)"
    unshare -m true 2>/dev/null || skip "mount namespaces are not available here"
    local pkg
    for pkg in libpulse0 libblas3 liblapack3; do
        dpkg -s "${pkg}" >/dev/null 2>&1 || skip "${pkg} is not installed on this machine"
    done
    [[ -f "/usr/lib/${REAL_TRIPLET}/pulseaudio/libpulsecommon-16.1.so" ]] || skip "this libpulse0 does not use libpulsecommon-16.1.so"
    [[ -f "/usr/lib/${REAL_TRIPLET}/blas/libblas.so.3" && -f "/usr/lib/${REAL_TRIPLET}/lapack/liblapack.so.3" ]] \
        || skip "this system does not keep BLAS/LAPACK in blas/ and lapack/ subdirectories"
}

# Builds an overlay from the REAL files of libpulse0, libblas3 and liblapack3: each package is repacked into a .deb
# together with its REAL maintainer scripts, unpacked with `dpkg-deb -x` exactly like apt::install does, and (unless
# "noalt" is given) the buildpack's own apt::apply_alternatives is run on the .deb files.
# Usage: real_runtime_overlay <dest> [noalt]      (needs load_libs)
real_runtime_overlay() {
    local dest="${1}" mode="${2:-}" pkg st f arch
    local -a debs=()
    arch="$(dpkg --print-architecture)"
    mkdir -p "${T}/realdebs" "${dest}"
    for pkg in libpulse0 libblas3 liblapack3; do
        st="${T}/real-st-${pkg}"
        mkdir -p "${st}/DEBIAN"
        while IFS= read -r f; do
            [[ -f "${f}" || -L "${f}" ]] || continue
            mkdir -p "${st}$(dirname "${f}")"
            cp -a "${f}" "${st}${f}"
        done < <(dpkg -L "${pkg}" | grep -E '\.so')
        for f in "/var/lib/dpkg/info/${pkg}:${arch}.postinst" "/var/lib/dpkg/info/${pkg}.postinst"; do
            if [[ -f "${f}" ]]; then cp "${f}" "${st}/DEBIAN/postinst"; chmod 755 "${st}/DEBIAN/postinst"; break; fi
        done
        printf 'Package: %s\nVersion: 1\nArchitecture: %s\nMaintainer: test <test@example.invalid>\nDescription: repacked from installed files for tests\n' \
            "${pkg}" "${arch}" >"${st}/DEBIAN/control"
        dpkg-deb --build --root-owner-group "${st}" "${T}/realdebs/${pkg}.deb" >/dev/null
        dpkg-deb -x "${T}/realdebs/${pkg}.deb" "${dest}"
        debs+=("${T}/realdebs/${pkg}.deb")
    done
    if [[ "${mode}" != "noalt" ]]; then
        apt::apply_alternatives "${dest}" "${debs[@]}" >/dev/null
    fi
}

# Run a command inside the simulated run image with the given LD_LIBRARY_PATH.
# Usage: in_runimage <ld-library-path> <command...>
in_runimage() {
    local ld="${1}"
    shift
    unshare -m bash "${REPO_ROOT}/tests/lib/runimage.sh" env LD_LIBRARY_PATH="${ld}" "$@"
}

# Colon separated overlay library path as the buildpack computes it (standard directory + private directories).
# Usage: real_overlay_ld <overlay-root>      (needs load_libs)
real_overlay_ld() {
    local ov="${1}" entry out="${1}/usr/lib/${REAL_TRIPLET}"
    while IFS= read -r entry; do
        [[ -n "${entry}" ]] && out="${ov}${entry}:${out}"
    done < <(apt::private_lib_dirs "${ov}")
    printf '%s' "${out}"
}
