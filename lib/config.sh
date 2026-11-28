#!/usr/bin/env bash
# Configuration loading and strict validation.
#
# Precedence (lowest to highest):
#   built-in default  <  `.cpp-buildpack` file in the app root  <  process environment  <  Heroku config vars (ENV_DIR)
#
# Nothing here uses eval or `source` on user input: values are read as data, matched against a
# per-key validator, and only then stored in the CPP_CONFIG associative array.

set -euo pipefail

declare -gA CPP_CONFIG=()
declare -gA CPP_CONFIG_SOURCE=()
CONFIG_ERROR=""

CPP_KNOWN_DEPS=(openssl zlib sqlite3 curl boost nlohmann-json mongoc ffmpeg ffmpeg-cli ntgcalls)

CONFIG_KEYS=(
    CPP_COMPILER CPP_STANDARD CPP_BUILD_SYSTEM CPP_BUILD_TYPE CPP_GENERATOR CPP_JOBS
    CPP_DEPS CPP_BOOST_COMPONENTS CPP_APT_PACKAGES CPP_STRICT_DEPS CPP_APT_LOCKFILE
    CPP_CMAKE_ARGS CPP_CMAKE_TARGETS CPP_CMAKE_INSTALL CPP_MAKE_ARGS CPP_MAKE_TARGETS
    CPP_SOURCE_DIR CPP_BUILD_DIR_NAME CPP_BUILD_TESTS CPP_PRUNE_BUILD CPP_STRIP
    CPP_EXTRA_CFLAGS CPP_EXTRA_CXXFLAGS CPP_EXTRA_LDFLAGS CPP_REPRODUCIBLE
    CPP_EXECUTABLE CPP_PROCESS_TYPE CPP_RUN_ARGS CPP_LAUNCH_MODE CPP_SHUTDOWN_TIMEOUT
    CPP_BUNDLE_LIBS CPP_WEB_CONCURRENCY CPP_BUILD_ENV_VARS CPP_VERBOSE
    NTGCALLS_URL NTGCALLS_SHA256 NTGCALLS_DIR
)

declare -gA CONFIG_DEFAULTS=(
    [CPP_COMPILER]="auto"
    [CPP_STANDARD]="auto"
    [CPP_BUILD_SYSTEM]="auto"
    [CPP_BUILD_TYPE]="Release"
    [CPP_GENERATOR]="auto"
    [CPP_JOBS]="auto"
    [CPP_DEPS]="auto"
    [CPP_BOOST_COMPONENTS]=""
    [CPP_APT_PACKAGES]=""
    [CPP_STRICT_DEPS]="1"
    [CPP_APT_LOCKFILE]="auto"
    [CPP_CMAKE_ARGS]=""
    [CPP_CMAKE_TARGETS]=""
    [CPP_CMAKE_INSTALL]="auto"
    [CPP_MAKE_ARGS]=""
    [CPP_MAKE_TARGETS]=""
    [CPP_SOURCE_DIR]="."
    [CPP_BUILD_DIR_NAME]="build"
    [CPP_BUILD_TESTS]="0"
    [CPP_PRUNE_BUILD]="1"
    [CPP_STRIP]="0"
    [CPP_EXTRA_CFLAGS]=""
    [CPP_EXTRA_CXXFLAGS]=""
    [CPP_EXTRA_LDFLAGS]=""
    [CPP_REPRODUCIBLE]="1"
    [CPP_EXECUTABLE]=""
    [CPP_PROCESS_TYPE]="worker"
    [CPP_RUN_ARGS]=""
    [CPP_LAUNCH_MODE]="exec"
    [CPP_SHUTDOWN_TIMEOUT]="25"
    [CPP_BUNDLE_LIBS]="auto"
    [CPP_WEB_CONCURRENCY]="0"
    [CPP_BUILD_ENV_VARS]=""
    [CPP_VERBOSE]="0"
    [NTGCALLS_URL]=""
    [NTGCALLS_SHA256]=""
    [NTGCALLS_DIR]=""
)

function config::_enum() {
    local key="${1}" value="${2}"
    shift 2
    local allowed
    for allowed in "$@"; do
        [[ "${value}" == "${allowed}" ]] && return 0
    done
    CONFIG_ERROR="${key} must be one of: $* (got '${value}')"
    return 1
}

function config::_int_range() {
    local key="${1}" value="${2}" min="${3}" max="${4}"
    if [[ "${value}" =~ ^[0-9]{1,4}$ ]] && ((10#${value} >= min && 10#${value} <= max)); then
        return 0
    fi
    CONFIG_ERROR="${key} must be an integer from ${min} to ${max} (got '${value}')"
    return 1
}

function config::_regex() {
    local key="${1}" value="${2}" regex="${3}" description="${4}"
    if [[ "${#value}" -gt 1000 ]]; then
        CONFIG_ERROR="${key} is too long (maximum 1000 characters)"
        return 1
    fi
    if [[ "${value}" =~ ${regex} ]]; then
        return 0
    fi
    CONFIG_ERROR="${key} ${description} (got '${value}')"
    return 1
}

# Relative path without '..' components or a leading slash.
function config::_relative_path() {
    local key="${1}" value="${2}"
    if [[ "${value}" == "." ]]; then
        return 0
    fi
    if [[ "${value}" =~ ^[A-Za-z0-9_+-][A-Za-z0-9_.+-]*(/[A-Za-z0-9_+-][A-Za-z0-9_.+-]*)*$ ]]; then
        return 0
    fi
    CONFIG_ERROR="${key} must be a relative path made of letters, digits and _.+- with no '..' (got '${value}')"
    return 1
}

function config::_deps_list() {
    local key="${1}" value="${2}"
    [[ "${value}" == "auto" || "${value}" == "none" ]] && return 0
    if [[ ! "${value}" =~ ^[a-z0-9-]+(,[a-z0-9-]+)*$ ]]; then
        CONFIG_ERROR="${key} must be 'auto', 'none' or a comma-separated list (got '${value}')"
        return 1
    fi
    local dep known found
    local -a deps
    IFS=',' read -r -a deps <<<"${value}"
    for dep in "${deps[@]}"; do
        found=0
        for known in "${CPP_KNOWN_DEPS[@]}"; do
            [[ "${dep}" == "${known}" ]] && found=1
        done
        if [[ "${found}" == "0" ]]; then
            CONFIG_ERROR="${key} contains unknown dependency '${dep}'. Known: ${CPP_KNOWN_DEPS[*]}. Use CPP_APT_PACKAGES for anything else."
            return 1
        fi
    done
}

function config::_apt_packages() {
    local key="${1}" value="${2}"
    [[ -z "${value}" ]] && return 0
    local pkg count=0
    for pkg in ${value//,/ }; do
        if [[ ! "${pkg}" =~ ^[a-z0-9][a-z0-9+.-]*(=[A-Za-z0-9.+:~-]+)?$ ]]; then
            CONFIG_ERROR="${key} contains an invalid Debian package name '${pkg}'"
            return 1
        fi
        ((++count))
    done
    if ((count > 40)); then
        CONFIG_ERROR="${key} lists ${count} packages; the maximum is 40"
        return 1
    fi
}

function config::_env_var_names() {
    local key="${1}" value="${2}"
    [[ -z "${value}" ]] && return 0
    local name
    for name in ${value//,/ }; do
        if [[ ! "${name}" =~ ^[A-Z_][A-Z0-9_]*$ ]]; then
            CONFIG_ERROR="${key} must list upper-case variable names (got '${name}')"
            return 1
        fi
        if [[ "${name}" =~ ^(PATH|CPATH|HOME|SHELL|USER|IFS|ENV|PS4|PROMPT_COMMAND|STACK|BUILD_DIR|CACHE_DIR|ENV_DIR|LD_.*|BASH.*|LIBRARY_PATH|PKG_CONFIG.*|CC|CXX|CFLAGS|CXXFLAGS|CPPFLAGS|LDFLAGS|CMAKE_.*)$ ]]; then
            CONFIG_ERROR="${key} may not pass through the reserved variable '${name}'"
            return 1
        fi
    done
}

# Validate one value for one key. Returns 0 if valid; otherwise sets CONFIG_ERROR and returns 1.
function config::validate() {
    local key="${1}" value="${2}"
    case "${key}" in
        CPP_COMPILER) config::_enum "${key}" "${value}" auto gcc clang ;;
        CPP_STANDARD) config::_enum "${key}" "${value}" auto 17 20 ;;
        CPP_BUILD_SYSTEM) config::_enum "${key}" "${value}" auto cmake make meson direct ;;
        CPP_BUILD_TYPE) config::_enum "${key}" "${value}" Release Debug RelWithDebInfo MinSizeRel ;;
        CPP_GENERATOR) config::_enum "${key}" "${value}" auto ninja make ;;
        CPP_JOBS)
            [[ "${value}" == "auto" ]] && return 0
            config::_int_range "${key}" "${value}" 1 64
            ;;
        CPP_DEPS) config::_deps_list "${key}" "${value}" ;;
        CPP_BOOST_COMPONENTS)
            [[ -z "${value}" ]] && return 0
            config::_regex "${key}" "${value}" '^[a-z0-9_]+(,[a-z0-9_]+)*$' "must be a comma-separated list of Boost component names such as system,thread"
            ;;
        CPP_APT_PACKAGES) config::_apt_packages "${key}" "${value}" ;;
        CPP_STRICT_DEPS | CPP_BUILD_TESTS | CPP_PRUNE_BUILD | CPP_STRIP | CPP_REPRODUCIBLE | CPP_WEB_CONCURRENCY | CPP_VERBOSE)
            config::_enum "${key}" "${value}" 0 1
            ;;
        CPP_APT_LOCKFILE | CPP_BUNDLE_LIBS | CPP_CMAKE_INSTALL) config::_enum "${key}" "${value}" auto 0 1 ;;
        CPP_CMAKE_ARGS | CPP_MAKE_ARGS)
            config::_regex "${key}" "${value}" '^[A-Za-z0-9_@%+=:,./; -]*$' "may only contain letters, digits and _@%+=:,./;- and spaces (no quotes, \$, backticks or other shell syntax)"
            ;;
        CPP_EXTRA_CFLAGS | CPP_EXTRA_CXXFLAGS | CPP_EXTRA_LDFLAGS)
            config::_regex "${key}" "${value}" '^[A-Za-z0-9_@%+=:,./ -]*$' "may only contain letters, digits and _@%+=:,./- and spaces"
            ;;
        CPP_CMAKE_TARGETS | CPP_MAKE_TARGETS)
            [[ -z "${value}" ]] && return 0
            config::_regex "${key}" "${value}" '^[A-Za-z0-9_.+:/-]+( [A-Za-z0-9_.+:/-]+)*$' "must be a space-separated list of target names"
            ;;
        CPP_SOURCE_DIR | CPP_BUILD_DIR_NAME)
            if [[ "${key}" == "CPP_BUILD_DIR_NAME" ]]; then
                config::_regex "${key}" "${value}" '^[A-Za-z0-9_+-][A-Za-z0-9_.+-]*$' "must be a single directory name (letters, digits, _.+-; may not start with '.')"
            else
                config::_relative_path "${key}" "${value}"
            fi
            ;;
        CPP_EXECUTABLE)
            [[ -z "${value}" ]] && return 0
            config::_regex "${key}" "${value}" '^[A-Za-z0-9_][A-Za-z0-9_.+-]*$' "must be a file name without a path"
            ;;
        CPP_PROCESS_TYPE) config::_regex "${key}" "${value}" '^[a-z][a-z0-9_-]{0,30}$' "must be a Heroku process type name such as worker or web" ;;
        CPP_RUN_ARGS)
            config::_regex "${key}" "${value}" '^[A-Za-z0-9_@%+=:,./ ${}-]*$' "may only contain letters, digits, spaces, \${VAR} references and _@%+=:,./-"
            ;;
        CPP_LAUNCH_MODE) config::_enum "${key}" "${value}" exec supervise ;;
        CPP_SHUTDOWN_TIMEOUT) config::_int_range "${key}" "${value}" 1 30 ;;
        CPP_BUILD_ENV_VARS) config::_env_var_names "${key}" "${value}" ;;
        NTGCALLS_URL)
            [[ -z "${value}" ]] && return 0
            config::_regex "${key}" "${value}" '^https://[A-Za-z0-9._~:/?&=%+@-]+$' "must be an https:// URL"
            ;;
        NTGCALLS_SHA256)
            [[ -z "${value}" ]] && return 0
            config::_regex "${key}" "${value}" '^[0-9a-fA-F]{64}$' "must be a 64 character hexadecimal SHA-256"
            ;;
        NTGCALLS_DIR)
            [[ -z "${value}" ]] && return 0
            config::_relative_path "${key}" "${value}"
            ;;
        *)
            CONFIG_ERROR="${key} is not a recognised setting"
            return 1
            ;;
    esac
}

function config::_is_known_key() {
    local key="${1}" known
    for known in "${CONFIG_KEYS[@]}"; do
        [[ "${key}" == "${known}" ]] && return 0
    done
    return 1
}

# Store a validated value, or print an error and abort the build.
function config::_set_checked() {
    local key="${1}" value="${2}" source="${3}"
    value="${value%$'\r'}"
    if ! config::validate "${key}" "${value}"; then
        output::error <<EOF
        Error: Invalid configuration.

        ${CONFIG_ERROR}
        Source: ${source}

        See CONFIGURATION.md for the list of settings and their allowed values.
EOF
        utils::die "config::invalid" "${key}"
    fi
    CPP_CONFIG["${key}"]="${value}"
    CPP_CONFIG_SOURCE["${key}"]="${source}"
}

# Parse `.cpp-buildpack`: KEY=VALUE lines, `#` comments, optional single/double quotes around the value.
function config::_load_file() {
    local file="${1}" line key value line_number=0
    while IFS= read -r line || [[ -n "${line}" ]]; do
        ((++line_number))
        line="${line%$'\r'}"
        # trim leading/trailing whitespace
        line="${line#"${line%%[![:space:]]*}"}"
        line="${line%"${line##*[![:space:]]}"}"
        [[ -z "${line}" || "${line}" == \#* ]] && continue
        if [[ ! "${line}" =~ ^([A-Z][A-Z0-9_]*)[[:space:]]*=[[:space:]]*(.*)$ ]]; then
            output::error <<EOF
        Error: Invalid line ${line_number} in .cpp-buildpack: expected KEY=VALUE.
EOF
            utils::die "config::invalid-file" "line ${line_number}"
        fi
        key="${BASH_REMATCH[1]}"
        value="${BASH_REMATCH[2]}"
        if [[ "${value}" =~ ^\"(.*)\"$ || "${value}" =~ ^\'(.*)\'$ ]]; then
            value="${BASH_REMATCH[1]}"
        fi
        if ! config::_is_known_key "${key}"; then
            output::error <<EOF
        Error: Unknown setting '${key}' on line ${line_number} of .cpp-buildpack.

        Known settings: ${CONFIG_KEYS[*]}
EOF
            utils::die "config::unknown-key" "${key}"
        fi
        config::_set_checked "${key}" "${value}" ".cpp-buildpack line ${line_number}"
    done <"${file}"
}

# Usage: config::load <build-dir> <env-dir>
function config::load() {
    local build_dir="${1}" env_dir="${2}" key

    for key in "${CONFIG_KEYS[@]}"; do
        CPP_CONFIG["${key}"]="${CONFIG_DEFAULTS[${key}]}"
        CPP_CONFIG_SOURCE["${key}"]="default"
    done

    if [[ -f "${build_dir}/.cpp-buildpack" ]]; then
        config::_load_file "${build_dir}/.cpp-buildpack"
    fi

    for key in "${CONFIG_KEYS[@]}"; do
        if [[ -v "${key}" ]]; then
            config::_set_checked "${key}" "${!key}" "environment variable"
        fi
    done

    if [[ -d "${env_dir}" ]]; then
        local name_path name
        for name_path in "${env_dir}"/*; do
            [[ -f "${name_path}" ]] || continue
            name="$(basename "${name_path}")"
            if config::_is_known_key "${name}"; then
                config::_set_checked "${name}" "$(<"${name_path}")" "config var"
            elif [[ "${name}" == CPP_* ]]; then
                output::warning <<EOF
        Warning: Ignoring unknown config var '${name}'. Check the spelling against CONFIGURATION.md.
EOF
            fi
        done
    fi

    # A TLS-protected URL without a checksum is rejected: unverified binaries are never installed.
    if [[ -n "${CPP_CONFIG[NTGCALLS_URL]}" && -z "${CPP_CONFIG[NTGCALLS_SHA256]}" ]]; then
        output::error <<EOF
        Error: NTGCALLS_URL is set but NTGCALLS_SHA256 is not.

        This buildpack refuses to install a downloaded binary whose SHA-256 it cannot verify.
        Compute it with:  sha256sum <downloaded-file>
EOF
        utils::die "config::ntgcalls-no-checksum"
    fi
    if [[ -n "${CPP_CONFIG[NTGCALLS_URL]}" && -n "${CPP_CONFIG[NTGCALLS_DIR]}" ]]; then
        output::error <<EOF
        Error: NTGCALLS_URL and NTGCALLS_DIR are both set. Use only one of them.
EOF
        utils::die "config::ntgcalls-conflict"
    fi

    # Derived values.
    if [[ "${CPP_CONFIG[CPP_JOBS]}" == "auto" ]]; then
        local cpus
        cpus="$(utils::cpu_count)"
        ((cpus > 4)) && cpus=4
        CPP_CONFIG[CPP_JOBS]="${cpus}"
    fi
}

# Print the settings that differ from the defaults (never prints secrets: only CPP_*/NTGCALLS_* keys,
# and the checksum / URL are shown only as "set").
function config::print_summary() {
    local key shown=0 value
    for key in "${CONFIG_KEYS[@]}"; do
        if [[ "${CPP_CONFIG_SOURCE[${key}]}" != "default" ]]; then
            value="${CPP_CONFIG[${key}]}"
            if [[ "${key}" == "NTGCALLS_URL" ]]; then
                value="<set>"
            fi
            echo "${key}=${value} (${CPP_CONFIG_SOURCE[${key}]})" | output::indent
            shown=1
        fi
    done
    if [[ "${shown}" == "0" ]]; then
        echo "(all defaults)" | output::indent
    fi
}

# Export allow-listed config vars (CPP_BUILD_ENV_VARS) from ENV_DIR into the build environment.
# Values are never printed.
function config::export_passthrough_env() {
    local env_dir="${1}" name
    [[ -n "${CPP_CONFIG[CPP_BUILD_ENV_VARS]}" ]] || return 0
    for name in ${CPP_CONFIG[CPP_BUILD_ENV_VARS]//,/ }; do
        if [[ -f "${env_dir}/${name}" ]]; then
            export "${name}=$(<"${env_dir}/${name}")"
        fi
    done
}
