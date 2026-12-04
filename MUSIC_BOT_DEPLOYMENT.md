# Music-bot deployment

Optional support for a Telegram music bot: `libntgcalls`, FFmpeg, MongoDB (C driver) and a Telegram bot **worker** process.

## Honest status

| Item | Status |
|---|---|
| libntgcalls located (header + library), checksum-verified download, safe archive extraction, cache by checksum, library path at runtime, unresolved `ldd` dependencies reported | tested offline with a **fake** `libntgcalls.so` built by the test |
| FFmpeg / MongoDB package mapping and the "missing from archive" error path | mapping tested; real packages **not** installed or compiled against |
| FFmpeg CLI runtime libraries, PulseAudio private-directory handling, build-time verification, `cpp-check-libs`, cache restoration, slug relocation | tested with a **mock** apt archive (fake `ffmpeg` + fake PulseAudio-like libraries) **and** with the **real** Ubuntu 24.04 `ffmpeg`/`libpulse0` in a *simulated* run image (see below) |
| Real FFmpeg reads a media file, decodes it to PCM, encodes Opus and decodes it again, after the runtime library setup | tested (real), offline, in the simulated run image |
| Real `libntgcalls` finding its own dependencies | **NOT tested by the suite** (no real binary available; only a fake was used). The owner reports the bot streams in a Telegram voice chat with the real library (screenshot) |
| A real Heroku dyno | **NOT tested by the suite** (the run image is only simulated). Verified by the owner on one app: `heroku run cpp-check-libs ffmpeg` -> `RESULT: no problems found` (screenshot). `ffprobe`, slug size and long-run stability were not shown |
| Worker lifecycle: no port binding, SIGTERM forwarding/escalation, exit codes | tested with a real C++ mock worker |
| **Real voice streaming / calls / Telegram connectivity** | **NOT tested and NOT claimed.** A successful build only means dependencies resolved. |

No test uses Telegram credentials or the network.

## Files

* `.cpp-buildpack`, `Procfile`, `app.json`: `examples/music-bot-deployment/`
* Procfile: `worker: cpp-launch music_bot`

## libntgcalls (never downloaded unverified)

The buildpack does not ship or fetch libntgcalls on its own. Pick one:

```
# (a) vendored in your repository (recommended; no network at build time)
NTGCALLS_DIR=vendor/ntgcalls            # must contain ntgcalls.h and libntgcalls*.so or .a somewhere below

# (b) pinned download; the checksum is mandatory
NTGCALLS_URL=https://<host>/<path>/ntgcalls-linux-x86_64.tar.gz
NTGCALLS_SHA256=<output of sha256sum for that exact file>
```
Obtain the file from the library's official releases, verify it yourself, then record its checksum. The buildpack
reports shared-library dependencies of `libntgcalls*.so` that are missing at load time (`ldd`); this is a dependency
presence check, not a functional test. Add the packages it names with `CPP_APT_PACKAGES`.
The library's own requirements (glibc version, extra system libraries) are determined by how it was built; the buildpack cannot know them.

## Verifying a deployment

Run the live checks described in [VERIFICATION.md](VERIFICATION.md): `bash tests/live/heroku_live_check.sh -a <app>` checks FFmpeg, libntgcalls' shared libraries, loader errors in the logs and process status on a real dyno, and records the manual Telegram step. It proves dependency resolution, not audio quality.

## FFmpeg runtime libraries

**Symptom this fixes**
```
ffmpeg: error while loading shared libraries: libpulsecommon-16.1.so: cannot open shared object file: No such file or directory
```
**Cause.** `CPP_DEPS=...,ffmpeg-cli` unpacks the Ubuntu `ffmpeg` package into `.heroku/cpp/apt/root`. `ffmpeg` links `libavdevice`, which needs
`libpulse.so.0`; that library needs `libpulsecommon-16.1.so`, which Debian installs in `/usr/lib/<arch>/pulseaudio/` and which `libpulse.so.0`
locates through the absolute `RUNPATH` `/usr/lib/<arch>/pulseaudio`. That directory does not exist on a dyno, and the buildpack used to export
only the overlay's three standard library directories, so the loader found `libpulse.so.0` but not its companion. Nothing checked the overlay's
`ffmpeg` at build time, so the build still succeeded.

**What the buildpack does now**

1. Scans the ELF files of the overlay for absolute `RUNPATH`/`RPATH` entries under `/usr/lib` or `/lib` that exist inside the overlay
   (`$ORIGIN` entries, standard directories and anything with `..` are ignored) and adds them to `LD_LIBRARY_PATH` at build time and, via
   `.profile.d/cpp.sh`, at runtime. This is not specific to PulseAudio; any package with the same layout is handled. It runs on every build,
   so a cache hit behaves like a fresh install.
2. Recreates the loader-visible names that packages normally create in their `postinst` with `update-alternatives` (`libblas.so.3`, `liblapack.so.3`): the maintainer scripts never run in a rootless unpack, and these packages keep the real files in `blas/`/`lapack/` subdirectories. The scripts are only *read*; only `.so` links under `/usr/lib`/`/lib` are applied, as relative symlinks, without overwriting anything.
3. Bundles libraries that resolve only on the build image (`CPP_BUNDLE_LIBS`, default `auto`); `ffmpeg` and `ffprobe` from the overlay are now inspected too.
4. Verifies `ffmpeg`/`ffprobe` with the runtime `LD_LIBRARY_PATH`: dynamic or static, unresolved libraries (`ldd`), and a real `-version` launch.
   With `CPP_STRICT_DEPS=1` (default) a failure stops the build and names the library; with `0` it is a warning recorded in the build data.
5. Ships `cpp-check-libs` for the dyno: `heroku run cpp-check-libs ffmpeg`.

On Ubuntu 24.04 the `ffmpeg` package needs BLAS/LAPACK *transitively* (`ffmpeg` -> `libavfilter9` -> `libsphinxbase3t64` -> `liblapack3` -> `libblas3`); they are in the normal apt closure and need no extra mapping.

Only `libpulse0` (the client library) is installed. The `pulseaudio` server is a *recommended* package and apt is run with `Install-Recommends=false`.

**Static FFmpeg was evaluated and not adopted.** A static build would avoid the whole class of loader problems, but this environment has no network,
so no static build could be obtained and verified, and the project rule is never to fetch an unverified binary. The buildpack does not replace the
Ubuntu `ffmpeg`. If you supply your own static `ffmpeg` (a binary you checked yourself, kept in your repository), do not select `ffmpeg-cli`;
call it by path, and `heroku run cpp-check-libs ./path/to/ffmpeg` will report `linkage: static`. Mind the licence of the build you choose.

**Known limitations**

* The `ffmpeg` package's dependency closure is large (`libavdevice` pulls in X11, GL, SDL2, JACK, ...). The slug size was **not measured** on Heroku; check `heroku slugs` and `.slugignore`.
* Libraries opened with `dlopen` are invisible to `ldd`; the build-time `-version` launch exercises only the libraries ffmpeg loads at start-up.
* `ffmpeg` already present on the *build image* is not copied into the slug (a warning explains this).
* Which libraries the heroku-24 *run image* provides is assumed, not checked; the buildpack therefore bundles what it can see and the check runs on the build image.
* The first build after updating the buildpack reinstalls the FFmpeg packages: the cached overlay from the previous version lacks the new links and is discarded automatically (`Discarding cache since: ...`).
* The loader failure was reproduced with the real Ubuntu 24.04 `ffmpeg 6.1.1` and `libpulse0 16.1`, but in a private mount namespace (needs root; the tests skip without it), not on Heroku.

## Dependencies

```
CPP_DEPS=openssl,zlib,curl,mongoc,ffmpeg,ntgcalls
# add the FFmpeg binary only if your bot shells out to it (large); keep ffmpeg-cli in the list so the runtime checks run:
# CPP_DEPS=...,ffmpeg-cli
```
Installed from the Ubuntu archive only if missing from the image: `libmongoc-dev libbson-dev`, `libavcodec-dev libavformat-dev libavutil-dev libswresample-dev libswscale-dev` (+ `ffmpeg`).
The MongoDB **C++** driver (`mongocxx`) is not in the registry; add its packages via `CPP_APT_PACKAGES` if your distribution provides them, or build it from your CMake.

## Deploy (commands for you to run; nothing here deploys anything)

```bash
heroku create my-music-bot --stack heroku-24
heroku buildpacks:set https://github.com/Badmunda05/heroku-buildpack-cpp
heroku config:set API_ID=<id> API_HASH=<hash> BOT_TOKEN=<token> MONGO_DB_URI=<uri>   # secrets: config vars only
git push heroku main
heroku ps:scale worker=1
heroku logs --tail
heroku run cpp-check-libs ffmpeg        # expect: RESULT: no problems found
```
Use a `standard-1x` or larger worker for media workloads; compile memory use is limited by `CPP_JOBS` (default max 4).

## Operations notes

* Heroku sends SIGTERM and kills the dyno 30 s later. `CPP_LAUNCH_MODE=supervise` (default in the example) forwards SIGTERM and escalates after `CPP_SHUTDOWN_TIMEOUT` seconds; your program must still shut down on SIGTERM.
* Dyno filesystems are ephemeral: keep session data in MongoDB, not on disk.
* Never print secrets: the buildpack redacts known secret *config vars* in build output, but not at runtime.
