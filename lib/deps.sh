#!/usr/bin/env bash
# Dependency registry, selection and verification.
#
# Dependencies are NEVER installed blindly: a dependency is only selected when the app asks for it
# (CPP_DEPS=...) or when the project's own files reference it (CPP_DEPS=auto), and it is only
# installed from apt when the stack image does not already provide it.

set -euo pipefail

SELECTED_DEPS=()
SELECTED_BOOST_COMPONENTS=()

# Boost components that have a libboost-<name>-dev package on Ubuntu 24.04.
BOOST_KNOWN_COMPONENTS=(atomic chrono container context coroutine date_time exception fiber filesystem graph
    iostreams json locale log math nowide program_options random regex serialization stacktrace system test thread timer wave)

# Space separated apt packages that provide a dependency's headers and libraries.
function deps::apt_packages() {
    case "${1}" in
        openssl) echo "libssl-dev" ;;
        zlib) echo "zlib1g-dev" ;;
        sqlite3) echo "libsqlite3-dev" ;;
        curl) echo "libcurl4-openssl-dev" ;;
        boost) echo "libboost-dev" ;;
        nlohmann-json) echo "nlohmann-json3-dev" ;;
        mongoc) echo "libmongoc-dev libbson-dev" ;;
        ffmpeg) echo "libavcodec-dev libavformat-dev libavutil-dev libswresample-dev libswscale-dev" ;;
        ffmpeg-cli) echo "ffmpeg" ;;
        ntgcalls) echo "" ;;
        *) echo "" ;;
    esac
}

# pkg-config modules that must exist for a dependency to count as present.
function deps::pkgconfig_modules() {
    case "${1}" in
        openssl) echo "openssl" ;;
        zlib) echo "zlib" ;;
        sqlite3) echo "sqlite3" ;;
        curl) echo "libcurl" ;;
        nlohmann-json) echo "nlohmann_json" ;;
        mongoc) echo "libmongoc-1.0 libbson-1.0" ;;
        ffmpeg) echo "libavcodec libavformat libavutil libswresample libswscale" ;;
        *) echo "" ;;
    esac
}

# Header used as a fallback / additional probe.
function deps::header_probe() {
    case "${1}" in
        openssl) echo "openssl/ssl.h" ;;
        zlib) echo "zlib.h" ;;
        sqlite3) echo "sqlite3.h" ;;
        curl) echo "curl/curl.h" ;;
        boost) echo "boost/version.hpp" ;;
        nlohmann-json) echo "nlohmann/json.hpp" ;;
        *) echo "" ;;
    esac
}

function deps::_include_dirs() {
    local triplet
    triplet="$(apt::multiarch_triplet)"
    local system_dirs="${CPP_SYSTEM_INCLUDE_DIRS:-/usr/include:/usr/include/${triplet}:/usr/local/include}"
    printf '%s\n' "${system_dirs}:${C_INCLUDE_PATH:-}:${CPLUS_INCLUDE_PATH:-}" | tr ':' '\n' | sed '/^$/d'
}

function deps::_lib_dirs() {
    local triplet
    triplet="$(apt::multiarch_triplet)"
    local system_dirs="${CPP_SYSTEM_LIB_DIRS:-/usr/lib/${triplet}:/usr/lib:/usr/local/lib:/lib/${triplet}}"
    printf '%s\n' "${system_dirs}:${LIBRARY_PATH:-}" | tr ':' '\n' | sed '/^$/d'
}

function deps::_header_exists() {
    local header="${1}" dir
    while IFS= read -r dir; do
        [[ -f "${dir}/${header}" ]] && return 0
    done < <(deps::_include_dirs)
    return 1
}

# Is the dependency usable right now (system image + any activated overlay)?
function deps::is_present() {
    local dep="${1}"
    case "${dep}" in
        ffmpeg-cli)
            command -v ffmpeg >/dev/null 2>&1
            return
            ;;
        ntgcalls)
            [[ -n "${NTGCALLS_ROOT:-}" ]]
            return
            ;;
    esac

    local modules header module
    modules="$(deps::pkgconfig_modules "${dep}")"
    header="$(deps::header_probe "${dep}")"

    if [[ -n "${modules}" ]] && command -v pkg-config >/dev/null 2>&1; then
        local all_found=1
        for module in ${modules}; do
            pkg-config --exists "${module}" 2>/dev/null || all_found=0
        done
        [[ "${all_found}" == "1" ]] && return 0
        # nlohmann-json is header-only; its pkg-config file is optional (CMake config files are used too).
        if [[ "${dep}" == "nlohmann-json" && -n "${header}" ]]; then
            deps::_header_exists "${header}"
            return
        fi
        return 1
    fi
    if [[ -n "${header}" ]]; then
        deps::_header_exists "${header}"
        return
    fi
    return 1
}

function deps::_boost_component_present() {
    local component="${1}" dir
    while IFS= read -r dir; do
        if compgen -G "${dir}/libboost_${component}.so*" >/dev/null || compgen -G "${dir}/libboost_${component}.a" >/dev/null; then
            return 0
        fi
    done < <(deps::_lib_dirs)
    return 1
}

function deps::_boost_component_known() {
    local component="${1}" known
    for known in "${BOOST_KNOWN_COMPONENTS[@]}"; do
        [[ "${component}" == "${known}" ]] && return 0
    done
    return 1
}

# Fills SELECTED_DEPS / SELECTED_BOOST_COMPONENTS from configuration and project hints.
# Usage: deps::select <source-dir>
function deps::select() {
    local source_dir="${1}"
    SELECTED_DEPS=()
    SELECTED_BOOST_COMPONENTS=()
    local mode="${CPP_CONFIG[CPP_DEPS]}"

    case "${mode}" in
        none) ;;
        auto)
            local dep
            while IFS= read -r dep; do
                [[ -n "${dep}" ]] && SELECTED_DEPS+=("${dep}")
            done < <(project::detect_deps "${source_dir}")
            ;;
        *)
            IFS=',' read -r -a SELECTED_DEPS <<<"${mode}"
            ;;
    esac

    local component has_boost=0 d
    for d in "${SELECTED_DEPS[@]+"${SELECTED_DEPS[@]}"}"; do
        [[ "${d}" == "boost" ]] && has_boost=1
    done
    if [[ -n "${CPP_CONFIG[CPP_BOOST_COMPONENTS]}" && "${has_boost}" == "0" ]]; then
        SELECTED_DEPS+=("boost")
        has_boost=1
    fi

    if [[ "${has_boost}" == "1" ]]; then
        if [[ -n "${CPP_CONFIG[CPP_BOOST_COMPONENTS]}" ]]; then
            IFS=',' read -r -a SELECTED_BOOST_COMPONENTS <<<"${CPP_CONFIG[CPP_BOOST_COMPONENTS]}"
        elif [[ "${mode}" == "auto" ]]; then
            while IFS= read -r component; do
                [[ -n "${component}" ]] && SELECTED_BOOST_COMPONENTS+=("${component}")
            done < <(project::detect_boost_components "${source_dir}")
        fi
    fi
}

# Prints apt packages needed for selected dependencies that are missing from the current environment.
function deps::missing_packages() {
    local dep component pkg
    for dep in "${SELECTED_DEPS[@]+"${SELECTED_DEPS[@]}"}"; do
        if ! deps::is_present "${dep}"; then
            for pkg in $(deps::apt_packages "${dep}"); do
                echo "${pkg}"
            done
        fi
    done
    for component in "${SELECTED_BOOST_COMPONENTS[@]+"${SELECTED_BOOST_COMPONENTS[@]}"}"; do
        if ! deps::_boost_component_known "${component}"; then
            output::warning <<EOF
        Warning: Boost component '${component}' has no known Ubuntu package name.

        Add the right libboost-*-dev package to CPP_APT_PACKAGES if the link step fails.
EOF
            continue
        fi
        if ! deps::_boost_component_present "${component}"; then
            echo "libboost-${component//_/-}-dev"
        fi
    done
}

# Verify after installation that everything selected is now usable. Honours CPP_STRICT_DEPS.
function deps::verify() {
    local dep component missing=()
    for dep in "${SELECTED_DEPS[@]+"${SELECTED_DEPS[@]}"}"; do
        [[ "${dep}" == "ntgcalls" ]] && continue
        if deps::is_present "${dep}"; then
            echo "${dep}: found" | output::indent
        else
            missing+=("${dep}")
        fi
    done
    for component in "${SELECTED_BOOST_COMPONENTS[@]+"${SELECTED_BOOST_COMPONENTS[@]}"}"; do
        deps::_boost_component_known "${component}" || continue
        if ! deps::_boost_component_present "${component}"; then
            missing+=("boost:${component}")
        fi
    done

    if [[ "${#missing[@]}" -gt 0 ]]; then
        if [[ "${CPP_CONFIG[CPP_STRICT_DEPS]}" == "1" ]]; then
            output::error <<EOF
        Error: Dependencies are still missing after installation: ${missing[*]}

        The packages could not provide the expected pkg-config modules / headers / libraries.
        Set CPP_STRICT_DEPS=0 to continue anyway (the build may then fail in the compiler or linker).
EOF
            utils::die "deps::missing" "${missing[*]}"
        fi
        output::warning <<EOF
        Warning: Continuing with missing dependencies (CPP_STRICT_DEPS=0): ${missing[*]}
EOF
    fi
}

# ---------------------------------------------------------------------------------------------
# libntgcalls (optional, never an apt package)
# ---------------------------------------------------------------------------------------------

# Rejects archives containing absolute paths or '..' components.
function deps::_archive_is_safe() {
    local archive="${1}" listing
    case "${archive}" in
        *.tar.gz | *.tgz | *.tar.xz | *.tar.bz2 | *.tar)
            listing="$(tar -tf "${archive}")" || return 1
            ;;
        *.zip)
            command -v unzip >/dev/null 2>&1 || return 2
            listing="$(unzip -Z1 "${archive}")" || return 1
            ;;
        *)
            return 3
            ;;
    esac
    if grep -qE '(^/|(^|/)\.\.(/|$))' <<<"${listing}"; then
        return 1
    fi
    return 0
}

function deps::_extract_archive() {
    local archive="${1}" dest="${2}"
    mkdir -p "${dest}"
    case "${archive}" in
        *.zip) unzip -q -o "${archive}" -d "${dest}" ;;
        *) tar -xf "${archive}" -C "${dest}" --no-same-owner ;;
    esac
}

# Make libntgcalls visible to the compiler/linker/loader and record its library directory for runtime.
function deps::_activate_ntgcalls_root() {
    local root="${1}" header lib_dir include_dir
    header="$(find "${root}" -name 'ntgcalls.h' 2>/dev/null | LC_ALL=C sort | head -n 1 || true)"
    lib_dir="$(find "${root}" \( -name 'libntgcalls*.so*' -o -name 'libntgcalls*.a' \) 2>/dev/null | LC_ALL=C sort | head -n 1 || true)"

    if [[ -z "${header}" || -z "${lib_dir}" ]]; then
        output::error <<EOF
        Error: libntgcalls was not found in the supplied files.

        Expected a header named 'ntgcalls.h' and a library named 'libntgcalls*.so' or 'libntgcalls*.a'
        somewhere under:
          ${root}
        Found:
$(find "${root}" -maxdepth 3 2>/dev/null | head -n 20 | sed 's/^/          /')
EOF
        utils::die "ntgcalls::not-found"
    fi

    include_dir="$(dirname "${header}")"
    lib_dir="$(dirname "${lib_dir}")"
    export NTGCALLS_ROOT="${root}"
    export NTGCALLS_INCLUDE_DIR="${include_dir}"
    export NTGCALLS_LIBRARY_DIR="${lib_dir}"
    export C_INCLUDE_PATH="${include_dir}${C_INCLUDE_PATH:+:${C_INCLUDE_PATH}}"
    export CPLUS_INCLUDE_PATH="${include_dir}${CPLUS_INCLUDE_PATH:+:${CPLUS_INCLUDE_PATH}}"
    export LIBRARY_PATH="${lib_dir}${LIBRARY_PATH:+:${LIBRARY_PATH}}"
    export LD_LIBRARY_PATH="${lib_dir}${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
    export CMAKE_PREFIX_PATH="${root}${CMAKE_PREFIX_PATH:+:${CMAKE_PREFIX_PATH}}"
    runtime::register_lib_dir "${lib_dir}"

    # Report unresolved shared-library dependencies of libntgcalls. This does NOT prove that voice
    # streaming works; it only tells you which system libraries are missing at load time.
    local so unresolved
    for so in "${lib_dir}"/libntgcalls*.so*; do
        [[ -f "${so}" ]] || continue
        unresolved="$(ldd "${so}" 2>/dev/null | awk '/not found/ { print $1 }' | LC_ALL=C sort -u | tr '\n' ' ' || true)"
        if [[ -n "${unresolved// /}" ]]; then
            output::warning <<EOF
        Warning: $(basename "${so}") needs shared libraries that are not available: ${unresolved}

        Add the matching Debian packages to CPP_APT_PACKAGES (for example libssl3t64 or
        the FFmpeg runtime libraries), or provide them with the library itself.
EOF
            build_data::set_string "ntgcalls_unresolved_libs" "${unresolved}"
        fi
        break
    done
    echo "libntgcalls: found header in ${include_dir#"${root}"/}, library in ${lib_dir#"${root}"/} (dependency presence only; streaming is NOT verified)" | output::indent
}

# Install libntgcalls from a vendored directory (NTGCALLS_DIR) or a checksum-verified download.
function deps::setup_ntgcalls() {
    local build_dir="${1}" cache_dir="${2}"
    local url="${CPP_CONFIG[NTGCALLS_URL]}" sha="${CPP_CONFIG[NTGCALLS_SHA256]}" local_dir="${CPP_CONFIG[NTGCALLS_DIR]}"

    if [[ -n "${local_dir}" ]]; then
        if [[ ! -d "${build_dir}/${local_dir}" ]]; then
            output::error <<EOF
        Error: NTGCALLS_DIR='${local_dir}' does not exist in your app.
EOF
            utils::die "ntgcalls::dir-missing" "${local_dir}"
        fi
        deps::_activate_ntgcalls_root "${build_dir}/${local_dir}"
        return 0
    fi

    if [[ -z "${url}" ]]; then
        output::warning <<EOF
        Warning: Your app references libntgcalls but neither NTGCALLS_URL (+ NTGCALLS_SHA256) nor
        NTGCALLS_DIR is configured. The buildpack will not download an unverified binary.
        If your CMake project builds or fetches libntgcalls itself, ignore this warning.
EOF
        return 0
    fi

    sha="${sha,,}"
    local dest="${CPP_REAL_DIR}/ntgcalls"
    local cached="${cache_dir}/cpp/ntgcalls-${sha}"

    if [[ -d "${cached}" ]]; then
        output::step "Restoring libntgcalls from cache (checksum ${sha:0:12}...)"
        rm -rf "${dest}"
        cp -a "${cached}" "${dest}"
    else
        output::step "Downloading libntgcalls (SHA-256 verified)"
        local archive_name archive
        archive_name="$(basename "${url%%\?*}")"
        archive="${CPP_TMP}/${archive_name}"
        if ! curl --proto '=https' --proto-redir '=https' --tlsv1.2 --fail --location --max-redirs 5 \
            --max-time 300 --retry 3 --silent --show-error --output "${archive}" "${url}" 2>&1 | output::filter; then
            output::error <<EOF
        Error: Downloading libntgcalls failed. Check NTGCALLS_URL and the network.
EOF
            utils::die "ntgcalls::download-failed"
        fi
        if ! echo "${sha}  ${archive}" | sha256sum --check --status; then
            rm -f "${archive}"
            output::error <<EOF
        Error: The libntgcalls download does not match NTGCALLS_SHA256.

        Expected: ${sha}
        The file was discarded. Verify the URL and the checksum, and only continue if you trust the source.
EOF
            utils::die "ntgcalls::checksum-mismatch"
        fi

        local safe_status=0
        deps::_archive_is_safe "${archive}" || safe_status=$?
        case "${safe_status}" in
            0) ;;
            2)
                output::error <<EOF
        Error: The archive is a .zip but 'unzip' is not available on this build image.
        Use a .tar.gz / .tar.xz archive instead.
EOF
                utils::die "ntgcalls::no-unzip"
                ;;
            3)
                output::error <<EOF
        Error: Unsupported archive type '${archive_name}'. Use .tar.gz, .tgz, .tar.xz, .tar.bz2, .tar or .zip.
EOF
                utils::die "ntgcalls::archive-type"
                ;;
            *)
                output::error <<EOF
        Error: The archive contains absolute paths or '..' entries and was rejected.
EOF
                utils::die "ntgcalls::unsafe-archive"
                ;;
        esac

        rm -rf "${dest}"
        local extract_output extract_status=0
        extract_output="$(deps::_extract_archive "${archive}" "${dest}" 2>&1)" || extract_status=$?
        if [[ "${extract_status}" -ne 0 ]]; then
            rm -rf "${dest}" "${archive}"
            output::error <<EOF
        Error: The libntgcalls archive could not be extracted (it may be corrupt or malformed).
        Nothing was installed. Re-create the archive and update NTGCALLS_SHA256.
EOF
            printf '%s\n' "${extract_output}" | head -n 3 | output::filter >&2
            utils::die "ntgcalls::extract-failed"
        fi
        rm -f "${archive}"
        mkdir -p "${cache_dir}/cpp"
        rm -rf "${cache_dir}/cpp/.ntgcalls-tmp.$$"
        cp -a "${dest}" "${cache_dir}/cpp/.ntgcalls-tmp.$$"
        mv "${cache_dir}/cpp/.ntgcalls-tmp.$$" "${cached}"
    fi

    # Prefer the /app view path so recorded paths survive relocation.
    deps::_activate_ntgcalls_root "${CPP_VIEW_DIR}/ntgcalls"
}
