# CppGram integration

CppGram is a C++20 Telegram MTProto library. This buildpack supports its dependency set and build style without
modifying CppGram's sources or CMake files.

## Honest status

* **Tested offline:** detection of the dependency set (OpenSSL, zlib, SQLite3, libcurl, Boost, nlohmann-json) from a CMake file;
  that the project's own `CMAKE_CXX_STANDARD 20` is respected and not overridden; installation/relocation/linking of those
  dependencies from a **mock** apt archive; GCC builds; Clang *selection logic* (with a GCC shim); source files unchanged by the build;
  Procfile/worker handling. The test project (`tests/fixtures/cppgram_like`) is a **representative mock**, not the real CppGram.
* **Not tested here:** the real CppGram sources, real CMake, real OpenSSL/zlib/SQLite3/libcurl/Boost libraries, real Clang,
  a real Heroku build. Do not treat this as a compatibility guarantee. Run the checklist below on your own project first.

## Setup

1. Keep your CppGram project's `CMakeLists.txt` as is. Make sure it requests C++20 itself (`set(CMAKE_CXX_STANDARD 20)` or `target_compile_features(... cxx_std_20)`).
2. Add `.cpp-buildpack` (see `examples/cppgram-integration/.cpp-buildpack`):

   ```
   CPP_COMPILER=gcc
   CPP_DEPS=openssl,zlib,sqlite3,curl,boost,nlohmann-json
   CPP_BOOST_COMPONENTS=system
   CPP_CMAKE_TARGETS=my_bot          # optional: build only your bot target
   CPP_EXECUTABLE=my_bot             # optional when the build yields several executables
   CPP_LAUNCH_MODE=supervise
   ```
   Use `CPP_DEPS=auto` (default) to let the buildpack read your `find_package(...)` calls instead.
3. Procfile (a bot is a **worker**, it does not bind a port): `worker: cpp-launch my_bot`
4. Config vars (never commit them): `heroku config:set API_ID=... API_HASH=... BOT_TOKEN=...`
5. `git push heroku main`, then `heroku ps:scale worker=1`.

## Compiler matrix

| Compiler | How | Status |
|---|---|---|
| GCC 13 (heroku-24) | default | exercised in tests on Ubuntu 24.04 / GCC 13.3 (mock deps) |
| Clang | `CPP_COMPILER=clang` | selection logic only (shim). A real Clang run, and the Clang-from-apt overlay, are untested. |

If a CppGram dependency (for example a vendored TgCalls or a custom OpenSSL build) is not in the registry, add Debian
packages with `CPP_APT_PACKAGES` or build them from your own CMake (`add_subdirectory`/`FetchContent` need network access during the build).

## Verification checklist for your project

```bash
export STACK=heroku-24; mkdir -p /tmp/cache /tmp/env
echo -n 'openssl,zlib,sqlite3,curl,boost,nlohmann-json' > /tmp/env/CPP_DEPS
bin/compile /path/to/your/cppgram-project /tmp/cache /tmp/env     # on an Ubuntu 24.04 machine with cmake
HOME=/path/to/your/cppgram-project bash -c 'cd $HOME; for f in .profile.d/*.sh; do source $f; done; ldd .heroku/cpp/bin/my_bot'
```
Look for: "C++20 (project)", all dependencies "found", no "not found" libraries, and your executable in `executables:`.
