#!/usr/bin/env bash
# Simulated "run image without PulseAudio's private library directory".
# Usage: unshare -m bash tests/lib/runimage.sh <command> [args...]
#
# Inside a private mount namespace this mounts an empty tmpfs over /usr/lib/<triplet>/pulseaudio, the directory
# in which Debian's libpulse0 keeps libpulsecommon-*.so and which libpulse.so.0 names in its absolute RUNPATH.
# That is exactly the situation on a dyno whose slug does not contain that directory. It needs CAP_SYS_ADMIN
# (root); the tests skip themselves when it is not available. It is a simulation of the failure, NOT a Heroku dyno.
set -euo pipefail
triplet="$(gcc -dumpmachine 2>/dev/null || echo x86_64-linux-gnu)"
dir="/usr/lib/${triplet}/pulseaudio"
if [[ -d "${dir}" ]]; then
    mount -t tmpfs tmpfs "${dir}"
fi
exec "$@"
