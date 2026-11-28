#!/usr/bin/env bash

# Installed only when the app sets
# CPP_WEB_CONCURRENCY=1. Sets WEB_CONCURRENCY (if not already set) at dyno boot to the lower of:
#   - <CPU cores> * 2 + 1
#   - <available RAM in MB> / 256
# Differences from the original: supports cgroup v2 as well as v1, logs as the C++ buildpack, and
# a CPP_MEMORY_LIMIT_FILE override exists for testing.
#
# This is a .profile.d script (sourced), so it must use `return`, not `exit`.

function cpp_detect_memory_limit_in_mb() {
    local file raw
    for file in "${CPP_MEMORY_LIMIT_FILE:-}" /sys/fs/cgroup/memory.max /sys/fs/cgroup/memory/memory.limit_in_bytes; do
        [[ -n "${file}" && -f "${file}" ]] || continue
        raw="$(cat "${file}" 2>/dev/null || true)"
        # cgroup v2 reports the word "max" when unlimited.
        [[ "${raw}" =~ ^[0-9]+$ ]] || continue
        local mb=$((raw / 1048576))
        # Ignore bogus "unlimited" values above 1 TB.
        if ((mb <= 1048576)); then
            echo "${mb}"
            return 0
        fi
    done
    return 1
}

function cpp_output() {
    if [[ "${DYNO:-}" == web.* ]]; then
        echo "C++ buildpack: $*" >&2
    fi
}

if ! cpp_available_memory_in_mb=$(cpp_detect_memory_limit_in_mb); then
    cpp_output "Couldn't determine available memory. Skipping automatic configuration of WEB_CONCURRENCY."
    return 0
fi

cpp_cores=$(nproc 2>/dev/null || echo 1)
export DYNO_RAM="${cpp_available_memory_in_mb}"

if [[ -v WEB_CONCURRENCY ]]; then
    cpp_output "Skipping automatic configuration of WEB_CONCURRENCY since it's already set."
    return 0
fi

cpp_min_mb_per_process=256
if ((cpp_available_memory_in_mb < cpp_min_mb_per_process)); then
    cpp_by_memory=1
else
    cpp_by_memory=$((cpp_available_memory_in_mb / cpp_min_mb_per_process))
fi
cpp_by_cores=$((cpp_cores * 2 + 1))

export WEB_CONCURRENCY_SET_BY="heroku/cpp"
if ((cpp_by_memory < cpp_by_cores)); then
    export WEB_CONCURRENCY="${cpp_by_memory}"
    cpp_output "Defaulting WEB_CONCURRENCY to ${WEB_CONCURRENCY} based on the available memory."
else
    export WEB_CONCURRENCY="${cpp_by_cores}"
    cpp_output "Defaulting WEB_CONCURRENCY to ${WEB_CONCURRENCY} based on the number of CPU cores."
fi
