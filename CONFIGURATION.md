# Configuration

Settings can come from four places. Later sources override earlier ones:

1. built-in default
2. `.cpp-buildpack` in the app root (`KEY=VALUE` lines, `#` comments, optional quotes)
3. environment variable (e.g. set by an earlier buildpack)
4. Heroku **config var** (`heroku config:set KEY=VALUE`)

Every value is validated. An invalid value stops the build with the offending key, the allowed values and the
source. Unknown keys in `.cpp-buildpack` are an error; unknown `CPP_*` config vars produce a warning (typo check).
Only non-default `CPP_*`/`NTGCALLS_*` settings are printed to the build log; `NTGCALLS_URL` is shown as `<set>`.

## Toolchain and standard

| Setting | Values (default) | Meaning |
|---|---|---|
| `CPP_COMPILER` | `auto`\|`gcc`\|`clang` (`auto` = gcc) | `clang` uses the stack's Clang if present, otherwise installs `clang` from the Ubuntu archive. |
| `CPP_STANDARD` | `auto`\|`17`\|`20` (`auto`) | Used **only when the project does not request a standard itself**. `auto` means C++20 (C++17 if the compiler is too old). A conflicting project setting wins, with a warning. C++23 cannot be selected here (by design); a project whose own build files request C++23 (`-std=c++23`, `CMAKE_CXX_STANDARD 23`) is built with it. |
| `CPP_BUILD_TYPE` | `Release`\|`Debug`\|`RelWithDebInfo`\|`MinSizeRel` (`Release`) | CMake build type / direct-compile optimisation level. |
| `CPP_JOBS` | `auto` or 1-64 (`auto` = min(cores, 4)) | Parallel jobs. Kept low by default to avoid exhausting build-dyno memory. |
| `CPP_REPRODUCIBLE` | `0`\|`1` (`1`) | Adds `-ffile-prefix-map` (strips the random build directory), `ZERO_AR_DATE=1`, and `SOURCE_DATE_EPOCH` from Git if available. Makefiles that *assign* (not append) `CXXFLAGS` can drop these flags. |
| `CPP_EXTRA_CFLAGS` / `CPP_EXTRA_CXXFLAGS` / `CPP_EXTRA_LDFLAGS` | restricted characters (empty) | Appended to `CFLAGS`/`CXXFLAGS`/`LDFLAGS`. |

## Build system

| Setting | Values (default) | Meaning |
|---|---|---|
| `CPP_BUILD_SYSTEM` | `auto`\|`cmake`\|`make`\|`meson`\|`direct` (`auto`) | `auto` order: CMakeLists.txt, meson.build (unsupported), Makefile, C++ sources (direct). `meson` always errors with an explanation. |
| `CPP_SOURCE_DIR` | relative path (`.`) | Project location inside the repository. |
| `CPP_BUILD_DIR_NAME` | directory name (`build`) | CMake binary dir / direct output dir (inside the app, so `./build/<exe>` works in a Procfile). |
| `CPP_GENERATOR` | `auto`\|`ninja`\|`make` (`auto`) | `auto` uses Ninja if already installed, else Unix Makefiles. `ninja` installs `ninja-build` if missing. |
| `CPP_CMAKE_ARGS` | `-DNAME=value ...` (empty) | Extra configure arguments. Passed as separate words, never through a shell. Allowed: letters, digits, `_@%+=:,./;-` and spaces. |
| `CPP_CMAKE_TARGETS` | target names (all) | Passed as `--target X` each. |
| `CPP_CMAKE_INSTALL` | `auto`\|`0`\|`1` (`auto`) | `auto` runs `cmake --install` into `.heroku/cpp/install` when the project has `install()` rules. |
| `CPP_BUILD_TESTS` | `0`\|`1` (`0`; `1` in `bin/test-compile`) | `0` adds `-DBUILD_TESTING=OFF`. |
| `CPP_MAKE_ARGS`, `CPP_MAKE_TARGETS` | restricted (empty) | Extra `make` variables / targets. |
| `CPP_PRUNE_BUILD` | `0`\|`1` (`1`) | Remove `CMakeFiles/`, `*.o`, `*.a`, `*.d`, `CMakeCache.txt` from the build dir after the build. |
| `CPP_STRIP` | `0`\|`1` (`0`) | `strip --strip-unneeded` on executables and built shared libraries. |

## Dependencies

| Setting | Values (default) | Meaning |
|---|---|---|
| `CPP_DEPS` | `auto`\|`none`\|comma list (`auto`) | Names: `openssl zlib sqlite3 curl boost nlohmann-json mongoc ffmpeg ffmpeg-cli ntgcalls`. `auto` scans CMake/Make files and sources for `find_package`, `pkg_check_modules`, `#include`, `-l` flags. |
| `CPP_BOOST_COMPONENTS` | e.g. `system,thread` | Installs `libboost-<name>-dev` for components that are missing. With `auto`, `Boost::x`, `-lboost_x` and `find_package(Boost COMPONENTS ...)` are scanned. |
| `CPP_APT_PACKAGES` | Debian package names, space/comma separated, max 40 | Extra packages; `name=version` allowed. |
| `CPP_STRICT_DEPS` | `0`\|`1` (`1`) | Fail if a selected dependency is still missing after installation. With `ffmpeg-cli` it also fails the build when `ffmpeg`/`ffprobe` cannot resolve a shared library or cannot start (`-version`); with `0` the same findings are printed as warnings and recorded in the build data (`ffmpeg_unresolved_libs`). |
| `CPP_APT_LOCKFILE` | `auto`\|`0`\|`1` (`auto`) | Use `cpp-apt.lock` (lines `package=version`, the complete closure) when present; `1` makes it mandatory. |
| `NTGCALLS_DIR` | relative path | Directory in your repo containing `ntgcalls.h` and `libntgcalls*.so/.a`. |
| `NTGCALLS_URL` + `NTGCALLS_SHA256` | `https://...` + 64 hex | Checksum-verified download (`.tar.gz/.tgz/.tar.xz/.tar.bz2/.tar/.zip`); archives with absolute or `..` paths are rejected; extracted copy is cached by checksum. URL without checksum is an error. |

Package mapping: `openssl`→`libssl-dev`, `zlib`→`zlib1g-dev`, `sqlite3`→`libsqlite3-dev`, `curl`→`libcurl4-openssl-dev`,
`boost`→`libboost-dev`, `nlohmann-json`→`nlohmann-json3-dev`, `mongoc`→`libmongoc-dev libbson-dev`,
`ffmpeg`→`libavcodec-dev libavformat-dev libavutil-dev libswresample-dev libswscale-dev`, `ffmpeg-cli`→`ffmpeg`.
A package is only downloaded if its pkg-config module / header / binary is not already on the stack image.
These names are standard Ubuntu 24.04 names but **were not re-verified against the live archive** during development (no network).

### FFmpeg runtime libraries (`ffmpeg-cli`)

No new configuration variables were added; existing ones keep their meaning.

* The `ffmpeg` binary from the Ubuntu package is **dynamically linked**; its libraries are installed in the overlay together with it.
* Libraries that keep companions in a private directory and find them via an absolute `RUNPATH` (for example `libpulse0` →
  `/usr/lib/<arch>/pulseaudio/libpulsecommon-*.so`) are detected automatically from the overlay's ELF files. Their directories are added to
  `LD_LIBRARY_PATH` through `.profile.d/cpp.sh` (always relative to `$HOME`, never to a build path) and to the build's own environment.
* Libraries that packages expose through `update-alternatives` (for example `libblas.so.3`, `liblapack.so.3`) are linked as relative symlinks inside the overlay when the packages are unpacked (maintainer scripts are never run; their `update-alternatives --install` lines are read).
* Libraries the build image has but the overlay does not are bundled into `.heroku/cpp/lib` unless `CPP_BUNDLE_LIBS=0`.
* After bundling, the build runs `ffmpeg -version` (and `ffprobe` if present) with the **runtime** `LD_LIBRARY_PATH` and runs `ldd`; see `CPP_STRICT_DEPS`.
* `ffmpeg` found on the *build image* (not in the slug) is reported with a warning: the run image is not guaranteed to have it.
* Only `libpulse0` (client library) is installed; recommended packages such as the `pulseaudio` server are never installed (`APT::Install-Recommends=false`).
* A statically linked `ffmpeg` is recognised (no library checks needed). The buildpack does not download one; see MUSIC_BOT_DEPLOYMENT.md.
* On a dyno: `cpp-check-libs [program...]` (default `ffmpeg`) reports linkage, `LD_LIBRARY_PATH`, unresolved libraries and where they are in the slug. Exit 0 = fine, 1 = problem, 2 = not found.

### How packages are installed (no root)

`apt-get update` against private state dirs → `apt-get -s install` to resolve the closure → `apt-get download`
(signature/hash verified by apt; no unauthenticated option is ever passed) → `dpkg-deb -x` into
`.heroku/cpp/apt/root` → `.pc` files are rewritten to the overlay, dangling `.so` dev symlinks re-pointed at the system
copy, docs removed. Core system packages (`libc6`, `libgcc-s1`, `dpkg`, `bash`, ...) are **never** overlaid.
The resolved list is printed ("copy into cpp-apt.lock to pin these exact versions"). Pinned versions that disappeared from
the archive fail the build with a clear message.

## Runtime

| Setting | Values (default) | Meaning |
|---|---|---|
| `CPP_EXECUTABLE` | file name (auto) | Which built executable is the default process. Required when several are produced; an error if it is not produced. Test-like names (`test_*`, `*_tests`, `bench*`) are never chosen automatically. |
| `CPP_PROCESS_TYPE` | `worker` (default), `web`, ... | Process type of the default process when there is no Procfile. |
| `CPP_RUN_ARGS` | restricted (empty) | Arguments for the default process; `${VAR}` references are expanded at runtime (e.g. `--port ${PORT}`). |
| `CPP_LAUNCH_MODE` | `exec`\|`supervise` (`exec`) | `exec`: the program receives SIGTERM directly. `supervise`: `cpp-launch` forwards SIGTERM/SIGINT, waits `CPP_SHUTDOWN_TIMEOUT` seconds, then SIGKILL, and propagates the exit status. |
| `CPP_SHUTDOWN_TIMEOUT` | 1-30 (`25`) | Grace period in `supervise` mode (Heroku kills 30 s after SIGTERM). Also overridable at runtime. |
| `CPP_BUNDLE_LIBS` | `auto`\|`0`\|`1` (`auto` = `1`) | Copy shared libraries that resolve **outside** the slug (found with `ldd`) into `.heroku/cpp/lib`; glibc libraries are never copied. `0` only lists them. |
| `CPP_WEB_CONCURRENCY` | `0`\|`1` (`0`) | Install the boot script that sets `WEB_CONCURRENCY` from memory/CPU (opt-in). |
| `CPP_BUILD_ENV_VARS` | comma list of names | Config vars made visible to the **build** (secrets are not passed to the build by default). Reserved names (`PATH`, `LD_*`, `CC`, ...) are refused. |
| `CPP_VERBOSE` | `0`\|`1` (`0`) | Stream full build output. |
| `BUILDPACK_XTRACE` | `1` | Shell trace (env var only; **not** secret-redacted; a warning is printed). |

## Files and hooks

* `Procfile` — honoured by Heroku. The buildpack validates it (warnings only): malformed lines, CRLF endings, missing binaries, unknown commands, and reminds you that `web` must bind `$PORT`.
* `bin/pre_compile` / `bin/post_compile` — optional hooks in your repo (before project detection / after the build). Output is secret-redacted; config vars are visible to hooks.
* `cpp-apt.lock`, `.cpp-buildpack`, `.slugignore`.

## Runtime environment written to `.profile.d/cpp.sh`

`PATH` gains `.heroku/cpp/bin` (every built executable plus `cpp-launch`), `.heroku/cpp/install/bin`, overlay `usr/bin`.
`LD_LIBRARY_PATH` gains install libs, overlay libs, bundled libs and every directory with a built `.so`. Also
`CPP_BUILDPACK_HOME`, `CPP_LAUNCH_MODE`, `CPP_SHUTDOWN_TIMEOUT`.

## Secrets

Values of config vars whose *name* contains `TOKEN`, `SECRET`, `PASSWORD`, `PRIVATE`, `CREDENTIAL`, `API_KEY`, `API_HASH`,
`DATABASE`, `SESSION`, `AUTH`, or ends in `_KEY`, `_HASH`, `_URI`, `_URL` (6+ characters) are masked as `[REDACTED]` in hook
and build output, and `scheme://user:password@host` credentials are always masked. Redaction is exact-match based: a
program that *transforms* a secret before printing it (base64, truncation) is not caught.
