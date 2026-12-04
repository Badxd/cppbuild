## V6 corrective update

- Restore executable script modes in CI and distribution.
- Accept readable shared libraries without execute permission in cpp-check-libs; regression test uses mode 600.
- Record owner-supplied runtime evidence and distinguish historical results from fresh tests.

# Changelog

## Unreleased: production-readiness audit and verification tooling (2026-12-01)

Environment: Ubuntu 24.04, GCC 13.3, no network (so no `cmake`, `clang`, `jq`, ShellCheck or kcov could be installed). Result: 309 passed, 0 failed, 9 skipped of 318 tests; function coverage 100% (144/144), estimated line coverage 92.8% (it was 88.6% before this round).

Fixed
* A build directory containing whitespace or shell metacharacters broke the compiler command line (`-ffile-prefix-map=<dir>=.` was split). The mapping is now skipped, with a notice, for such paths. Heroku's `/tmp/build_<id>` is unaffected.
* A libntgcalls archive that cannot be extracted (corrupt, or a symlink-then-write attack) ended in an internal-error stack trace. It now fails with a clear message, records `ntgcalls::extract-failed`, and leaves nothing installed.
* `cpp-check-libs` reported shared libraries (such as libntgcalls) as "static". It now says `shared-library` and checks their dependencies.
* An unused variable in `apt::link_compiler_names` (a ShellCheck SC2034 finding); two unguarded `rm -rf`/test expressions in `lib/cache.sh`.

Correction: the first round's tar/zip symlink-escape regression tests used a URL without an archive extension, so the build stopped at "Unsupported archive type" and never reached extraction; they passed without testing what they claimed. The coverage analysis exposed this. They now require the extraction error, and benign-archive positive controls prove archives install normally.

Tests (+71, now 318): `15_audit_matrix` (real GCC with C++17/20/23, static and dynamic linking, CMake and Clang tests that run where those tools exist), `16_security`, `17_unit_helpers`, `18_branches` (config validation, build-system and toolchain edge cases, `-std` aliases, `SOURCE_DATE_EPOCH` from git, FFmpeg verification messages, executable selection, apt and cache edge cases, the error trap), `19_vendor_scripts` (`WEB_CONCURRENCY`, the launcher's forced-kill timer, `cpp-check-libs`), `20_live_script` (the live-check script against a mock CLI). Mutation checks confirmed that representative tests fail when the code they guard is removed.

Tooling and CI
* `.github/workflows/ci.yml`: lint (with ShellCheck annotations, a job summary and an auto-fix patch artifact), the full suite with every dependency installed, a gate that fails on any failure or unexpected skip, and coverage. Not yet run on GitHub.
* `tests/live/heroku_live_check.sh`: real-dyno checks through the Heroku CLI (FFmpeg libraries and pipeline, libntgcalls dependencies, loader errors in logs, process status, and a recorded manual Telegram step). Not yet run against Heroku.
* `tests/tools/`: `check_results.sh`, `summarize_results.sh`, `import_evidence.sh`, `evidence_section.sh`, `lint_scan.py` (now also detects unused local variables), and coverage that lists uncovered lines. `make evidence` regenerates the report from imported results. `VERIFICATION.md` documents it all.
* Unchanged on purpose: `CPP_STANDARD` accepts only `auto|17|20` (a project that requests C++23 itself is built with it); dead helpers were kept and unit-tested; the verified FFmpeg/PulseAudio/BLAS fixes are untouched.

## Unreleased: FFmpeg runtime fix, part 2 (libblas.so.3 / liblapack.so.3)

After the PulseAudio fix, the build-time verification correctly reported `libblas.so.3` and `liblapack.so.3` as unresolved.

* Cause: on Ubuntu 24.04 `ffmpeg` needs them *transitively* (`ffmpeg` -> `libavfilter9` -> `libsphinxbase3t64` -> `liblapack3` -> `libblas3`), so the apt closure already contains both packages and they were already unpacked into the overlay. But `libblas3`/`liblapack3` ship the real files in `blas/` and `lapack/` subdirectories and let their `postinst` create the loader-visible names with `update-alternatives --install`. The overlay is unpacked with `dpkg-deb -x`, which never runs maintainer scripts, so the names did not exist. Adding packages to the `ffmpeg-cli` mapping would therefore not have helped. `apt::prune_overlay` is not involved (it removes only docs, man pages, `/var`, `/etc/apt`).
* `lib/apt.sh`: new `apt::alternatives_from_deb` (reads, never executes, the `update-alternatives --install <link> <name> <path> <priority>` lines of a package's `postinst`) and `apt::apply_alternatives` (creates those shared-library links inside the overlay as relative symlinks; highest priority wins; never overwrites; only `/usr/lib` and `/lib` `.so` links, no variables, quotes or `..`; skips links whose target is not in the overlay). Called from `apt::install` after unpacking. Nothing about an architecture or a particular library is hardcoded: the paths come from the packages. It also fixes any other package that relies on the same mechanism, and `*-dev` `libfoo.so` links declared that way.
* `APT_SCHEMA_VERSION` 1 -> 2: overlays cached by the previous version lack these links and would otherwise be reused (the package set is unchanged, so the old fingerprint still matched). The first build after updating therefore reinstalls the packages; the log says `Discarding cache since: The set of system packages to install has changed`.
* `lib/runtime.sh`, `vendor/cpp-check-libs`: when `libblas`/`liblapack` are unresolved the messages explain the `update-alternatives` mechanism.
* Unchanged: strict verification, the PulseAudio private-directory fix, `ffmpeg` *and* `ffprobe` verification, `CPP_*` variables, lockfile format and version resolution.
* Tests: new `tests/cases/14_apt_alternatives.sh` (15 tests: 9 mock, 6 real), shared real-package helpers in `tests/lib/realpkgs.sh`, fake `libfakeblas3`/`libfakelapack3` packages and an `ffprobe` double in `tests/lib/fakerepo.sh`; the simulated run image (`tests/lib/runimage.sh`) now also hides the system `blas/` and `lapack/` directories. Full suite: 223 passed, 0 failed, 8 skipped.
* Owner verification (screenshots, one application): `cpp-check-libs ffmpeg` on a dyno printed `RESULT: no problems found` and the bot streamed in a Telegram voice chat; see BUILD_REPORT.md section 6g. Not shown: `ffprobe` on the dyno, the build log, slug size.
* Not verified by the test suite: a real Heroku dyno. Whether the heroku-24 build image's dpkg status already lists `libblas3`/`liblapack3` could not be checked (the failing `ldd` shows the names were not resolvable there). More unresolved libraries could appear after these two.

## Unreleased: FFmpeg runtime fix

Fixes `ffmpeg: error while loading shared libraries: libpulsecommon-16.1.so` on dynos (root cause: libpulse0's private `pulseaudio/`
library directory is located through an absolute `RUNPATH` that does not exist in a slug, and was not on `LD_LIBRARY_PATH`).

* `lib/apt.sh`: `apt::private_lib_dirs` finds such directories from the `RUNPATH`/`RPATH` of the overlay's ELF files; `apt::activate_env` adds them to the build's `LD_LIBRARY_PATH`.
* `lib/runtime.sh`: private directories are registered for `.profile.d/cpp.sh` on every build (also after a cache restore); the library directory list is now one shared function (`runtime::lib_dirs_rel`) used by the profile and the build checks (the generated `LD_LIBRARY_PATH` only gains the private directories described above; the existing runtime, cache and compatibility tests pass unchanged); `ffmpeg`/`ffprobe` from the overlay are inspected for bundling; new `runtime::verify_ffmpeg` checks linkage, unresolved libraries and a real `-version` launch with the runtime library path. `CPP_STRICT_DEPS=1` (default) fails the build on a problem, `0` warns.
* `vendor/cpp-check-libs`: runtime diagnostic command (`heroku run cpp-check-libs ffmpeg`), installed to `.heroku/cpp/bin`; works without `readelf` (falls back to `ldd`), since a run image may not have binutils.
* `bin/compile`: calls the two new steps. No configuration variable was added, renamed or removed; the apt overlay format and cache schema are unchanged.
* Behaviour change to be aware of: builds using `ffmpeg-cli` whose `ffmpeg` cannot start now fail at build time (previously they succeeded and crashed on the dyno). Use `CPP_STRICT_DEPS=0` to restore the old lenient behaviour.
* Tests: new `tests/cases/13_ffmpeg_runtime.sh` (24 passing: 16 mock, 8 real; 2 deliberate skips: real libntgcalls and a real dyno), fake PulseAudio-like and `ffmpeg` packages in `tests/lib/fakerepo.sh`, and `tests/lib/runimage.sh` (simulated run image). Full suite: 208 passed, 0 failed, 8 skipped.
* Not verified by the test suite: a real Heroku dyno, real libntgcalls, Telegram voice streaming, slug size (the owner later confirmed the dyno check and streaming for one application; see the part 2 entry).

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
