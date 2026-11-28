# Installation

This repository is a classic Heroku buildpack. **Nothing in it pushes, releases or deploys anything**; the steps
below are commands for *you* to run when you decide to use it.

## 1. Host your copy of the buildpack

A classic buildpack is referenced by a Git URL (or published to the Heroku buildpack registry). Put this
directory in a Git repository you control, for example a private GitHub repository, and note its URL. Keep the
executable bits (`bin/*`, `vendor/cpp-launch`); `git` preserves them.

```bash
git init && git add . && git commit -m "C++ buildpack"      # in a copy of this directory
```

## 2. Prepare your app

* Stack: `heroku stack:set heroku-24 --app my-app`
* Add a build file at the repository root: `CMakeLists.txt` (recommended) or a `Makefile`, or just C++ sources.
* Add a `Procfile`. Use **`worker`** for anything that is not an HTTP server (Telegram bots, queue consumers):

  ```
  worker: cpp-launch my_app
  ```
  `web:` is only for programs that bind `$PORT` within 60 seconds.
* Optional: `.cpp-buildpack` (settings file), `cpp-apt.lock` (pinned package versions), `.slugignore`.

## 3. Use the buildpack

```bash
heroku buildpacks:set https://github.com/Badmunda05/heroku-buildpack-cpp --app my-app
# optionally pin a revision:   https://github.com/Badmunda05/heroku-buildpack-cpp#<tag-or-commit>
heroku config:set CPP_DEPS=auto --app my-app
git push heroku main
heroku ps:scale worker=1 --app my-app
heroku logs --tail --app my-app
```

Combining with other buildpacks works (the buildpack writes an `export` file for later buildpacks). Do not list it twice.

## 4. Local verification without Heroku

You can dry-run the lifecycle on any Ubuntu 24.04 machine with `build-essential` (this is how the test-suite works):

```bash
export STACK=heroku-24
mkdir -p /tmp/cache /tmp/env
bin/detect   /path/to/app
bin/compile  /path/to/app /tmp/cache /tmp/env
bin/release  /path/to/app
```
`compile` creates `<app>/.heroku/cpp`, `<app>/.profile.d/cpp.sh`, and (if the build dir is not `/app`) a symlink `/app/.heroku/cpp`.
Set `CPP_APP_ROOT=/some/dir` to use another directory instead of `/app` (used by the tests). Heroku config vars are
files in the third argument (`echo -n 20 > /tmp/env/CPP_STANDARD`).

## Requirements on the build image

`bash` 4.3+, GCC/G++, `make`, `pkg-config`, `readelf`, `ldd`, `sed`, `awk`, `find`, `dpkg-deb`, `apt-get` (only when something must be installed), `curl` (only for `NTGCALLS_URL`). All are part of the heroku-24 build image to the best of our knowledge; this has **not** been verified on a real Heroku build.
No Ruby, Node or `jq` is needed.
