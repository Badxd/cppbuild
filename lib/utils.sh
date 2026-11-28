#!/usr/bin/env bash
# Generic helpers: error traps, signal handling, temp-dir cleanup, runtime-env writers.

set -euo pipefail

# Directories removed on exit (temp work dirs, partial cache writes).
CPP_CLEANUP_PATHS=()

function utils::register_cleanup() {
    CPP_CLEANUP_PATHS+=("${1}")
}

function utils::cleanup() {
    local path
    for path in "${CPP_CLEANUP_PATHS[@]+"${CPP_CLEANUP_PATHS[@]}"}"; do
        [[ -n "${path}" ]] && rm -rf -- "${path}" 2>/dev/null || true
    done
}

# Record a failure reason (machine readable, used by bin/report) and exit 1.
# Callers print a human-readable message with output::error *before* calling this.
#
# Usage: utils::die "reason::code" "optional detail"
function utils::die() {
    build_data::set_string "failure_reason" "${1}"
    if [[ -n "${2:-}" ]]; then
        build_data::set_string "failure_detail" "${2}"
    fi
    exit 1
}

function utils::abort_internal_error() {
    local message
    message="${1} (line $(caller || true))"
    output::error <<EOF
        Internal Error: ${message}.
EOF
    build_data::set_string "failure_reason" "internal-error::abort"
    build_data::set_string "failure_detail" "${message}"
    exit 1
}

function utils::err_trap() {
    # `errtrace` means the ERR trap can fire several times for one failure.
    if build_data::has "failure_reason"; then
        return
    fi

    local failing_command="${BASH_COMMAND}"
    local stack_trace
    stack_trace=$(
        frame=0
        while read -r line_number function_name source_file < <(caller "${frame}" || true); do
            echo "${function_name} @ ${source_file}:${line_number}"
            ((++frame))
        done
    )

    output::error <<EOF
        Internal Error: An unhandled buildpack error occurred.

        An unhandled error occurred while executing the command:
        ${failing_command}

        Stack trace:
        ${stack_trace}

        Re-run with BUILDPACK_XTRACE=1 for more detail (note: xtrace output is NOT secret-redacted).
EOF
    build_data::set_string "failure_reason" "internal-error::unhandled"
    build_data::set_string "failure_detail" "${failing_command}"
}

# Signal handler: the build was interrupted (e.g. Heroku build timeout / user cancel).
function utils::on_signal() {
    local signal_name="${1}" exit_code="${2}"
    trap '' INT TERM HUP
    output::error <<EOF
        Error: The build was interrupted (SIG${signal_name}).

        Temporary files were removed and the build cache was left in a consistent state,
        because cache writes are atomic. Re-run the build to continue.
EOF
    build_data::set_string "failure_reason" "interrupted::${signal_name}"
    exit "${exit_code}"
}

function utils::install_traps() {
    trap 'utils::err_trap' ERR
    trap 'utils::on_signal INT 130' INT
    trap 'utils::on_signal TERM 143' TERM
    trap 'utils::on_signal HUP 129' HUP
    trap 'utils::cleanup' EXIT
}

# Runtime environment writers. PROFILE_PATH is the app's .profile.d script (uses ${HOME} so it
# works wherever the slug is mounted). EXPORT_PATH is the buildpack `export` file sourced by
# later buildpacks (uses concrete paths, since HOME may not equal the app root during builds).
#
# Usage: utils::set_env KEY 'VALUE-for-profile' 'VALUE-for-export'
function utils::set_env() {
    local key="${1}" profile_value="${2}" export_value="${3:-${2}}"
    echo "export ${key}=${profile_value}" >>"${PROFILE_PATH:?}"
    echo "export ${key}=${export_value}" >>"${EXPORT_PATH:?}"
}

# Like set_env, but only sets the variable if it is not already set.
function utils::set_default_env() {
    local key="${1}" value="${2}"
    echo "export ${key}=\${${key}:-${value}}" >>"${PROFILE_PATH:?}"
    echo "export ${key}=\${${key}:-${value}}" >>"${EXPORT_PATH:?}"
}

# Shell-quote a value so it can be written verbatim into a generated script.
function utils::quote() {
    printf '%q' "${1}"
}

# Number of CPU cores (1 if unknown).
function utils::cpu_count() {
    nproc 2>/dev/null || echo 1
}

# Lower-case sha256 of stdin.
function utils::sha256_stdin() {
    sha256sum | awk '{print $1}'
}
