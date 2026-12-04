# Troubleshooting

Build logs print the failing command and the last 40 lines of its output. Set `CPP_VERBOSE=1` for the full output. `bin/report` data
(`failure_reason`, `failure_detail`, durations, versions) is available in the build system for failed builds too.

| Symptom / message | Cause and fix |
|---|---|
| `couldn't find any supported C++ project files` (detect) | No `CMakeLists.txt`/`Makefile`/`meson.build`/C++ sources in the repo root (or deeper than 3 path components with no build file). Check spelling, `.gitignore`, `.slugignore`; use `CPP_SOURCE_DIR` if the project is in a subdirectory. |
| `This project uses Meson` | Meson is not supported. Add a `CMakeLists.txt` or `Makefile`. |
| `Invalid configuration. CPP_X must be ...` | A setting failed validation; the message shows allowed values and where it came from (`config var` / `.cpp-buildpack line N`). |
| `The 'heroku-20' stack is no longer supported` | `heroku stack:set heroku-24`. `heroku-22`/`heroku-26` run with an "untested" warning. |
| `C++20 requires gcc 10 or newer` | Old stack. Use heroku-24, `CPP_COMPILER=clang`, or lower the standard in your build files. |
| `CPP_STANDARD=17, but the project's own build files request C++20` | By design the project wins. Edit your CMakeLists/Makefile. |
| `Could not resolve the apt packages: ...` | Package name wrong/unavailable on Ubuntu 24.04, or (for `clang`/`cmake`) no network to the archive. Fix `CPP_APT_PACKAGES` / `CPP_DEPS`. |
| `'apt-get update' failed` | The build has no access to the Ubuntu archive. Heroku builds normally do; check any custom network restrictions. |
| `Downloading packages failed ... pinned version may no longer be available` | `cpp-apt.lock` references a version that left the archive. Delete the lockfile, rebuild, copy the new "Resolved packages" list. |
| `Dependencies are still missing after installation` | The package installed but did not provide the pkg-config module/header. Check the package name; `CPP_STRICT_DEPS=0` continues anyway. |
| CMake: `Could NOT find OpenSSL` etc. | Add the dependency to `CPP_DEPS`; the overlay is on `CMAKE_PREFIX_PATH` and `PKG_CONFIG_PATH`. For other libraries use `CPP_APT_PACKAGES`. |
| `cmake configure failed` / `cmake build failed` | The cause is in the lines shown above the error. Reproduce locally on Ubuntu 24.04. |
| `Shared libraries could not be resolved at build time` | A needed `.so` is missing; install its package (`CPP_APT_PACKAGES`) or link statically. |
| Dyno crashes: `error while loading shared libraries` | `CPP_BUNDLE_LIBS=0`, or a library not visible to `ldd` at build time (dlopen). Add it via `CPP_APT_PACKAGES` and keep bundling on. |
| Dyno: `ffmpeg: error while loading shared libraries: libpulsecommon-16.1.so: cannot open shared object file` | `libpulse0` keeps `libpulsecommon` in a private `pulseaudio/` directory that it finds through an absolute `RUNPATH`; that path does not exist in a slug. Fixed in this buildpack: update the buildpack and redeploy (a cache purge is not required; the fix does not depend on cached content). Then `heroku run cpp-check-libs ffmpeg` should print `RESULT: no problems found`. If it still names a library, read the next row. |
| Build/dyno: `libblas.so.3` or `liblapack.so.3` unresolved for `ffmpeg` | `ffmpeg` needs them transitively (via `libavfilter9` -> `libsphinxbase3t64`). Ubuntu ships the real files in `blas/`/`lapack/` subdirectories and creates the usual names in `postinst` with `update-alternatives`; the buildpack now recreates those links when it unpacks packages. Update the buildpack and redeploy; the first build discards the old package cache automatically. If it persists, send the `Resolved packages` list from the build log. |
| Build: `ffmpeg cannot load all of its shared libraries` | The listed library is not in the slug at all. Add the Debian package that provides it to `CPP_APT_PACKAGES` (`apt-file`/packages.ubuntu.com shows which). `CPP_STRICT_DEPS=0` lets the build continue, but `ffmpeg` will then fail on the dyno. |
| `heroku run cpp-check-libs ffmpeg` says `NOT FOUND on PATH` | `ffmpeg-cli` is not in `CPP_DEPS`, or the process does not source `.profile.d` (use `heroku run`, not a custom entrypoint). |
| Build warning: `ffmpeg was found at ... which belongs to the build image` | The build image has its own `ffmpeg`, so none was installed into the slug. Ship your own copy in the repository (a static build is most portable). |
| `Procfile process 'x' runs './build/y', which does not exist` | Wrong path. Run by name (`worker: cpp-launch y`); executables are on `PATH`. |
| `several executables and none could be chosen automatically` | Set `CPP_EXECUTABLE`. |
| `R10 Boot timeout` | You declared `web:` but the program does not bind `$PORT`. Use `worker:`. |
| `R14 Memory quota exceeded` (build is fine) | Runtime memory; use a larger dyno. For *build* memory problems lower `CPP_JOBS`. |
| `cpp-launch: executable 'x' was not found` (exit 127) | Typo in Procfile / `CPP_EXECUTABLE`. |
| Build "interrupted (SIGTERM)" | Heroku build timeout or cancel. Temporary files are removed and the cache is intact; retry. Reduce build time with `CPP_CMAKE_TARGETS`, fewer dependencies. |
| Secrets visible in output | Only exact values of config vars with secret-looking names are masked. Do not print secrets from your own hooks/programs; never use `BUILDPACK_XTRACE=1` on shared logs. |
| Slug too large | Add a `.slugignore`; keep `CPP_PRUNE_BUILD=1`; `CPP_STRIP=1`; avoid `ffmpeg-cli` unless needed. |

## Diagnosing a library problem on a dyno

```bash
heroku run cpp-check-libs ffmpeg          # linkage, LD_LIBRARY_PATH, unresolved libraries, `ffmpeg -version`
heroku run cpp-check-libs ffmpeg ffprobe ./my_bot
heroku run 'echo $LD_LIBRARY_PATH | tr : "\n"'
heroku run 'ldd $(command -v ffmpeg) | grep "not found"'
```
`cpp-check-libs` also accepts a shared library such as `libntgcalls.so` (it reports `linkage: shared-library` and checks that library's dependencies). Exit status of `cpp-check-libs`: 0 = no problem, 1 = a library is unresolved or the program fails to start, 2 = program not found. It only reads; it changes nothing. It cannot see libraries that a program loads at run time with `dlopen`.

## Reproducing a build locally

```bash
docker run --rm -it -v "$PWD":/src:ro heroku/heroku:24-build bash      # a heroku-24 build image
# inside: copy the buildpack and the app, export STACK=heroku-24, run bin/compile as in INSTALLATION.md
```
(This repository's authors did not run it in that image; see BUILD_REPORT.md.)
