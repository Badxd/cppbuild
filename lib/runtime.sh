#!/usr/bin/env bash
# Runtime configuration: executable discovery, Procfile validation, shared-library bundling,
# .profile.d / export scripts and release metadata.

set -euo pipefail

DISCOVERED_EXECUTABLES=()
DEFAULT_EXECUTABLE=""       # absolute (real) path
DEFAULT_EXECUTABLE_NAME=""  # name as exposed in .heroku/cpp/bin

# Glibc-family libraries must always come from the run image, never from a bundle.
RUNTIME_CORE_LIB_REGEX='^(linux-vdso|ld-linux.*|ld64|libc|libm|libdl|libpthread|librt|libresolv|libutil|libanl|libnsl|libBrokenLocale|libthread_db|libnss_[a-z0-9_]+|libmvec|libcrypt)\.so(\..*)?$'

# ---------------------------------------------------------------------------------------------
# Library directories that must be on LD_LIBRARY_PATH at runtime (relative to the app root).
# ---------------------------------------------------------------------------------------------

function runtime::libdirs_file() {
    echo "${CPP_REAL_DIR:?}/libdirs"
}

# Usage: runtime::register_lib_dir <absolute-dir>
function runtime::register_lib_dir() {
    local dir="${1}" rel
    # Map the /app view path onto the real build directory.
    if [[ "${dir}" == "${CPP_VIEW_DIR}"* ]]; then
        dir="${CPP_REAL_DIR}${dir#"${CPP_VIEW_DIR}"}"
    fi
    if [[ "${dir}" != "${BUILD_DIR}/"* ]]; then
        return 0
    fi
    rel="${dir#"${BUILD_DIR}"/}"
    if [[ ! "${rel}" =~ ^[A-Za-z0-9_./+-]+$ ]]; then
        output::warning <<EOF
        Warning: Not adding '${rel}' to LD_LIBRARY_PATH (unusual characters in the path).
EOF
        return 0
    fi
    mkdir -p "${CPP_REAL_DIR}"
    local file
    file="$(runtime::libdirs_file)"
    touch "${file}"
    grep -qxF "${rel}" "${file}" || echo "${rel}" >>"${file}"
}

# Register every directory below the build tree that contains a shared library.
function runtime::register_built_lib_dirs() {
    local build_dir="${1}" dir
    local binary_dir="${build_dir}/${CPP_CONFIG[CPP_BUILD_DIR_NAME]}"
    [[ -d "${binary_dir}" ]] || return 0
    while IFS= read -r dir; do
        runtime::register_lib_dir "${dir}"
    done < <(find "${binary_dir}" -type f -name '*.so*' -not -path '*/CMakeFiles/*' -exec dirname {} \; 2>/dev/null | LC_ALL=C sort -u)
    return 0
}

# Register the private library directories of the apt overlay (see apt::private_lib_dirs), for example the
# pulseaudio/ directory that holds libpulsecommon-*.so. Runs on every build, so it also covers overlays that
# were restored from the cache.
function runtime::register_overlay_lib_dirs() {
    local root entry
    root="${CPP_REAL_DIR}/apt/root"
    [[ -d "${root}" ]] || return 0
    while IFS= read -r entry; do
        [[ -n "${entry}" ]] && runtime::register_lib_dir "${root}${entry}"
    done < <(apt::private_lib_dirs "${root}")
    return 0
}

# Library directories (relative to the app root, one per line) that are on LD_LIBRARY_PATH at runtime, in order.
# Single source of truth for .profile.d/cpp.sh and for the build-time checks.
function runtime::lib_dirs_rel() {
    local triplet candidate rel
    triplet="$(apt::multiarch_triplet)"
    for candidate in install/lib install/lib64 "install/lib/${triplet}" \
        "apt/root/usr/lib/${triplet}" apt/root/usr/lib "apt/root/lib/${triplet}" lib; do
        [[ -d "${CPP_REAL_DIR}/${candidate}" ]] && echo ".heroku/cpp/${candidate}"
    done
    if [[ -f "$(runtime::libdirs_file)" ]]; then
        while IFS= read -r rel; do
            [[ -n "${rel}" ]] && echo "${rel}"
        done <"$(runtime::libdirs_file)"
    fi
    return 0
}

# The runtime LD_LIBRARY_PATH expressed with real build-directory paths (colon separated), so the build can
# test a program the way the dyno will start it.
function runtime::runtime_ld_path() {
    local rel out=""
    while IFS= read -r rel; do
        [[ -n "${rel}" ]] && out+="${BUILD_DIR}/${rel}:"
    done < <(runtime::lib_dirs_rel)
    printf '%s' "${out%:}"
}

# ---------------------------------------------------------------------------------------------
# Executable discovery
# ---------------------------------------------------------------------------------------------

function runtime::_is_elf_executable() {
    local file="${1}"
    [[ -f "${file}" && -x "${file}" && ! -L "${file}" ]] || return 1
    [[ "$(head -c 4 "${file}" 2>/dev/null | od -An -c | tr -d ' ')" == "177ELF" ]] || return 1
    # Executables are ET_EXEC, or ET_DYN (PIE) with an interpreter; shared libraries have no INTERP.
    local header
    header="$(readelf -hlW "${file}" 2>/dev/null)" || return 1
    if grep -qE 'Type:[[:space:]]+EXEC' <<<"${header}"; then
        return 0
    fi
    grep -qE '^[[:space:]]*INTERP' <<<"${header}"
}

# Finds ELF executables produced by the build (newer than the marker file) plus everything in the
# CMake install prefix. Fills DISCOVERED_EXECUTABLES.
# Usage: runtime::discover_executables <build-dir> <marker-file>
function runtime::discover_executables() {
    local build_dir="${1}" marker="${2}" file
    DISCOVERED_EXECUTABLES=()
    local -A seen=()

    while IFS= read -r -d '' file; do
        if runtime::_is_elf_executable "${file}"; then
            if [[ -z "${seen[${file}]:-}" ]]; then
                seen["${file}"]=1
                DISCOVERED_EXECUTABLES+=("${file}")
            fi
        fi
    done < <(
        find "${build_dir}" -maxdepth 6 \
            \( -name .git -o -name .heroku -o -name node_modules -o -name CMakeFiles -o -name _deps -o -name Testing -o -name .cache \) -prune \
            -o -type f -perm -u+x -newer "${marker}" -print0 2>/dev/null
        if [[ -d "${CPP_REAL_DIR}/install" ]]; then
            find "${CPP_REAL_DIR}/install" -maxdepth 3 -type f -perm -u+x \( -path '*/bin/*' -o -path '*/sbin/*' \) -print0 2>/dev/null
        fi
    )
    if [[ "${#DISCOVERED_EXECUTABLES[@]}" -gt 1 ]]; then
        local sorted=()
        while IFS= read -r file; do
            sorted+=("${file}")
        done < <(printf '%s\n' "${DISCOVERED_EXECUTABLES[@]}" | LC_ALL=C sort)
        DISCOVERED_EXECUTABLES=("${sorted[@]}")
    fi
    return 0
}

function runtime::_looks_like_test() {
    local name="${1}"
    [[ "${name}" =~ (^test[_-]|[_-]tests?$|^tests?$|_unittest$|^unit[_-]?tests?$|[_-]benchmark$|^bench) ]]
}

# Chooses the default executable (CPP_EXECUTABLE, or an unambiguous automatic choice).
# Usage: runtime::select_default_executable <source-dir>
function runtime::select_default_executable() {
    local source_dir="${1}"
    DEFAULT_EXECUTABLE=""
    DEFAULT_EXECUTABLE_NAME=""
    local wanted="${CPP_CONFIG[CPP_EXECUTABLE]}" exe name

    if [[ -n "${wanted}" ]]; then
        for exe in "${DISCOVERED_EXECUTABLES[@]+"${DISCOVERED_EXECUTABLES[@]}"}"; do
            if [[ "$(basename "${exe}")" == "${wanted}" ]]; then
                DEFAULT_EXECUTABLE="${exe}"
                DEFAULT_EXECUTABLE_NAME="${wanted}"
                return 0
            fi
        done
        output::error <<EOF
        Error: CPP_EXECUTABLE='${wanted}' was not produced by the build.

        Executables found: $(printf '%s ' "${DISCOVERED_EXECUTABLES[@]+"${DISCOVERED_EXECUTABLES[@]##*/}"}")
        Check the target name in your CMakeLists.txt/Makefile, or CPP_CMAKE_TARGETS / CPP_MAKE_TARGETS.
EOF
        utils::die "runtime::executable-not-found" "${wanted}"
    fi

    case "${#DISCOVERED_EXECUTABLES[@]}" in
        0) return 0 ;;
        1)
            DEFAULT_EXECUTABLE="${DISCOVERED_EXECUTABLES[0]}"
            DEFAULT_EXECUTABLE_NAME="$(basename "${DEFAULT_EXECUTABLE}")"
            return 0
            ;;
    esac

    # Several executables: narrow down by project name, then drop test/benchmark programs.
    local project_name
    project_name="$(project::cmake_project_name "${source_dir}")"
    local -a candidates=()
    if [[ -n "${project_name}" ]]; then
        for exe in "${DISCOVERED_EXECUTABLES[@]}"; do
            name="$(basename "${exe}")"
            if [[ "${name,,}" == "${project_name,,}" ]]; then
                candidates+=("${exe}")
            fi
        done
    fi
    if [[ "${#candidates[@]}" -ne 1 ]]; then
        candidates=()
        for exe in "${DISCOVERED_EXECUTABLES[@]}"; do
            name="$(basename "${exe}")"
            runtime::_looks_like_test "${name}" || candidates+=("${exe}")
        done
    fi
    if [[ "${#candidates[@]}" -eq 1 ]]; then
        DEFAULT_EXECUTABLE="${candidates[0]}"
        DEFAULT_EXECUTABLE_NAME="$(basename "${DEFAULT_EXECUTABLE}")"
        return 0
    fi

    output::warning <<EOF
        Warning: The build produced several executables and none could be chosen automatically:

$(printf '          %s\n' "${DISCOVERED_EXECUTABLES[@]##*/}")

        No default process type will be created. Set CPP_EXECUTABLE=<name> or add a Procfile.
EOF
    return 0
}

# Expose discovered executables (and cpp-launch) in .heroku/cpp/bin via relative symlinks.
function runtime::link_executables() {
    local bin_dir="${CPP_REAL_DIR}/bin" exe name rel
    mkdir -p "${bin_dir}"
    for exe in "${DISCOVERED_EXECUTABLES[@]+"${DISCOVERED_EXECUTABLES[@]}"}"; do
        name="$(basename "${exe}")"
        [[ "${name}" == "cpp-launch" ]] && continue
        if [[ -e "${bin_dir}/${name}" ]]; then
            output::warning <<EOF
        Warning: Two executables are named '${name}'; only the first is exposed on PATH.
EOF
            continue
        fi
        rel="$(realpath --relative-to="${bin_dir}" "${exe}")"
        ln -s "${rel}" "${bin_dir}/${name}"
    done
}

function runtime::install_launcher() {
    local bin_dir="${CPP_REAL_DIR}/bin"
    mkdir -p "${bin_dir}"
    cp "${BUILDPACK_DIR}/vendor/cpp-launch" "${bin_dir}/cpp-launch"
    chmod 755 "${bin_dir}/cpp-launch"
    cp "${BUILDPACK_DIR}/vendor/cpp-check-libs" "${bin_dir}/cpp-check-libs"
    chmod 755 "${bin_dir}/cpp-check-libs"
}

# ---------------------------------------------------------------------------------------------
# Shared libraries
# ---------------------------------------------------------------------------------------------

# Make the app self-contained: copy shared libraries that resolve outside the slug (and are not part
# of the C library) into .heroku/cpp/lib, because the run image only provides a minimal package set.
# Usage: runtime::bundle_libraries
function runtime::bundle_libraries() {
    local mode="${CPP_CONFIG[CPP_BUNDLE_LIBS]}"
    local lib_dir="${CPP_REAL_DIR}/lib"
    local -a targets=("${DISCOVERED_EXECUTABLES[@]+"${DISCOVERED_EXECUTABLES[@]}"}")
    local file

    # Also inspect built shared libraries.
    if [[ -d "${CPP_REAL_DIR}/install" ]]; then
        while IFS= read -r -d '' file; do
            targets+=("${file}")
        done < <(find "${CPP_REAL_DIR}/install" -maxdepth 3 -type f -name '*.so*' -print0 2>/dev/null)
    fi
    # The FFmpeg command-line tools installed by the apt overlay (CPP_DEPS=ffmpeg-cli) are not built by the app,
    # but they need the same treatment: libraries that only exist on the build image must be bundled.
    local tool
    for tool in ffmpeg ffprobe; do
        [[ -x "${CPP_REAL_DIR}/apt/root/usr/bin/${tool}" ]] && targets+=("${CPP_REAL_DIR}/apt/root/usr/bin/${tool}")
    done
    [[ "${#targets[@]}" -gt 0 ]] || return 0

    local -A bundled=() outside=()
    local -a missing=()
    local target line soname path
    for target in "${targets[@]}"; do
        while IFS= read -r line; do
            if [[ "${line}" =~ ^[[:space:]]*([^[:space:]]+)[[:space:]]+=\>[[:space:]]+not[[:space:]]+found ]]; then
                missing+=("${BASH_REMATCH[1]} (needed by $(basename "${target}"))")
            elif [[ "${line}" =~ ^[[:space:]]*([^[:space:]]+)[[:space:]]+=\>[[:space:]]+(/[^[:space:]]+) ]]; then
                soname="${BASH_REMATCH[1]}"
                path="${BASH_REMATCH[2]}"
                [[ "${soname}" =~ ${RUNTIME_CORE_LIB_REGEX} ]] && continue
                # Already inside the slug (overlay, install prefix, build tree, app sources).
                case "${path}" in
                    "${BUILD_DIR}"/* | "${CPP_VIEW_DIR}"/* | "${CPP_REAL_DIR}"/*) continue ;;
                esac
                outside["${soname}"]="${path}"
            fi
        done < <(ldd "${target}" 2>/dev/null || true)
    done

    if [[ "${#missing[@]}" -gt 0 ]]; then
        output::warning <<EOF
        Warning: Shared libraries could not be resolved at build time:

$(printf '          %s\n' "${missing[@]}")

        The app is likely to fail at startup. Install the packages that provide them via
        CPP_APT_PACKAGES, or link the libraries statically.
EOF
        build_data::set_string "unresolved_libs" "${missing[*]}"
    fi

    [[ "${#outside[@]}" -gt 0 ]] || return 0

    if [[ "${mode}" == "0" ]]; then
        output::notice <<EOF
        Note: The app needs these libraries from the run image (CPP_BUNDLE_LIBS=0, not bundled):

$(printf '          %s\n' "${!outside[@]}" | LC_ALL=C sort)

        Heroku's run image does not guarantee they exist. Set CPP_BUNDLE_LIBS=1 to copy them into the slug.
EOF
        return 0
    fi

    mkdir -p "${lib_dir}"
    local count=0
    for soname in "${!outside[@]}"; do
        cp -L "${outside[${soname}]}" "${lib_dir}/${soname}"
        bundled["${soname}"]=1
        ((++count))
    done
    output::step "Bundled ${count} shared librar$([[ ${count} -eq 1 ]] && echo y || echo ies) from the build image"
    printf '%s\n' "${!bundled[@]}" | LC_ALL=C sort | sed 's/^/       /'
    build_data::set_raw "bundled_lib_count" "${count}"
}

# ---------------------------------------------------------------------------------------------
# Dynamic/static linkage and loader diagnostics (used for FFmpeg)
# ---------------------------------------------------------------------------------------------

# Prints one of: dynamic | static | not-elf | missing
#   dynamic  an ELF file with a program interpreter (needs the dynamic loader and its shared libraries)
#   static   an ELF file without an interpreter (statically linked, including static-PIE)
function runtime::elf_linkage() {
    local file="${1}"
    if [[ ! -f "${file}" ]]; then
        echo "missing"
        return 0
    fi
    if [[ "$(head -c 4 "${file}" 2>/dev/null | od -An -c | tr -d ' ')" != "177ELF" ]]; then
        echo "not-elf"
        return 0
    fi
    local program_headers
    program_headers="$(readelf -lW "${file}" 2>/dev/null || true)"
    if grep -qE '^[[:space:]]*INTERP' <<<"${program_headers}"; then
        echo "dynamic"
    else
        echo "static"
    fi
    return 0
}

# Prints the shared libraries a dynamic executable cannot resolve (one soname per line) when it runs with the
# given LD_LIBRARY_PATH. Nothing is printed for static executables.
# Usage: runtime::unresolved_libs <file> [ld-library-path]
function runtime::unresolved_libs() {
    local file="${1}" ld_path="${2-}"
    {
        LD_LIBRARY_PATH="${ld_path}" ldd "${file}" 2>/dev/null | awk '/=> not found/ { print $1 }' | LC_ALL=C sort -u
    } || true
}

# Checks one media tool (ffmpeg / ffprobe): linkage, unresolved libraries under the *runtime* library path,
# and a real `-version` launch. Honours CPP_STRICT_DEPS (error) / 0 (warning). Never silent.
# Usage: runtime::_verify_media_tool <name> <path> <runtime-ld-path>
function runtime::_verify_media_tool() {
    local name="${1}" path="${2}" ld_path="${3}"
    local linkage unresolved launch_out launch_rc=0
    linkage="$(runtime::elf_linkage "${path}")"
    build_data::set_string "${name}_linkage" "${linkage}"

    case "${linkage}" in
        static)
            echo "${name}: statically linked, no shared libraries to resolve" | output::indent
            ;;
        dynamic)
            echo "${name}: dynamically linked" | output::indent
            ;;
        *)
            output::warning <<EOF
        Warning: ${name} (${path}) is not an ELF executable (${linkage}); its libraries cannot be checked.
EOF
            return 0
            ;;
    esac

    case "${path}" in
        "${BUILD_DIR}"/* | "${CPP_VIEW_DIR}"/* | "${CPP_REAL_DIR}"/*) ;;
        *)
            output::warning <<EOF
        Warning: ${name} was found at ${path}, which belongs to the build image and NOT to your slug.
        Heroku does not guarantee that the run image provides it. If the dyno reports '${name}: not found',
        ship your own copy of the program inside your repository (a static build is the most portable choice).
EOF
            ;;
    esac

    unresolved=""
    if [[ "${linkage}" == "dynamic" ]]; then
        unresolved="$(runtime::unresolved_libs "${path}" "${ld_path}" | tr '\n' ' ')"
    fi
    launch_out="$(LD_LIBRARY_PATH="${ld_path}" "${path}" -version 2>&1)" || launch_rc=$?

    if [[ -z "${unresolved// /}" && "${launch_rc}" -eq 0 ]]; then
        echo "${name}: launches ($(head -n 1 <<<"${launch_out}" | cut -c1-80))" | output::indent
        build_data::set_string "${name}_unresolved_libs" ""
        return 0
    fi

    build_data::set_string "${name}_unresolved_libs" "${unresolved}"
    local hint=""
    if [[ "${unresolved}" == *libpulse* ]]; then
        hint="
        libpulsecommon-*.so belongs to the libpulse0 package (the PulseAudio client library, not the audio
        server). libpulse0 keeps it in a private pulseaudio/ directory. The buildpack adds that directory to
        LD_LIBRARY_PATH when it is inside the slug; it is not in this one."
    fi
    if [[ "${unresolved}" == *libblas* || "${unresolved}" == *liblapack* ]]; then
        hint+="
        libblas.so.3 / liblapack.so.3 are provided through update-alternatives: the package ships the file in
        a blas/ or lapack/ subdirectory and its postinst creates the name the loader needs. The buildpack
        recreates those links when it unpacks the packages; if they are still missing, the overlay was built
        by an older buildpack version (rebuild without the cache) or the package is not in the slug."
    fi
    local launch_summary
    launch_summary="$(head -n 3 <<<"${launch_out}" | tr '\n' ' ' | cut -c1-300)"
    local label="Warning"
    [[ "${CPP_CONFIG[CPP_STRICT_DEPS]}" == "1" ]] && label="Error"
    local report
    report="$(
        cat <<EOF
        ${label}: ${name} cannot load all of its shared libraries (${path}).

        Unresolved libraries: ${unresolved:-none reported by ldd}
        Launch result (exit ${launch_rc}): ${launch_summary}${hint}

        Next steps:
          - Run 'heroku run cpp-check-libs ${name}' on a one-off dyno for a detailed report.
          - Add the Debian package that provides the missing library to CPP_APT_PACKAGES.
          - Set CPP_STRICT_DEPS=0 to continue anyway; ${name} will then fail when your app starts it.
EOF
    )"
    if [[ "${CPP_CONFIG[CPP_STRICT_DEPS]}" == "1" ]]; then
        output::error <<<"${report}"
        utils::die "${name}::unresolved-libs" "${unresolved:-launch-failed}"
    fi
    output::warning <<<"${report}"$'\n'"        (continuing because CPP_STRICT_DEPS=0)"
    return 0
}

# FFmpeg runtime verification. Runs when CPP_DEPS contains ffmpeg-cli or the apt overlay provides ffmpeg.
# It tests the tools the way the dyno starts them: with the runtime LD_LIBRARY_PATH, not the build image's.
function runtime::verify_ffmpeg() {
    local dep wanted=0 overlay_bin="${CPP_REAL_DIR}/apt/root/usr/bin"
    for dep in "${SELECTED_DEPS[@]+"${SELECTED_DEPS[@]}"}"; do
        [[ "${dep}" == "ffmpeg-cli" ]] && wanted=1
    done
    [[ "${wanted}" == "1" || -x "${overlay_bin}/ffmpeg" ]] || return 0

    output::step "Verifying FFmpeg runtime libraries"
    local ld_path tool path
    ld_path="$(runtime::runtime_ld_path)"
    for tool in ffmpeg ffprobe; do
        path=""
        if [[ -x "${overlay_bin}/${tool}" ]]; then
            path="${overlay_bin}/${tool}"
        elif [[ "${tool}" == "ffmpeg" ]]; then
            path="$(command -v ffmpeg 2>/dev/null || true)"
        fi
        [[ -n "${path}" ]] || continue
        runtime::_verify_media_tool "${tool}" "${path}" "${ld_path}"
    done
    return 0
}

# ---------------------------------------------------------------------------------------------
# Procfile
# ---------------------------------------------------------------------------------------------

# Validate the app's Procfile (Heroku itself reads and runs it). Only warns; never fails the build.
# Usage: runtime::validate_procfile <build-dir>
function runtime::validate_procfile() {
    local build_dir="${1}" procfile="${1}/Procfile"
    if [[ ! -f "${procfile}" ]]; then
        build_data::set_raw "procfile_present" "false"
        return 0
    fi
    build_data::set_raw "procfile_present" "true"

    if grep -q $'\r' "${procfile}"; then
        output::warning <<EOF
        Warning: Procfile has Windows (CRLF) line endings, which can break process commands.
        Convert it with:  sed -i 's/\\r\$//' Procfile
EOF
    fi

    local line line_number=0 type command first valid=0 types=""
    while IFS= read -r line || [[ -n "${line}" ]]; do
        ((++line_number))
        line="${line%$'\r'}"
        [[ -z "${line//[[:space:]]/}" || "${line}" =~ ^[[:space:]]*# ]] && continue
        if [[ ! "${line}" =~ ^([A-Za-z0-9_-]+):[[:space:]]+(.+)$ ]]; then
            output::warning <<EOF
        Warning: Procfile line ${line_number} is not in 'type: command' form and will be ignored by Heroku:
          ${line}
EOF
            continue
        fi
        type="${BASH_REMATCH[1]}"
        command="${BASH_REMATCH[2]}"
        if [[ ! "${type}" =~ ^[a-z][a-z0-9_-]*$ ]]; then
            output::warning <<EOF
        Warning: Procfile process type '${type}' should be lower-case letters, digits, '_' or '-'.
EOF
        fi
        valid=$((valid + 1))
        types="${types:+${types},}${type}"

        # First word of the command, skipping VAR=value assignments and 'exec'.
        first=""
        local word
        for word in ${command}; do
            if [[ "${word}" =~ ^[A-Za-z_][A-Za-z0-9_]*= || "${word}" == "exec" ]]; then
                continue
            fi
            first="${word}"
            break
        done
        if [[ -n "${first}" && "${first}" != \$* && "${first}" != /* ]]; then
            if [[ "${first}" == */* ]]; then
                local path="${first#./}"
                if [[ ! -e "${build_dir}/${path}" ]]; then
                    output::warning <<EOF
        Warning: Procfile process '${type}' runs '${first}', which does not exist after the build.

        Check the path against the build output (the CMake build directory is '${CPP_CONFIG[CPP_BUILD_DIR_NAME]}/'),
        or run the program by name: executables are on PATH (for example '${type}: ${DEFAULT_EXECUTABLE_NAME:-myapp}').
EOF
                fi
            elif [[ ! -e "${CPP_REAL_DIR}/bin/${first}" ]] && ! command -v "${first}" >/dev/null 2>&1 && [[ ! -e "${build_dir}/${first}" ]]; then
                # Shell builtins and common utilities pass the command -v test; anything else is suspect.
                output::warning <<EOF
        Warning: Procfile process '${type}' runs '${first}', which is neither a built executable nor a known command.
EOF
            fi
        fi
        if [[ "${type}" == "web" ]]; then
            output::notice <<EOF
        Note: Procfile defines a 'web' process. Heroku requires it to bind to \$PORT within 60 seconds;
        otherwise the dyno crashes (R10). Use a 'worker' process for programs that do not serve HTTP
        (for example Telegram bots that use long polling or MTProto).
EOF
        fi
    done <"${procfile}"

    if [[ "${valid}" -eq 0 ]]; then
        output::warning <<EOF
        Warning: Procfile contains no valid process definitions.
EOF
    fi
    build_data::set_string "procfile_types" "${types}"
}

# ---------------------------------------------------------------------------------------------
# Environment scripts and release metadata
# ---------------------------------------------------------------------------------------------

function runtime::write_profile() {
    local build_dir="${1}"
    mkdir -p "$(dirname "${PROFILE_PATH}")"

    local path_profile="\${HOME}/.heroku/cpp/bin"
    local path_export="${CPP_VIEW_DIR}/bin"
    local ld_profile="" ld_export="" rel

    if [[ -d "${CPP_REAL_DIR}/install/bin" ]]; then
        path_profile+=":\${HOME}/.heroku/cpp/install/bin"
        path_export+=":${CPP_VIEW_DIR}/install/bin"
    fi
    if [[ -d "${CPP_REAL_DIR}/apt/root/usr/bin" ]]; then
        path_profile+=":\${HOME}/.heroku/cpp/apt/root/usr/bin"
        path_export+=":${CPP_VIEW_DIR}/apt/root/usr/bin"
    fi

    local -a lib_rel=()
    while IFS= read -r rel; do
        [[ -n "${rel}" ]] && lib_rel+=("${rel}")
    done < <(runtime::lib_dirs_rel)
    for rel in "${lib_rel[@]+"${lib_rel[@]}"}"; do
        ld_profile+="\${HOME}/${rel}:"
        ld_export+="${APP_ROOT}/${rel}:"
    done

    utils::set_env PATH "\"${path_profile}:\${PATH}\"" "\"${path_export}:\${PATH}\""
    if [[ -n "${ld_profile}" ]]; then
        utils::set_env LD_LIBRARY_PATH \
            "\"${ld_profile%:}\${LD_LIBRARY_PATH:+:\${LD_LIBRARY_PATH}}\"" \
            "\"${ld_export%:}\${LD_LIBRARY_PATH:+:\${LD_LIBRARY_PATH}}\""
    fi
    utils::set_env CPP_BUILDPACK_HOME "\"\${HOME}/.heroku/cpp\"" "\"${CPP_VIEW_DIR}\""
    utils::set_default_env CPP_LAUNCH_MODE "${CPP_CONFIG[CPP_LAUNCH_MODE]}"
    utils::set_default_env CPP_SHUTDOWN_TIMEOUT "${CPP_CONFIG[CPP_SHUTDOWN_TIMEOUT]}"

    if [[ "${CPP_CONFIG[CPP_WEB_CONCURRENCY]}" == "1" ]]; then
        cp "${BUILDPACK_DIR}/vendor/WEB_CONCURRENCY.sh" "${build_dir}/.profile.d/WEB_CONCURRENCY.sh"
    fi
}

# Metadata consumed by bin/release (which only receives the build dir).
function runtime::write_release_metadata() {
    local file="${CPP_REAL_DIR}/release.env"
    {
        echo "PROCESS_TYPE=${CPP_CONFIG[CPP_PROCESS_TYPE]}"
        echo "EXECUTABLE=${DEFAULT_EXECUTABLE_NAME}"
        echo "RUN_ARGS=${CPP_CONFIG[CPP_RUN_ARGS]}"
        echo "LAUNCH_MODE=${CPP_CONFIG[CPP_LAUNCH_MODE]}"
    } >"${file}"
}
