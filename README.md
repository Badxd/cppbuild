# Heroku Buildpack for C++

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Build and run C++17/C++20 applications on Heroku-24. Designed for Telegram bots, native workers and CMake projects.

## Features

- GCC and Clang; CMake, Make and direct compilation.
- Automatic dependency detection, build caching and shared-library bundling.
- Runtime launcher (`cpp-launch`) and graceful shutdown support.
- FFmpeg command-line tools with their PulseAudio runtime libraries resolved inside the slug, verified at build time, and diagnosable on a dyno with `cpp-check-libs`.
- Configurable builds through Heroku config vars or `.cpp-buildpack`.

## Deploy

Use an existing Heroku-24 app with a CMakeLists.txt, Makefile or C++ source files.

```bash
heroku buildpacks:set https://github.com/Badmunda05/heroku-buildpack-cpp
git push heroku main
heroku ps:scale worker=1
heroku logs --tail
```

A worker is generated automatically when no Procfile is provided. Set `CPP_EXECUTABLE` if multiple executables are built. For web apps, set `CPP_PROCESS_TYPE=web` or provide a Procfile.

## FFmpeg and PulseAudio runtime libraries

`CPP_DEPS=...,ffmpeg-cli` installs the Ubuntu `ffmpeg` package into the slug. That binary is dynamically linked. Its `libavdevice`
dependency needs `libpulse.so.0`, which needs `libpulsecommon-*.so`, and Debian keeps that file in a private directory
(`/usr/lib/<arch>/pulseaudio/`) that `libpulse.so.0` finds through an absolute `RUNPATH`. Inside the slug that absolute path does not exist,
so older versions of this buildpack produced a dyno that failed with
`ffmpeg: error while loading shared libraries: libpulsecommon-16.1.so: cannot open shared object file`.

The buildpack now (1) finds such private directories from the `RUNPATH` of the installed libraries and puts them on `LD_LIBRARY_PATH`,
(1b) recreates SONAME links that packages normally make in `postinst` with `update-alternatives` (for example `libblas.so.3`/`liblapack.so.3`, which `ffmpeg` needs transitively),
(2) bundles libraries that exist only on the build image, and (3) **fails the build** (`CPP_STRICT_DEPS=1`, the default) if `ffmpeg` cannot
resolve its libraries or cannot start, naming the missing library. Only the PulseAudio *client library* is installed, never the audio server.
On a dyno, `heroku run cpp-check-libs ffmpeg` prints the same diagnosis. Details: [Music bots](MUSIC_BOT_DEPLOYMENT.md#ffmpeg-runtime-libraries),
[Troubleshooting](TROUBLESHOOTING.md).

## Configuration

| Variable | Default |
|---|---|
| `CPP_COMPILER` | `gcc` |
| `CPP_STANDARD` | `auto` (C++20 if unspecified by project) |
| `CPP_BUILD_SYSTEM` | `auto` |
| `CPP_DEPS` | `auto` |
| `CPP_EXECUTABLE` | Auto-detected |

Keep credentials in Heroku config vars. External libntgcalls downloads require a pinned SHA-256 checksum.

## Verification

- Offline suite, run for the FFmpeg runtime change: **223 passed, 0 failed, 8 skipped** (231 tests; 39 of the passes and 2 of the skips are new FFmpeg/PulseAudio/BLAS tests). The skips are the real-CMake/`jq` tests (those tools are not installed where the suite ran) and two deliberate markers for things that could not be tested: a real `libntgcalls` binary and a real Heroku dyno. See [BUILD_REPORT.md](BUILD_REPORT.md).
- FFmpeg runtime fix: the production error was reproduced with the real Ubuntu 24.04 `ffmpeg` and `libpulse0` in a simulated run image (a mount namespace, **not** a Heroku dyno) and the fix verified there. It has not been run on a real Heroku dyno.
- Heroku deployment confirmed by owner: C++20 Telegram worker started successfully and responded to `/start` (release v110, 25 November 2026).
- Real voice streaming and all dependency/toolchain combinations are not verified. Meson is unsupported.

Run tests with `make test` or `tests/run_tests.sh --optional`.

## Documentation

[Installation](INSTALLATION.md) · [Configuration](CONFIGURATION.md) · [Music bots](MUSIC_BOT_DEPLOYMENT.md) · [CppGram](CPPGRAM_INTEGRATION.md) · [Troubleshooting](TROUBLESHOOTING.md) · [Test report](BUILD_REPORT.md)

## License

[MIT](LICENSE) · [Third-party license](LICENSE.upstream) · [Notice](NOTICE)

Maintained by [@badmunda05](https://github.com/Badmunda05).
