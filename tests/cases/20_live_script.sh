# Tests of the LOGIC of tests/live/heroku_live_check.sh against a MOCK `heroku` command (tests/mocks/bin/heroku).
# These prove the script records PASS/FAIL/SKIPPED honestly and never leaks secrets. They say NOTHING about Heroku:
# the real checks only run when an owner executes the script against a real app.

_live() {   # runs the script with the mock CLI; output in ${T}/live.out, results in ${T}/res
    mkdir -p "${T}/res"
    HEROKU_BIN="${REPO_ROOT}/tests/mocks/bin/heroku" bash "${REPO_ROOT}/tests/live/heroku_live_check.sh" -o "${T}/res" "$@" >"${T}/live.out" 2>&1
}
_tsv() { cat "${T}"/res/*.tsv; }

test_live_script_all_checks_pass_but_the_manual_step_stays_pending() {
    kind mock "mock heroku CLI: tests the script's logic, not Heroku"
    local rc=0; _live -a demo-app || rc=$?
    assert_eq "${rc}" "0"
    assert_contains "$(_tsv)" "$(printf '4\tdyno-libraries\tPASS')"
    assert_contains "$(_tsv)" "$(printf '5\tmedia-pipeline\tPASS')"
    assert_contains "$(_tsv)" "$(printf '6\tlibntgcalls\tPASS')"
    assert_contains "$(_tsv)" "$(printf '9\ttelegram-stream\tMANUAL-PENDING')"
    assert_contains "$(<"${T}/live.out")" "MANUAL-PENDING=1"
    assert_contains "$(<"${T}/live.out")" "Not executed (do not count as passed)"
}

test_live_script_never_stores_config_values() {
    kind mock "mock heroku CLI; its config output contains a recognisable secret"
    _live -a demo-app || true
    ! grep -rq "s3cr3t-value-needle" "${T}/res" || fail "a config value reached the results directory"
    assert_contains "$(_tsv)" "CPP_DEPS NTGCALLS_URL "      # names only, separated by a space
}

test_live_script_reports_failing_dyno_libraries_as_fail_and_exits_nonzero() {
    kind mock "mock heroku CLI"
    local rc=0; MOCK_HEROKU_LIBS=bad _live -a demo-app || rc=$?
    assert_eq "${rc}" "1"
    assert_contains "$(_tsv)" "$(printf '4\tdyno-libraries\tFAIL')"
}

test_live_script_flags_loader_errors_in_the_logs() {
    kind mock "mock heroku CLI"
    local rc=0; MOCK_HEROKU_LOGS=loader _live -a demo-app || rc=$?
    assert_eq "${rc}" "1"
    assert_contains "$(_tsv)" "$(printf '7\tloader-errors\tFAIL\t')"
    assert_contains "$(_tsv)" "libpulsecommon"
}

test_live_script_marks_libntgcalls_as_skipped_when_the_slug_has_none() {
    kind mock "mock heroku CLI"
    local rc=0; MOCK_HEROKU_NTG=none _live -a demo-app || rc=$?
    assert_eq "${rc}" "0"
    assert_contains "$(_tsv)" "$(printf '6\tlibntgcalls\tSKIPPED')"
    assert_not_contains "$(_tsv)" "$(printf 'libntgcalls\tPASS')"
}

test_live_script_records_the_owners_manual_streaming_result() {
    kind mock "mock heroku CLI"
    _live -a demo-app --manual-streaming pass || true
    assert_contains "$(_tsv)" "$(printf '9\ttelegram-stream\tPASS')"
    rm -rf "${T}/res"
    local rc=0; _live -a demo-app --manual-streaming fail || rc=$?
    assert_eq "${rc}" "1"
    assert_contains "$(_tsv)" "$(printf '9\ttelegram-stream\tFAIL')"
}

test_live_script_refuses_to_start_without_an_app_a_cli_or_a_login() {
    kind mock "mock heroku CLI"
    local rc=0
    bash "${REPO_ROOT}/tests/live/heroku_live_check.sh" >/dev/null 2>&1 || rc=$?
    assert_eq "${rc}" "2"
    rc=0; HEROKU_BIN="${T}/no-such-cli" bash "${REPO_ROOT}/tests/live/heroku_live_check.sh" -a x -o "${T}/res" >/dev/null 2>&1 || rc=$?
    assert_eq "${rc}" "2"
    rc=0; MOCK_HEROKU_LOGIN=no _live -a demo-app || rc=$?
    assert_eq "${rc}" "2"
    rc=0; _live -a demo-app --manual-streaming maybe || rc=$?
    assert_eq "${rc}" "2"
}

# ---------------------------------------------------------------------------------------------- evidence import / report section

_evidence_sandbox() {   # a private copy of the tools with an empty results-archive
    mkdir -p "${T}/ev/tests/tools" "${T}/ev/tests/results-archive"
    cp "${REPO_ROOT}"/tests/tools/import_evidence.sh "${REPO_ROOT}"/tests/tools/evidence_section.sh "${T}/ev/tests/tools/"
}

test_evidence_section_says_not_collected_until_results_are_imported() {
    _evidence_sandbox
    local out; out="$(bash "${T}/ev/tests/tools/evidence_section.sh")"
    assert_contains "${out}" "GitHub Actions | **NOT COLLECTED**"
    assert_contains "${out}" "Live Heroku checks | **NOT COLLECTED**"
    assert_not_contains "${out}" "passed"
}

test_evidence_import_accepts_real_result_files_and_the_report_then_shows_them() {
    _evidence_sandbox
    printf '01_detect\tdetect_x\tPASS\treal\t0\t\n01_detect\tdetect_y\tSKIP\treal\t0\tno cmake\n' >"${T}/ci.tsv"
    printf '4\tdyno-libraries\tPASS\tok\n9\ttelegram-stream\tMANUAL-PENDING\tpending\n' >"${T}/live.tsv"
    bash "${T}/ev/tests/tools/import_evidence.sh" ci "${T}/ci.tsv" "https://github.com/o/r/actions/runs/1" >/dev/null
    bash "${T}/ev/tests/tools/import_evidence.sh" heroku "${T}/live.tsv" >/dev/null
    local out; out="$(bash "${T}/ev/tests/tools/evidence_section.sh")"
    assert_contains "${out}" "1 passed, 0 failed, 1 skipped (run: https://github.com/o/r/actions/runs/1)"
    assert_contains "${out}" "1 pass, 0 fail, 1 not executed"
    assert_contains "${out}" "| 9 | telegram-stream | MANUAL-PENDING | pending |"
}

test_evidence_import_refuses_files_that_are_not_result_files() {
    _evidence_sandbox
    printf 'hello\nworld\n' >"${T}/junk.tsv"
    printf '1\tx\tPASSED\tzzz\n' >"${T}/typo.tsv"        # a misspelt status must not become evidence
    local rc=0
    bash "${T}/ev/tests/tools/import_evidence.sh" ci "${T}/junk.tsv" >/dev/null 2>&1 || rc=$?; assert_eq "${rc}" "1"
    rc=0; bash "${T}/ev/tests/tools/import_evidence.sh" heroku "${T}/typo.tsv" >/dev/null 2>&1 || rc=$?; assert_eq "${rc}" "1"
    rc=0; bash "${T}/ev/tests/tools/import_evidence.sh" nonsense "${T}/junk.tsv" >/dev/null 2>&1 || rc=$?; assert_eq "${rc}" "2"
    assert_eq "$(ls "${T}/ev/tests/results-archive" | wc -l)" "0" "nothing may be imported from invalid input"
}
