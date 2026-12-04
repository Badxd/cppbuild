# Verification guide: CI and live Heroku

Two things cannot be tested offline: the GitHub Actions workflow, and a real Heroku dyno with a real libntgcalls.
This guide shows how to run both and how to send the results back. **Nothing here has been executed by the author
of the change**; every result below must come from you. Skipped and pending checks are never counted as passed.

## 1. GitHub Actions

Push the buildpack to GitHub (the workflow is `.github/workflows/ci.yml`; it runs on pushes to `main`, on pull requests, and manually from the Actions tab).

| Job | What it does |
|---|---|
| `lint` | `bash -n`, a bug-class scan, then ShellCheck. Findings appear as annotations and in the job summary; `shellcheck-fixes.diff` in the **shellcheck** artifact is ShellCheck's own auto-fix patch. Findings fail the job only when the repository variable `STRICT_SHELLCHECK` is `1`. |
| `test` | Installs every test dependency (CMake, Clang, jq, Boost, FFmpeg, ...), runs `tests/run_tests.sh --optional` as root, then a gate. The gate fails on any failure, and on any skip except the two live-Heroku markers and the ShellCheck test (ShellCheck runs in `lint`). |
| `coverage` | Approximate xtrace coverage; artifact **coverage**. |

Collect the results (web UI: *Actions* → the run → *Summary*, and the artifacts at the bottom), or with the GitHub CLI:

```bash
gh run list --workflow ci.yml --limit 3
gh run watch <run-id>
gh run view <run-id> --log-failed                 # only if something failed
gh run download <run-id> -n test-results -D ci-results   # tests/results/latest.tsv and test-run.log
gh run download <run-id> -n shellcheck   -D ci-results   # shellcheck.txt, shellcheck-fixes.diff
gh run download <run-id> -n coverage     -D ci-results
```

Apply ShellCheck's suggested fixes (review the diff first): `git apply ci-results/shellcheck-fixes.diff`.

What a good run looks like: the `test` job's summary says `0 failed`, the only skips listed are the three allowed ones, and the gate step is green. If a test that passed offline fails in CI (the CMake, Clang and `jq` tests run there for the first time), send `ci-results/test-run.log`.

## 2. Live Heroku checks (real dyno, real libntgcalls)

Needs the [Heroku CLI](https://devcenter.heroku.com/articles/heroku-cli), logged in. It costs a few one-off dyno minutes and prints no secret values.

```bash
git clone https://github.com/Badmunda05/heroku-buildpack-cpp && cd heroku-buildpack-cpp
heroku login
bash tests/live/heroku_live_check.sh -a nandbadx3
```

It records PASS / FAIL / SKIPPED / MANUAL-PENDING for nine steps: CLI and app access, buildpack, config *names*, `cpp-check-libs ffmpeg ffprobe` on a dyno, a real FFmpeg pipeline (generate, probe, decode, Opus), libntgcalls, loader errors in the logs, process status, and a manual Telegram check.

Then do the manual step. In Telegram start a voice chat in your test group and play a track (for example `/play <song>`), and watch it with `heroku logs --tail -a nandbadx3`. Record the outcome:

```bash
bash tests/live/heroku_live_check.sh -a nandbadx3 --manual-streaming pass     # or: fail
```

The same checks by hand, one command each (in the Heroku dashboard console leave out `heroku run` and `-a nandbadx3`):

```bash
heroku buildpacks -a nandbadx3
heroku run -a nandbadx3 "cpp-check-libs ffmpeg ffprobe"                  # expect: RESULT: no problems found
heroku run -a nandbadx3 "find /app -name 'libntgcalls*.so*'"             # prints the library path
heroku run -a nandbadx3 "cpp-check-libs <path printed above>"            # expect: linkage: shared-library ... RESULT: no problems found
heroku logs -a nandbadx3 -n 1500 | grep -E "error while loading shared libraries|cannot open shared object file" || echo "no loader errors"
heroku ps -a nandbadx3
```

What the libntgcalls check proves, and what it does not: it proves every shared library the real `libntgcalls.so` needs resolves on the dyno. It does **not** prove audio works; only the manual Telegram step (step 9) does, and only a person can judge it.
If your CLI version rejects `--exit-code` or `--no-tty`, remove them in the `hk run ...` lines of the script, or use the manual commands.

The script's own logic is tested against a mock `heroku` command (`tests/cases/20_live_script.sh`); those tests say nothing about Heroku.

## 3. Sending the results back

Files to share: the `ci-results` files above and `live-results/heroku-live-nandbadx3-<time>.tsv` (no secrets). The `.log` next to it holds raw command output; skim it before sharing.

To record them in the repository report (validated; malformed files are refused):

```bash
bash tests/tools/import_evidence.sh ci     ci-results/tests/results/latest.tsv <run-url>
bash tests/tools/import_evidence.sh heroku live-results/heroku-live-nandbadx3-<time>.tsv
make evidence        # regenerates BUILD_REPORT.md; section 6i changes from NOT COLLECTED to the imported results
```
