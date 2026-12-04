#!/usr/bin/env bash
# Build cache handling. What is cached: the extracted apt overlay (so rebuilds need no network and no
# `apt-get update`) and a checksum-addressed copy of libntgcalls. Writes are atomic: data is copied
# into a temporary directory inside the cache and renamed into place, so an interrupted build can
# never leave a half-written cache behind.

set -euo pipefail

function cache::root() {
    echo "${CACHE_DIR:?}/cpp"
}

# Remove temporary directories left by an interrupted earlier build.
function cache::clean_stale_temp() {
    local root
    root="$(cache::root)"
    [[ -d "${root}" ]] || return 0
    find "${root}" -maxdepth 1 -name '.*-tmp.*' -exec rm -rf {} + 2>/dev/null || true
}

# Restores the apt overlay if the cached copy matches the current request.
# Returns 0 if restored; 1 otherwise (the reason is printed and recorded).
# Usage: cache::restore_apt <stack> <fingerprint>
function cache::restore_apt() {
    local stack="${1}" fingerprint="${2}"
    local cached
    cached="$(cache::root)/apt"
    local start
    start="$(build_data::current_unix_realtime)"

    if [[ ! -d "${cached}/root" || ! -f "${cached}/meta" ]]; then
        build_data::set_string "cache_status" "empty"
        return 1
    fi

    local -a reasons=()
    local cached_stack cached_fingerprint cached_buildpack
    cached_stack="$(sed -n 's/^stack=//p' "${cached}/meta")"
    cached_fingerprint="$(sed -n 's/^fingerprint=//p' "${cached}/meta")"
    cached_buildpack="$(sed -n 's/^buildpack=//p' "${cached}/meta")"

    if [[ "${cached_stack}" != "${stack}" ]]; then
        reasons+=("The stack has changed from ${cached_stack:-unknown} to ${stack}")
    fi
    if [[ "${cached_buildpack%%.*}" != "${CPP_BUILDPACK_VERSION%%.*}" ]]; then
        reasons+=("The buildpack major version has changed from ${cached_buildpack:-unknown} to ${CPP_BUILDPACK_VERSION}")
    fi
    if [[ "${cached_fingerprint}" != "${fingerprint}" ]]; then
        reasons+=("The set of system packages to install has changed")
    fi

    if [[ "${#reasons[@]}" -gt 0 ]]; then
        output::step "Discarding cache since:"
        local reason
        for reason in "${reasons[@]}"; do
            echo "       - ${reason}"
        done
        rm -rf "${cached}"
        build_data::set_string "cache_status" "discarded"
        return 1
    fi

    output::step "Restoring cached system packages"
    rm -rf "${CPP_REAL_DIR:?}/apt"
    mkdir -p "${CPP_REAL_DIR}"
    # Hard links when the cache and build directory share a filesystem (fast), otherwise a copy.
    cp -a --link "${cached}" "${CPP_REAL_DIR}/apt" 2>/dev/null || cp -a "${cached}" "${CPP_REAL_DIR}/apt"
    build_data::set_string "cache_status" "reused"
    build_data::set_duration "cache_restore_duration" "${start}"
    return 0
}

# Writes the metadata that cache::restore_apt validates against.
# Usage: cache::write_apt_meta <stack> <fingerprint>
function cache::write_apt_meta() {
    local stack="${1}" fingerprint="${2}"
    {
        echo "stack=${stack}"
        echo "fingerprint=${fingerprint}"
        echo "buildpack=${CPP_BUILDPACK_VERSION}"
    } >"${CPP_REAL_DIR}/apt/meta"
}

# Atomically store the overlay in the cache (or clear it if no overlay is in use).
function cache::save_apt() {
    local root
    root="$(cache::root)"
    mkdir -p "${root}"

    if [[ ! -d "${CPP_REAL_DIR:?}/apt/root" || ! -f "${CPP_REAL_DIR}/apt/meta" ]]; then
        rm -rf "${root}/apt"
        return 0
    fi

    local start tmp
    start="$(build_data::current_unix_realtime)"
    tmp="${root}/.apt-tmp.$$"
    utils::register_cleanup "${tmp}"
    rm -rf "${tmp}"
    output::step "Saving cache"
    cp -a "${CPP_REAL_DIR}/apt" "${tmp}"
    rm -rf "${root}/apt"
    mv "${tmp}" "${root}/apt"
    build_data::set_duration "cache_save_duration" "${start}"
}
