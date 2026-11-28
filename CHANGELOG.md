# Changelog

## Unreleased: FFmpeg runtime fix

Fixes `ffmpeg: error while loading shared libraries: libpulsecommon-16.1.so` on dynos (root cause: libpulse0's private `pulseaudio/`
library directory is located through an absolute `RUNPATH` that does not exist in a slug, and was not on `LD_LIBRARY_PATH`).

* `lib/apt.sh`: `apt::private_lib_dirs` finds such directories from the `RUNPATH`/`RPATH` of the overlay's ELF files; `apt::activate_env` adds them to the build's `LD_LIBRARY_PATH`.
* `lib/runtime.sh`: private directories are registered for `.profile.d/cpp.sh` on every build (also after a cache restore); the library directory list is now one shared function (`runtime::lib_dirs_rel`) used by the profile and the build checks (the generated `LD_LIBRARY_PATH` only gains the private directories described above; the existing runtime, cache and compatibility tests pass unchanged); `ffmpeg`/`ffprobe` from the overlay are inspected for bundling; new `runtime::verify_ffmpeg` checks linkage, unresolved libraries and a real `-version` launch with the runtime library path. `CPP_STRICT_DEPS=1` (default) fails the build on a problem, `0` warns.
* `vendor/cpp-check-libs`: runtime diagnostic command (`heroku run cpp-check-libs ffmpeg`), installed to `.heroku/cpp/bin`; works without `readelf` (falls back to `ldd`), since a run image may not have binutils.
* `bin/compile`: calls the two new steps. No configuration variable was added, renamed or removed; the apt overlay format and cache schema are unchanged.
* Behaviour change to be aware of: builds using `ffmpeg-cli` whose `ffmpeg` cannot start now fail at build time (previously they succeeded and crashed on the dyno). Use `CPP_STRICT_DEPS=0` to restore the old lenient behaviour.
* Tests: new `tests/cases/13_ffmpeg_runtime.sh` (24 passing: 16 mock, 8 real; 2 deliberate skips: real libntgcalls and a real dyno), fake PulseAudio-like and `ffmpeg` packages in `tests/lib/fakerepo.sh`, and `tests/lib/runimage.sh` (simulated run image). Full suite: 208 passed, 0 failed, 8 skipped.
* Not verified: a real Heroku dyno, real libntgcalls, Telegram voice streaming, slug size.

## Documentation update (packaging 1.0.3)

README and BUILD_REPORT now include owner-reported field evidence (one real Heroku deployment of a CMake/libcurl worker) and an explicit
"no guarantee" section. No code changes since 1.0.2 (190 default tests, 185 passed, 0 failed, 5 skipped).

## 1.0.2 (packaging)

Tests restructured: Clang/shellcheck tests moved to `tests/optional/` (`--optional`); per-test time limit; faster suite; host-tool isolation (`hide_tools`).

## 1.0.0

Initial C++ buildpack release: CMake / Make / direct builds, GCC and Clang selection,
C++17/C++20 policy, rootless apt overlay for missing dependencies, dependency registry (OpenSSL, zlib, SQLite3,
libcurl, Boost, nlohmann-json, MongoDB C driver, FFmpeg, libntgcalls), `cpp-launch`, Procfile validation, runtime
library bundling, secret redaction, atomic cache, offline test-suite. See BUILD_REPORT.md for what was verified.
