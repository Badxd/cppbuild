# Heroku Buildpack for C++

[![CI](https://github.com/Badmunda05/heroku-buildpack-cpp/actions/workflows/ci.yml/badge.svg)](https://github.com/Badmunda05/heroku-buildpack-cpp/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Build and run C++ applications on Heroku-24: Telegram bots, native workers and CMake projects.

## Quick start

```bash
heroku buildpacks:set https://github.com/Badmunda05/heroku-buildpack-cpp
git push heroku main
heroku ps:scale worker=1
```

Works with a `CMakeLists.txt`, a `Makefile` or plain C++ sources. Without a `Procfile` a `worker` process is generated; set `CPP_EXECUTABLE` if several programs are built, or `CPP_PROCESS_TYPE=web` for a web app.

## Features

- GCC or Clang; CMake, Make or direct compilation; C++17 and C++20, plus C++23 when the project itself requests it.
- Dependency detection (OpenSSL, zlib, SQLite3, libcurl, Boost, nlohmann-json, MongoDB C driver, FFmpeg, libntgcalls) with build caching and shared-library bundling.
- FFmpeg CLI that works inside a slug: PulseAudio and BLAS/LAPACK runtime libraries are resolved, verified at build time, and diagnosable with `heroku run cpp-check-libs ffmpeg`.
- Graceful shutdown launcher, secret redaction, and checksum-verified downloads only.

## Configuration

| Variable | Default | Purpose |
|---|---|---|
| `CPP_COMPILER` | `auto` | `gcc` or `clang` |
| `CPP_STANDARD` | `auto` | `17` or `20` when the project does not choose; `auto` is C++20 |
| `CPP_BUILD_SYSTEM` | `auto` | `cmake`, `make`, `direct` |
| `CPP_DEPS` | `auto` | Comma-separated dependencies, e.g. `openssl,zlib,ffmpeg-cli` |
| `CPP_EXECUTABLE` | auto | Program the default worker runs |
| `CPP_STRICT_DEPS` | `1` | Fail the build when a dependency cannot be used |

All options: [CONFIGURATION.md](CONFIGURATION.md). Keep credentials in Heroku config vars.

## Status

Offline suite (318 tests, real GCC and ELF tooling): **309 passed, 0 failed, 9 skipped**. Function coverage 100%, estimated line coverage 92.8%. The skips are not passes: 6 need CMake and 1 needs Clang (not installable where the suite was run; CI runs them), and 2 need a live Heroku dyno or a real libntgcalls.

Verified on a real Heroku app by the repository owner: the build, `heroku run cpp-check-libs ffmpeg` (`RESULT: no problems found`) and music-bot streaming in a Telegram voice chat. The CI workflow and the live checks in `tests/live/` are written but not yet run; [VERIFICATION.md](VERIFICATION.md) shows how to run them and collect the results. Details and limits: [BUILD_REPORT.md](BUILD_REPORT.md).

## Development

```bash
make test       # full suite (tests/run_tests.sh --optional adds Clang/CMake/ShellCheck tests)
make lint       # bash -n, bug-class scan, ShellCheck when installed
make coverage   # approximate xtrace-based coverage
```

CI (`.github/workflows/ci.yml`) runs lint, the suite with every tool installed, and coverage.

## Documentation

[Installation](INSTALLATION.md) · [Configuration](CONFIGURATION.md) · [Music bots](MUSIC_BOT_DEPLOYMENT.md) · [CppGram](CPPGRAM_INTEGRATION.md) · [Troubleshooting](TROUBLESHOOTING.md) · [Verification](VERIFICATION.md) · [Changelog](CHANGELOG.md) · [Test report](BUILD_REPORT.md)

## License

[MIT](LICENSE) · [Third-party license](LICENSE.upstream) · [Notice](NOTICE) · Maintained by [@badmunda05](https://github.com/Badmunda05).
