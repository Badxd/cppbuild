#!/usr/bin/env bash
# Build drivers: CMake, GNU Make and direct compilation.
# Every external command is run through output::filter so secrets are masked and output is indented.

set -euo pipefail

BUILD_LOG_TAIL_LINES=40

# Runs a build command, capturing its output; on failure prints the tail of the log with guidance.
#
# Usage: build::run <failure-reason> <hint-text> <command> [args...]
function build::run() {
    local reason="${1}" hint="${2}"
    shift 2
    local log
    log="$(mktemp "${CPP_TMP:?}/build-log.XXXXXX")"

    { printf '$'; printf ' %q' "$@"; echo; } | output::filter
    local status=0
    if [[ "${CPP_CONFIG[CPP_VERBOSE]}" == "1" ]]; then
        "$@" 2>&1 | tee "${log}" | output::filter || status=${PIPESTATUS[0]}
    else
        "$@" >"${log}" 2>&1 || status=$?
    fi

    if [[ "${status}" -ne 0 ]]; then
        if [[ "${CPP_CONFIG[CPP_VERBOSE]}" != "1" ]]; then
            tail -n "${BUILD_LOG_TAIL_LINES}" "${log}" | output::filter
        fi
        output::error <<EOF
        Error: ${reason} failed (exit status ${status}).

        ${hint}
        The last ${BUILD_LOG_TAIL_LINES} lines of output are shown above. Set CPP_VERBOSE=1 for the full log.
EOF
        utils::die "build::${reason// /-}" "exit ${status}"
    fi
    # Show warnings/summary lines from successful builds only in verbose mode to keep logs short.
    rm -f "${log}"
}

# Directory (absolute) holding the project's sources.
function build::source_dir() {
    local build_dir="${1}"
    if [[ "${CPP_CONFIG[CPP_SOURCE_DIR]}" == "." ]]; then
        echo "${build_dir}"
    else
        echo "${build_dir}/${CPP_CONFIG[CPP_SOURCE_DIR]}"
    fi
}

# ---------------------------------------------------------------------------------------------
# CMake
# ---------------------------------------------------------------------------------------------

# Prints the CMake generator name to use.
function build::cmake_generator() {
    case "${CPP_CONFIG[CPP_GENERATOR]}" in
        ninja) echo "Ninja" ;;
        make) echo "Unix Makefiles" ;;
        *)
            if command -v ninja >/dev/null 2>&1; then
                echo "Ninja"
            else
                echo "Unix Makefiles"
            fi
            ;;
    esac
}

# Prints the CMake configure arguments, one per line (so they can be read into an array safely).
# Usage: build::cmake_configure_args <source-dir> <binary-dir> <install-prefix>
function build::cmake_configure_args() {
    local source_dir="${1}" binary_dir="${2}" install_prefix="${3}"
    local generator
    generator="$(build::cmake_generator)"

    printf '%s\n' "-S" "${source_dir}" "-B" "${binary_dir}" "-G" "${generator}"
    printf '%s\n' "-DCMAKE_BUILD_TYPE=${CPP_CONFIG[CPP_BUILD_TYPE]}"
    printf '%s\n' "-DCMAKE_C_COMPILER=${TOOLCHAIN_CC}" "-DCMAKE_CXX_COMPILER=${TOOLCHAIN_CXX}"
    printf '%s\n' "-DCMAKE_INSTALL_PREFIX=${install_prefix}"
    if [[ "${TOOLCHAIN_STD_INJECT}" == "1" ]]; then
        # Only a default: a standard set by the project itself takes precedence.
        printf '%s\n' "-DCMAKE_CXX_STANDARD=${TOOLCHAIN_STD}" "-DCMAKE_CXX_STANDARD_REQUIRED=ON"
    fi
    if [[ "${CPP_CONFIG[CPP_BUILD_TESTS]}" == "0" ]]; then
        printf '%s\n' "-DBUILD_TESTING=OFF"
    fi
    local arg
    for arg in ${CPP_CONFIG[CPP_CMAKE_ARGS]}; do
        printf '%s\n' "${arg}"
    done
}

function build::cmake() {
    local build_dir="${1}"
    local source_dir binary_dir install_prefix
    source_dir="$(build::source_dir "${build_dir}")"
    binary_dir="${build_dir}/${CPP_CONFIG[CPP_BUILD_DIR_NAME]}"
    install_prefix="${CPP_VIEW_DIR}/install"

    if [[ ! -f "${source_dir}/CMakeLists.txt" ]]; then
        output::error <<EOF
        Error: No CMakeLists.txt found in '${source_dir#"${build_dir}"/}'.

        CPP_BUILD_SYSTEM=cmake needs a CMakeLists.txt in CPP_SOURCE_DIR (currently '${CPP_CONFIG[CPP_SOURCE_DIR]}').
EOF
        utils::die "build::cmake-no-cmakelists"
    fi
    checks::command_present cmake "CMake could not be installed from the Ubuntu archive. Check the apt output above."

    local -a configure_args=()
    local line
    while IFS= read -r line; do
        configure_args+=("${line}")
    done < <(build::cmake_configure_args "${source_dir}" "${binary_dir}" "${install_prefix}")

    output::step "Configuring with CMake ($(cmake --version | head -n 1), generator: $(build::cmake_generator))"
    build::run "cmake configure" "Check your CMakeLists.txt. Missing libraries: set CPP_DEPS / CPP_APT_PACKAGES." \
        cmake "${configure_args[@]}"

    output::step "Building (C++${TOOLCHAIN_STD}, ${TOOLCHAIN_COMPILER} ${TOOLCHAIN_VERSION}, ${CPP_CONFIG[CPP_BUILD_TYPE]}, ${CPP_CONFIG[CPP_JOBS]} job(s))"
    local -a build_args=(--build "${binary_dir}" --parallel "${CPP_CONFIG[CPP_JOBS]}")
    if [[ -n "${CPP_CONFIG[CPP_CMAKE_TARGETS]}" ]]; then
        local target
        for target in ${CPP_CONFIG[CPP_CMAKE_TARGETS]}; do
            build_args+=(--target "${target}")
        done
    fi
    build::run "cmake build" "The compiler or linker reported an error; the cause is in the output above." \
        cmake "${build_args[@]}"

    # Install step: explicit, or automatic when the project defines install() rules.
    local do_install=0
    case "${CPP_CONFIG[CPP_CMAKE_INSTALL]}" in
        1) do_install=1 ;;
        auto)
            if project::cmake_has_install_rules "${source_dir}"; then
                do_install=1
            fi
            ;;
    esac
    BUILD_DID_INSTALL=0
    if [[ "${do_install}" == "1" ]]; then
        output::step "Installing CMake install targets"
        build::run "cmake install" "The project's install() rules failed." \
            cmake --install "${binary_dir}" --prefix "${install_prefix}"
        BUILD_DID_INSTALL=1
    fi
}

# ---------------------------------------------------------------------------------------------
# GNU Make
# ---------------------------------------------------------------------------------------------

function build::make() {
    local build_dir="${1}"
    local source_dir
    source_dir="$(build::source_dir "${build_dir}")"
    checks::command_present make "GNU Make is required for Makefile projects."

    if ! project::has_makefile "${source_dir}"; then
        output::error <<EOF
        Error: No Makefile found in '${source_dir#"${build_dir}"/}'.
EOF
        utils::die "build::make-no-makefile"
    fi

    # Command-line variables override assignments inside the Makefile. They are only used when the
    # buildpack must (clang selection, or supplying a default standard); otherwise the Makefile's own
    # choices stand.
    local -a make_args=(-C "${source_dir}" -j "${CPP_CONFIG[CPP_JOBS]}")
    local cxx_cmd="${TOOLCHAIN_CXX}"
    if [[ "${TOOLCHAIN_STD_INJECT}" == "1" ]]; then
        cxx_cmd="${cxx_cmd} -std=c++${TOOLCHAIN_STD}"
        make_args+=("CXX=${cxx_cmd}")
    elif [[ "${TOOLCHAIN_COMPILER}" == "clang" ]]; then
        make_args+=("CXX=${cxx_cmd}")
    fi
    if [[ "${TOOLCHAIN_COMPILER}" == "clang" ]]; then
        make_args+=("CC=${TOOLCHAIN_CC}")
    fi
    local arg
    for arg in ${CPP_CONFIG[CPP_MAKE_ARGS]}; do
        make_args+=("${arg}")
    done
    if [[ -n "${CPP_CONFIG[CPP_MAKE_TARGETS]}" ]]; then
        for arg in ${CPP_CONFIG[CPP_MAKE_TARGETS]}; do
            make_args+=("${arg}")
        done
    fi

    output::step "Building with GNU Make (C++${TOOLCHAIN_STD}, ${TOOLCHAIN_COMPILER} ${TOOLCHAIN_VERSION}, ${CPP_CONFIG[CPP_JOBS]} job(s))"
    build::run "make" "The compiler or linker reported an error; the cause is in the output above." \
        make "${make_args[@]}"
    BUILD_DID_INSTALL=0
}

# ---------------------------------------------------------------------------------------------
# Direct compilation (no build system): every .cpp/.cc/.cxx under the source dir becomes one program.
# ---------------------------------------------------------------------------------------------

function build::direct() {
    local build_dir="${1}"
    local source_dir out_dir exe_name
    source_dir="$(build::source_dir "${build_dir}")"
    out_dir="${build_dir}/${CPP_CONFIG[CPP_BUILD_DIR_NAME]}"
    exe_name="${CPP_CONFIG[CPP_EXECUTABLE]:-app}"

    local -a sources=()
    local file
    while IFS= read -r file; do
        sources+=("${file}")
    done < <(project::cpp_sources "${source_dir}")
    if [[ "${#sources[@]}" -eq 0 ]]; then
        output::error <<EOF
        Error: No C++ source files found for direct compilation in '${source_dir}'.
EOF
        utils::die "build::direct-no-sources"
    fi

    # Link flags from pkg-config for the selected dependencies that provide modules.
    local -a link_flags=("-pthread")
    local dep module
    local -a modules=()
    for dep in "${SELECTED_DEPS[@]+"${SELECTED_DEPS[@]}"}"; do
        for module in $(deps::pkgconfig_modules "${dep}"); do
            modules+=("${module}")
        done
    done
    local -a pc_flags=()
    if [[ "${#modules[@]}" -gt 0 ]]; then
        local flags
        if ! flags="$(pkg-config --cflags --libs "${modules[@]}" 2>&1)"; then
            output::error <<EOF
        Error: pkg-config could not resolve: ${modules[*]}

        ${flags}
EOF
            utils::die "build::direct-pkgconfig" "${modules[*]}"
        fi
        read -r -a pc_flags <<<"${flags}"
    fi
    local component
    for component in "${SELECTED_BOOST_COMPONENTS[@]+"${SELECTED_BOOST_COMPONENTS[@]}"}"; do
        link_flags+=("-lboost_${component}")
    done
    for dep in "${SELECTED_DEPS[@]+"${SELECTED_DEPS[@]}"}"; do
        [[ "${dep}" == "ntgcalls" && -n "${NTGCALLS_LIBRARY_DIR:-}" ]] && link_flags+=("-lntgcalls")
    done

    mkdir -p "${out_dir}"
    # Direct compilation has no project build files that could set the standard, so it is always passed.
    local -a compile_cmd=("${TOOLCHAIN_CXX}" "-std=c++${TOOLCHAIN_STD}")
    case "${CPP_CONFIG[CPP_BUILD_TYPE]}" in
        Debug) compile_cmd+=("-O0" "-g") ;;
        RelWithDebInfo) compile_cmd+=("-O2" "-g") ;;
        MinSizeRel) compile_cmd+=("-Os") ;;
        *) compile_cmd+=("-O2") ;;
    esac
    local -a extra_cxx=() extra_ld=()
    read -r -a extra_cxx <<<"${CXXFLAGS:-}"
    read -r -a extra_ld <<<"${LDFLAGS:-}"
    compile_cmd+=("${extra_cxx[@]+"${extra_cxx[@]}"}" "-I${source_dir}" "${sources[@]}" "-o" "${out_dir}/${exe_name}")
    compile_cmd+=("${pc_flags[@]+"${pc_flags[@]}"}" "${link_flags[@]}" "${extra_ld[@]+"${extra_ld[@]}"}")

    output::step "Compiling ${#sources[@]} source file(s) directly (C++${TOOLCHAIN_STD}, ${TOOLCHAIN_COMPILER} ${TOOLCHAIN_VERSION})"
    build::run "direct compilation" "Add a CMakeLists.txt or Makefile for anything beyond a single program." \
        "${compile_cmd[@]}"
    BUILD_DID_INSTALL=0
}

# Meson is detected but not supported (not covered by tests).
function build::meson_unsupported() {
    output::error <<EOF
        Error: This project uses Meson (meson.build), which this buildpack does not support.

        Supported build systems are CMake, GNU Make and direct compilation of C++ sources.
        There is no tested Meson build path. Options:
          * add a CMakeLists.txt (or a Makefile) next to meson.build, or
          * build with Meson in a bin/pre_compile hook and set CPP_BUILD_SYSTEM=make with a
            Makefile that stages the artifacts.
EOF
    utils::die "build::meson-unsupported"
}

# Dispatcher. Usage: build::run_build_system <system> <build-dir>
function build::run_build_system() {
    local system="${1}" build_dir="${2}"
    case "${system}" in
        cmake) build::cmake "${build_dir}" ;;
        make) build::make "${build_dir}" ;;
        direct) build::direct "${build_dir}" ;;
        meson) build::meson_unsupported ;;
        *) utils::abort_internal_error "Unhandled build system: ${system}" ;;
    esac
}

# Strip debug info from discovered executables and built shared libraries (opt-in, CPP_STRIP=1).
# Must run after runtime::discover_executables.
function build::strip_artifacts() {
    local build_dir="${1}" file
    command -v strip >/dev/null 2>&1 || return 0
    local -a targets=("${DISCOVERED_EXECUTABLES[@]+"${DISCOVERED_EXECUTABLES[@]}"}")
    while IFS= read -r -d '' file; do
        targets+=("${file}")
    done < <(find "${build_dir}/${CPP_CONFIG[CPP_BUILD_DIR_NAME]}" "${CPP_REAL_DIR}/install" -type f -name '*.so*' -not -path '*/CMakeFiles/*' -print0 2>/dev/null)
    for file in "${targets[@]+"${targets[@]}"}"; do
        [[ -f "${file}" && ! -L "${file}" ]] || continue
        strip --strip-unneeded "${file}" 2>/dev/null || true
    done
}

# Remove intermediate build output that is not needed at runtime (object files, CMake internals).
function build::prune() {
    local build_dir="${1}"
    local binary_dir="${build_dir}/${CPP_CONFIG[CPP_BUILD_DIR_NAME]}"
    [[ -d "${binary_dir}" ]] || return 0
    find "${binary_dir}" -type d -name CMakeFiles -prune -exec rm -rf {} + 2>/dev/null || true
    find "${binary_dir}" -type f \( -name '*.o' -o -name '*.obj' -o -name '*.a' -o -name '*.d' -o -name '*.gch' -o -name '.ninja_deps' -o -name '.ninja_log' -o -name 'CMakeCache.txt' \) -delete 2>/dev/null || true
}
