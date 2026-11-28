#!/usr/bin/env bash
# Build data store (no jq required).
#
# Storage format: one line per entry, tab separated: key <TAB> type(string|raw) <TAB> value.
# The last entry for a key wins. The previous build's file is kept to compare builds.

set -euo pipefail

BUILD_DATA_FILE="${CACHE_DIR:?}/build-data/cpp.tsv"
PREVIOUS_BUILD_DATA_FILE="${CACHE_DIR:?}/build-data/cpp-prev.tsv"

function build_data::setup() {
    mkdir -p "$(dirname "${BUILD_DATA_FILE}")"
    if [[ -f "${BUILD_DATA_FILE}" ]]; then
        mv "${BUILD_DATA_FILE}" "${PREVIOUS_BUILD_DATA_FILE}"
    fi
    : >"${BUILD_DATA_FILE}"
}

function build_data::_clean() {
    # Control characters (including tab/newline) become spaces; values are truncated to 200 chars.
    local value="${1:0:200}"
    printf '%s' "${value}" | tr '\000-\037' ' '
}

function build_data::set_string() {
    local key="${1}" value
    value="$(build_data::_clean "${2}")"
    build_data::_append "${key}" "string" "${value}"
}

# Raw values must be a number or true/false.
function build_data::set_raw() {
    local key="${1}" value="${2}"
    if [[ ! "${value}" =~ ^(true|false|-?[0-9]+(\.[0-9]+)?)$ ]]; then
        value="null"
    fi
    build_data::_append "${key}" "raw" "${value}"
}

function build_data::_append() {
    if [[ ! -f "${BUILD_DATA_FILE}" ]]; then
        mkdir -p "$(dirname "${BUILD_DATA_FILE}")"
        : >"${BUILD_DATA_FILE}"
    fi
    printf '%s\t%s\t%s\n' "${1}" "${2}" "${3}" >>"${BUILD_DATA_FILE}"
}

function build_data::set_duration() {
    local key="${1}" start_time="${2}" end_time duration
    end_time="$(build_data::current_unix_realtime)"
    duration="$(awk -v start="${start_time}" -v end="${end_time}" 'BEGIN { printf "%f", (end - start) }')"
    build_data::set_raw "${key}" "${duration}"
}

function build_data::has() {
    local key="${1}"
    [[ -f "${BUILD_DATA_FILE}" ]] && awk -F'\t' -v k="${key}" '$1 == k { found = 1 } END { exit !found }' "${BUILD_DATA_FILE}"
}

# Value from the current build (empty if unset).
function build_data::get() {
    local key="${1}"
    [[ -f "${BUILD_DATA_FILE}" ]] || return 0
    awk -F'\t' -v k="${key}" '$1 == k { v = $3 } END { if (v != "") print v }' "${BUILD_DATA_FILE}"
}

# Value from the previous build (empty if unknown).
function build_data::get_previous() {
    local key="${1}"
    [[ -f "${PREVIOUS_BUILD_DATA_FILE}" ]] || return 0
    awk -F'\t' -v k="${key}" '$1 == k { v = $3 } END { if (v != "") print v }' "${PREVIOUS_BUILD_DATA_FILE}"
}

function build_data::current_unix_realtime() {
    (
        LC_ALL=C
        echo "${EPOCHREALTIME}"
    )
}

# Sorted JSON object of the current build's data.
function build_data::print_bin_report_json() {
    if [[ ! -s "${BUILD_DATA_FILE}" ]]; then
        echo "{}"
        return 0
    fi
    awk -F'\t' '{ t[$1] = $2; v[$1] = $3 } END { for (k in t) print k "\t" t[k] "\t" v[k] }' "${BUILD_DATA_FILE}" \
        | LC_ALL=C sort -t $'\t' -k1,1 \
        | awk -F'\t' '
            function esc(s) { gsub(/\\/, "\\\\", s); gsub(/"/, "\\\"", s); return s }
            BEGIN { printf "{" }
            { printf "%s\n  \"%s\": ", (NR > 1 ? "," : ""), esc($1);
              if ($2 == "raw") printf "%s", $3; else printf "\"%s\"", esc($3) }
            END { printf "\n}\n" }'
}
