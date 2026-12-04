#!/usr/bin/env bash
# Live verification of a DEPLOYED app, using the Heroku CLI. These are the checks the offline test suite cannot run.
#
#   tests/live/heroku_live_check.sh -a <app> [-o <results-dir>] [--manual-streaming pass|fail]
#
# What it does (each step is recorded as PASS, FAIL, SKIPPED or MANUAL-PENDING; nothing is ever reported as PASS unless
# its check actually ran and succeeded):
#   1 preflight         Heroku CLI present, logged in, the app exists
#   2 buildpack         the app uses this buildpack
#   3 config keys       lists the NAMES of CPP_* / NTGCALLS_* config vars (values are never printed or stored)
#   4 dyno libraries    `cpp-check-libs ffmpeg ffprobe` on a one-off dyno must print RESULT: no problems found
#   5 media pipeline    real FFmpeg on the dyno: generate, probe, decode to PCM, encode Opus
#   6 libntgcalls       finds libntgcalls*.so in the slug and runs cpp-check-libs on it
#   7 loader errors     the recent app logs contain no "error while loading shared libraries"
#   8 process status    `heroku ps` shows the app's dynos up
#   9 telegram stream   MANUAL: play a track in a voice chat, then re-run with --manual-streaming pass|fail
#
# Needs: heroku CLI (logged in), base64. Costs a few one-off dyno minutes. Exit status: 0 no FAIL, 1 at least one
# FAIL, 2 cannot start (usage, CLI missing, not logged in, unknown app).
set -uo pipefail

HEROKU="${HEROKU_BIN:-heroku}"
APP="" OUT="live-results" MANUAL=""
while (($#)); do
    case "${1}" in
        -a | --app) APP="${2:-}"; shift 2 ;;
        -o | --out) OUT="${2:-}"; shift 2 ;;
        --manual-streaming) MANUAL="${2:-}"; shift 2 ;;
        -h | --help) sed -n '2,22p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "unknown argument: ${1}" >&2; exit 2 ;;
    esac
done
[[ -n "${APP}" ]] || { echo "usage: $0 -a <app> [-o <dir>] [--manual-streaming pass|fail]" >&2; exit 2; }
[[ -z "${MANUAL}" || "${MANUAL}" == "pass" || "${MANUAL}" == "fail" ]] || { echo "--manual-streaming takes pass or fail" >&2; exit 2; }

mkdir -p "${OUT}"
stamp="$(date -u +%Y%m%dT%H%M%SZ)"
TSV="${OUT}/heroku-live-${APP}-${stamp}.tsv"
LOG="${OUT}/heroku-live-${APP}-${stamp}.log"
: >"${TSV}"; : >"${LOG}"
fails=0 passes=0 skips=0 pending=0

record() {   # <id> <name> <PASS|FAIL|SKIPPED|MANUAL-PENDING> <detail>
    printf '%s\t%s\t%s\t%s\n' "${1}" "${2}" "${3}" "${4}" >>"${TSV}"
    printf '%-17s %-18s %s\n' "${3}" "${2}" "${4}"
    case "${3}" in PASS) passes=$((passes + 1)) ;; FAIL) fails=$((fails + 1)) ;; SKIPPED) skips=$((skips + 1)) ;; *) pending=$((pending + 1)) ;; esac
}

# Runs the Heroku CLI, appends the output to the log (never config values), and leaves it in LAST_OUT / LAST_RC.
hk() {
    LAST_OUT="$("${HEROKU}" "$@" 2>&1)"; LAST_RC=$?
    { printf '\n$ heroku %s   (exit %s)\n' "${*:1:3}" "${LAST_RC}"; printf '%s\n' "${LAST_OUT}"; } >>"${LOG}"
}
# One-off dyno. The script travels base64 encoded, so quoting can never go wrong on the way.
dyno() {   # <label> <script>
    local b64; b64="$(printf '%s' "${2}" | base64 | tr -d '\n')"
    hk run -a "${APP}" --exit-code --no-tty "echo ${b64} | base64 -d | bash"
}

echo "Live verification of app '${APP}'  (${stamp})"
echo "results: ${TSV}"; echo

# 1 ---------------------------------------------------------------------------------------------------------- preflight
if ! command -v "${HEROKU}" >/dev/null 2>&1; then echo "The Heroku CLI ('${HEROKU}') is not installed." >&2; exit 2; fi
hk auth:whoami
[[ "${LAST_RC}" -eq 0 ]] || { echo "Not logged in: run 'heroku login'." >&2; exit 2; }
hk apps:info -a "${APP}"
[[ "${LAST_RC}" -eq 0 ]] || { echo "App '${APP}' not found or not accessible." >&2; exit 2; }
record 1 preflight PASS "CLI present, logged in, app reachable"

# 2 ---------------------------------------------------------------------------------------------------------- buildpack
hk buildpacks -a "${APP}"
if [[ "${LAST_RC}" -eq 0 && "${LAST_OUT}" == *heroku-buildpack-cpp* ]]; then record 2 buildpack PASS "heroku-buildpack-cpp is configured"
else record 2 buildpack FAIL "heroku-buildpack-cpp not found in the buildpack list"; fi

# 3 ---------------------------------------------------------------------------------------------------------- config names only
# The raw output holds secret values, so it is read into a variable here and NEVER written to the log.
cfg="$("${HEROKU}" config -a "${APP}" --json 2>/dev/null)"; cfg_rc=$?
if [[ "${cfg_rc}" -eq 0 ]]; then
    names="$(grep -oE '"(CPP_[A-Z_]+|NTGCALLS_[A-Z0-9_]+)"[[:space:]]*:' <<<"${cfg}" | sed -E 's/[": ]//g; s/://' | sort | tr '\n' ' ')"
    printf '\n$ heroku config --json   (output withheld: it contains secret values)\n' >>"${LOG}"
    record 3 config-keys PASS "${names:-no CPP_*/NTGCALLS_* variables set (defaults in use)}"
else
    record 3 config-keys FAIL "could not read config"
fi
unset cfg

# 4 ---------------------------------------------------------------------------------------------------------- dyno libraries
hk run -a "${APP}" --exit-code --no-tty "cpp-check-libs ffmpeg ffprobe"
if [[ "${LAST_RC}" -eq 0 && "${LAST_OUT}" == *"RESULT: no problems found"* ]]; then record 4 dyno-libraries PASS "cpp-check-libs: no problems found for ffmpeg and ffprobe"
else record 4 dyno-libraries FAIL "exit ${LAST_RC}; see ${LOG}"; fi

# 5 ---------------------------------------------------------------------------------------------------------- media pipeline
dyno media '# step: media
set -e
d="$(mktemp -d)"
ffmpeg -nostdin -loglevel error -f lavfi -i "sine=frequency=440:duration=2:sample_rate=48000" -ac 2 -c:a pcm_s16le "$d/in.wav"
ffprobe -v error -select_streams a:0 -show_entries stream=codec_name,sample_rate,channels -of default=nw=1 "$d/in.wav"
ffmpeg -nostdin -loglevel error -i "$d/in.wav" -f s16le -ar 48000 -ac 2 "$d/out.pcm"
echo "MEDIA_OK decode=$(stat -c %s "$d/out.pcm")"
if ffmpeg -hide_banner -encoders 2>/dev/null | grep -q libopus; then
    ffmpeg -nostdin -loglevel error -i "$d/in.wav" -c:a libopus -b:a 64k "$d/o.opus" && echo "MEDIA_OK opus=$(stat -c %s "$d/o.opus")"
fi'
if [[ "${LAST_RC}" -eq 0 && "${LAST_OUT}" == *"MEDIA_OK decode=384000"* ]]; then record 5 media-pipeline PASS "read, decoded 384000 PCM bytes (2 s, 48 kHz, stereo)$([[ "${LAST_OUT}" == *"MEDIA_OK opus="* ]] && echo ', encoded Opus')"
else record 5 media-pipeline FAIL "exit ${LAST_RC}; see ${LOG}"; fi

# 6 ---------------------------------------------------------------------------------------------------------- libntgcalls
dyno find-ntgcalls '# step: find-ntgcalls
find /app -maxdepth 7 -name "libntgcalls*.so*" -print 2>/dev/null | head -n 3'
lib="$(grep -E '^/app/.*libntgcalls[^[:space:]]*\.so' <<<"${LAST_OUT}" | head -n 1)"
if [[ -z "${lib}" ]]; then
    record 6 libntgcalls SKIPPED "no libntgcalls*.so found in the slug (this app does not install it): NOT tested"
else
    hk run -a "${APP}" --exit-code --no-tty "cpp-check-libs ${lib}"
    if [[ "${LAST_RC}" -eq 0 && "${LAST_OUT}" == *"RESULT: no problems found"* ]]; then record 6 libntgcalls PASS "${lib}: all of its shared libraries resolve (dependency presence only, not streaming)"
    else record 6 libntgcalls FAIL "${lib}: see ${LOG}"; fi
fi

# 7 ---------------------------------------------------------------------------------------------------------- loader errors in logs
hk logs -a "${APP}" -n 1500
if [[ "${LAST_RC}" -ne 0 ]]; then record 7 loader-errors FAIL "could not read the logs"
elif grep -qE 'error while loading shared libraries|cannot open shared object file' <<<"${LAST_OUT}"; then
    record 7 loader-errors FAIL "$(grep -E 'error while loading shared libraries|cannot open shared object file' <<<"${LAST_OUT}" | head -n 1 | cut -c1-160)"
else record 7 loader-errors PASS "no loader errors in the last 1500 log lines"; fi

# 8 ---------------------------------------------------------------------------------------------------------- process status
hk ps -a "${APP}"
if [[ "${LAST_RC}" -eq 0 && "${LAST_OUT}" =~ (worker|web)\.[0-9]+:[[:space:]]*up ]]; then record 8 process-status PASS "a worker/web dyno is up"
else record 8 process-status FAIL "no dyno is up (or ps failed); an app scaled to 0 is not an error in itself, but cannot be verified"; fi

# 9 ---------------------------------------------------------------------------------------------------------- telegram (manual)
case "${MANUAL}" in
    pass) record 9 telegram-stream PASS "owner confirmed: a track played in a Telegram voice chat (manual, not automated)" ;;
    fail) record 9 telegram-stream FAIL "owner reported that streaming did not work" ;;
    *) record 9 telegram-stream MANUAL-PENDING "play a track in a voice chat, then re-run with --manual-streaming pass|fail: NOT executed" ;;
esac

echo
echo "PASS=${passes} FAIL=${fails} SKIPPED=${skips} MANUAL-PENDING=${pending}"
echo "Not executed (do not count as passed): ${skips} skipped, ${pending} pending."
echo "Share the .tsv file (it contains no secrets). The .log holds the raw command output; skim it before sharing."
[[ "${fails}" -eq 0 ]]
