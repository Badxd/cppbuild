# The shipped examples must be valid and (where possible) really build and run.

test_examples_all_configuration_files_validate() {
    local ex
    for ex in cmake-cpp20-app cppgram-integration music-bot-deployment; do
        rm -f "${APP}/.cpp-buildpack"
        cp "${REPO_ROOT}/examples/${ex}/.cpp-buildpack" "${APP}/.cpp-buildpack"
        ( load_libs; config::load "${APP}" "${ENVD}" ) || fail "${ex}/.cpp-buildpack is invalid"
    done
}

test_examples_app_json_files_are_well_formed_json() {
    # jq when present, otherwise python3's json module: either one is a real validator (the test is not skipped
    # just because jq is not installed).
    local f validator=""
    if command -v jq >/dev/null 2>&1; then validator="jq"
    elif command -v python3 >/dev/null 2>&1; then validator="python3"
    else skip "neither jq nor python3 is available to validate JSON"
    fi
    for f in "${REPO_ROOT}"/examples/*/app.json; do
        if [[ "${validator}" == "jq" ]]; then
            jq -e 'type == "object"' "${f}" >/dev/null || fail "${f} is not valid JSON"
        else
            python3 -c 'import json,sys; assert isinstance(json.load(open(sys.argv[1])), dict)' "${f}" || fail "${f} is not valid JSON"
        fi
    done
    # negative control: the validator must reject broken JSON
    printf '{"a": ' >"${T}/broken.json"
    if [[ "${validator}" == "jq" ]]; then ! jq -e . "${T}/broken.json" >/dev/null 2>&1 || fail "validator accepted broken JSON"
    else ! python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "${T}/broken.json" 2>/dev/null || fail "validator accepted broken JSON"
    fi
}

test_examples_contain_no_real_credentials() {
    local hits
    hits="$(grep -rnE '[0-9]{8,10}:[A-Za-z0-9_-]{30,}|mongodb(\+srv)?://[^<[:space:]]+:[^@<[:space:]]+@' "${REPO_ROOT}/examples" "${REPO_ROOT}"/*.md "${REPO_ROOT}"/docs 2>/dev/null || true)"
    [[ -z "${hits}" ]] || fail "possible credential in repository: ${hits}"
}

test_examples_cmake_app_builds_and_shuts_down_gracefully() {
    cp -a "${REPO_ROOT}/examples/cmake-cpp20-app/." "${APP}/"
    rm -f "${APP}/.cpp-buildpack"
    set_cfg CPP_BUILD_SYSTEM direct       # real CMake is not available offline; the same sources are compiled directly
    set_cfg CPP_EXECUTABLE example_worker
    compile_ok
    assert_log_lacks "Procfile process"
    ( dyno cpp-launch example_worker >"${T}/worker.out" 2>&1 & echo $! >"${T}/pid" ; wait )&
    local bg=$!
    wait_for_file "${T}/worker.out" 100
    sleep 1
    pkill -TERM -f "${APP}/build/example_worker" || pkill -TERM example_worker || fail "worker not running"
    wait "${bg}" || true
    assert_file_has "${T}/worker.out" "example_worker started (C++ standard 202002)"
    assert_file_has "${T}/worker.out" "SIGTERM received, shutting down cleanly"
}

test_examples_cmake_app_real_cmake() {
    command -v cmake >/dev/null 2>&1 || skip "cmake is not installed in this environment"
    cp -a "${REPO_ROOT}/examples/cmake-cpp20-app/." "${APP}/"
    compile_ok
    assert_log_has "Installing CMake install targets"
    assert_exec "${APP}/.heroku/cpp/install/bin/example_worker"
}
