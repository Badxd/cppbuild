#!/usr/bin/env bash
# Logging helpers.
#
# Message bodies passed to output::notice/warning/error via heredoc may be indented by
# exactly 8 spaces; that indentation is stripped, so call sites stay readable.

set -euo pipefail

ANSI_BLUE=$'\e[1;34m'
ANSI_RED=$'\e[1;31m'
ANSI_YELLOW=$'\e[1;33m'
ANSI_RESET=$'\e[0m'

# Path of a sed script (built by output::init_redaction) that masks secrets in log output.
OUTPUT_REDACTION_SCRIPT=""

# Single line step message to stdout.
function output::step() {
    echo "-----> ${1}"
}

# Indent stdin (command output within a step).
function output::indent() {
    sed -u "s/^/       /"
}

function output::_strip_heredoc_indent() {
    sed -E 's/^ {8}//'
}

function output::notice() {
    echo >&2
    output::_strip_heredoc_indent | sed -e "s/^/${ANSI_BLUE} !     /" -e "s/\$/${ANSI_RESET}/" >&2
    echo >&2
}

function output::warning() {
    echo >&2
    output::_strip_heredoc_indent | sed -e "s/^/${ANSI_YELLOW} !     /" -e "s/\$/${ANSI_RESET}/" >&2
    echo >&2
}

function output::error() {
    echo >&2
    output::_strip_heredoc_indent | sed -e "s/^/${ANSI_RED} !     /" -e "s/\$/${ANSI_RESET}/" >&2
    echo >&2
}

# Builds the redaction sed script. Values of config vars whose NAME looks secret are masked
# (exact value match) and credentials embedded in URLs (scheme://user:pass@host) are masked.
#
# Usage: output::init_redaction <env-dir> <script-path>
function output::init_redaction() {
    local env_dir="${1}"
    local script="${2}"
: >"${script}"

    if [[ -d "${env_dir}" ]]; then
        local name value escaped
        for name_path in "${env_dir}"/*; do
            [[ -f "${name_path}" ]] || continue
            name="$(basename "${name_path}")"
            if [[ "${name}" =~ (TOKEN|SECRET|PASSWORD|PASSWD|PRIVATE|CREDENTIAL|API_KEY|API_HASH|_KEY$|_HASH$|_URI$|_URL$|DATABASE|SESSION|AUTH) ]]; then
                # Only single-line values of a useful length are masked (avoids masking e.g. "1").
                value="$(head -n 1 "${name_path}" 2>/dev/null || true)"
                if [[ "${#value}" -ge 6 ]]; then
                    escaped="$(printf '%s' "${value}" | sed -e 's/[][\/.*^$+?(){}|]/\\&/g')"
                    echo "s/${escaped}/[REDACTED]/g" >>"${script}"
                fi
            fi
        done
    fi
    # URL credentials (applied last): scheme://user:password@host -> scheme://user:[REDACTED]@host
    echo 's#(://[^/:@[:space:]]+):[^@/[:space:]]+@#\1:[REDACTED]@#g' >>"${script}"
    OUTPUT_REDACTION_SCRIPT="${script}"
}

# Mask secrets on stdin.
function output::redact() {
    if [[ -n "${OUTPUT_REDACTION_SCRIPT}" && -s "${OUTPUT_REDACTION_SCRIPT}" ]]; then
        sed -u -E -f "${OUTPUT_REDACTION_SCRIPT}"
    else
        cat
    fi
}

# Redact then indent: use for all output of external commands.
#
# Usage: some-command |& output::filter
function output::filter() {
    output::redact | output::indent
}
