#!/usr/bin/env bash
# User hooks: bin/pre_compile and bin/post_compile in the app source.
# Hook output is secret-redacted. Hooks see the app's config vars as environment variables.

set -euo pipefail

HOOK_ENV_BLACKLIST='^(PATH|CPATH|HOME|SHELL|USER|IFS|ENV|PS4|PROMPT_COMMAND|STACK|BUILD_DIR|CACHE_DIR|ENV_DIR|BASH.*|LD_.*|LIBRARY_PATH|PKG_CONFIG.*|CC|CXX|CFLAGS|CXXFLAGS|CPPFLAGS|LDFLAGS)$'

function hooks::_export_config_vars() {
    local env_dir="${1}" path name
    [[ -d "${env_dir}" ]] || return 0
    for path in "${env_dir}"/*; do
        [[ -f "${path}" ]] || continue
        name="$(basename "${path}")"
        [[ "${name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
        [[ "${name}" =~ ${HOOK_ENV_BLACKLIST} ]] && continue
        export "${name}=$(<"${path}")"
    done
}

# Usage: hooks::run_hook <pre_compile|post_compile>   (run from the build directory)
function hooks::run_hook() {
    local hook_name="${1}"
    local script_path="bin/${hook_name}"

    if [[ ! -f "${script_path}" ]]; then
        build_data::set_raw "${hook_name}_hook" "false"
        return 0
    fi

    local start
    start="$(build_data::current_unix_realtime)"
    output::step "Running ${script_path} hook"
    build_data::set_raw "${hook_name}_hook" "true"
    chmod +x "${script_path}"

    if ! (
        hooks::_export_config_vars "${ENV_DIR}"
        "./${script_path}"
    ) |& output::filter; then
        output::error <<EOF
        Error: Failed to run the ${script_path} script.

        We found a '${script_path}' script in your app source and ran it to customise the build,
        but it exited with a non-zero status. Fix the errors shown above, or remove/rename the
        script to stop it from running.
EOF
        utils::die "hooks::${hook_name}"
    fi
    build_data::set_duration "${hook_name}_hook_duration" "${start}"
}
