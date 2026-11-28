#!/usr/bin/env bash
# Simulated "run image that lacks PulseAudio's private library directory and the BLAS/LAPACK libraries".
# Usage: unshare -m bash tests/lib/runimage.sh <command> [args...]
#
# Inside a private mount namespace this mounts an empty tmpfs over
#   /usr/lib/<triplet>/pulseaudio  where Debian's libpulse0 keeps libpulsecommon-*.so (found through an absolute RUNPATH)
#   /usr/lib/<triplet>/blas        where libblas3 keeps the real libblas.so.3 (the loader-visible name is only an
#   /usr/lib/<triplet>/lapack      update-alternatives link, which then dangles)
# That is the situation on a dyno whose slug does not provide those files. It needs CAP_SYS_ADMIN (root); the tests
# skip themselves when it is not available. It is a simulation of the failure, NOT a Heroku dyno.
set -euo pipefail
triplet="$(gcc -dumpmachine 2>/dev/null || echo x86_64-linux-gnu)"
for sub in pulseaudio blas lapack; do
    dir="/usr/lib/${triplet}/${sub}"
    if [[ -d "${dir}" ]]; then
        mount -t tmpfs tmpfs "${dir}"
    fi
done
exec "$@"
