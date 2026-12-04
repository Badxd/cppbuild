#!/usr/bin/env bash
# Compiler selection, C++ standard policy and build flags.

set -euo pipefail

TOOLCHAIN_COMPILER=""         # gcc | clang
TOOLCHAIN_CC=""
TOOLCHAIN_CXX=""
TOOLCHAIN_VERSION=""          # full version string
TOOLCHAIN_MAJOR=0
TOOLCHAIN_STD=""              # effective standard (17 / 20)
TOOLCHAIN_STD_ORIGIN=""       # project | config | default
TOOLCHAIN_STD_INJECT=0        # 1 when the buildpack must supply the standard itself

# Prints apt packages for build tools that the stack image does not provide.
# Usage: toolchain::missing_packages <build-system> <compiler> <generator>
function toolchain::missing_packages() {
    local build_system="${1}" compiler="${2}" generator="${3}"
    if [[ "${compiler}" == "clang" ]] && ! command -v clang++ >/dev/null 2>&1; then
        echo "clang"
    fi
    if [[ "${build_system}" == "cmake" ]] && ! command -v cmake >/dev/null 2>&1; then
        echo "cmake"
    fi
    if [[ "${build_system}" == "cmake" && "${generator}" == "ninja" ]] && ! command -v ninja >/dev/null 2>&1; then
        echo "ninja-build"
    fi
    if [[ "${build_system}" == "make" ]] && ! command -v make >/dev/null 2>&1; then
        echo "make"
    fi
    return 0
}

# Which compiler family was requested?
function toolchain::requested_compiler() {
    case "${CPP_CONFIG[CPP_COMPILER]}" in
        clang) echo "clang" ;;
        *) echo "gcc" ;; # auto -> gcc (the stack's default toolchain)
    esac
}

# Resolve and export CC/CXX, record versions.
function toolchain::select() {
    TOOLCHAIN_COMPILER="$(toolchain::requested_compiler)"
    if [[ "${TOOLCHAIN_COMPILER}" == "clang" ]]; then
        TOOLCHAIN_CC="clang"
        TOOLCHAIN_CXX="clang++"
    else
        TOOLCHAIN_CC="gcc"
        TOOLCHAIN_CXX="g++"
    fi

    local tool
    for tool in "${TOOLCHAIN_CC}" "${TOOLCHAIN_CXX}"; do
        if ! command -v "${tool}" >/dev/null 2>&1; then
            output::error <<EOF
        Error: The C++ compiler '${tool}' was not found.

        The stack image should provide GCC (build-essential). For Clang set CPP_COMPILER=clang;
        the buildpack then installs Clang from the Ubuntu archive if it is missing.
EOF
            utils::die "toolchain::compiler-missing" "${tool}"
        fi
    done

    if [[ "${TOOLCHAIN_COMPILER}" == "gcc" ]]; then
        TOOLCHAIN_VERSION="$("${TOOLCHAIN_CXX}" -dumpfullversion 2>/dev/null || "${TOOLCHAIN_CXX}" -dumpversion)"
    else
        TOOLCHAIN_VERSION="$("${TOOLCHAIN_CXX}" --version 2>/dev/null | sed -n -E 's/.*clang version ([0-9][0-9.]*).*/\1/p' | head -n 1)"
        [[ -n "${TOOLCHAIN_VERSION}" ]] || TOOLCHAIN_VERSION="0"
    fi
    TOOLCHAIN_MAJOR="${TOOLCHAIN_VERSION%%.*}"
    [[ "${TOOLCHAIN_MAJOR}" =~ ^[0-9]+$ ]] || TOOLCHAIN_MAJOR=0

    export CC="${TOOLCHAIN_CC}" CXX="${TOOLCHAIN_CXX}"
    build_data::set_string "compiler" "${TOOLCHAIN_COMPILER}"
    build_data::set_string "compiler_version" "${TOOLCHAIN_VERSION}"
}

# Oldest major version of the compiler that handles a standard well enough to be useful.
function toolchain::_min_major_for_std() {
    local compiler="${1}" std="${2}"
    case "${compiler}:${std}" in
        gcc:17) echo 8 ;;
        gcc:20) echo 10 ;;
        gcc:23) echo 11 ;;
        clang:17) echo 6 ;;
        clang:20) echo 10 ;;
        clang:23) echo 14 ;;
        *) echo 0 ;;
    esac
}

# Decide the effective standard and whether the buildpack must supply it.
# Usage: toolchain::decide_standard <detected-standard-or-empty>
function toolchain::decide_standard() {
    local detected="${1}" configured="${CPP_CONFIG[CPP_STANDARD]}"

    if [[ -n "${detected}" ]]; then
        TOOLCHAIN_STD="${detected}"
        TOOLCHAIN_STD_ORIGIN="project"
        TOOLCHAIN_STD_INJECT=0
        if [[ "${configured}" != "auto" && "${configured}" != "${detected}" ]]; then
            output::warning <<EOF
        Warning: CPP_STANDARD=${configured}, but the project's own build files request C++${detected}.

        This buildpack respects the project's build configuration, so C++${detected} is used.
        To change the standard, edit the project's CMakeLists.txt / Makefile (or pass the project's
        own option through CPP_CMAKE_ARGS / CPP_MAKE_ARGS).
EOF
        fi
    elif [[ "${configured}" != "auto" ]]; then
        TOOLCHAIN_STD="${configured}"
        TOOLCHAIN_STD_ORIGIN="config"
        TOOLCHAIN_STD_INJECT=1
    else
        TOOLCHAIN_STD="20"
        TOOLCHAIN_STD_ORIGIN="default"
        TOOLCHAIN_STD_INJECT=1
    fi

    local min_major
    min_major="$(toolchain::_min_major_for_std "${TOOLCHAIN_COMPILER}" "${TOOLCHAIN_STD}")"
    if ((TOOLCHAIN_MAJOR < min_major)); then
        if [[ "${TOOLCHAIN_STD_ORIGIN}" == "default" ]]; then
            output::warning <<EOF
        Warning: ${TOOLCHAIN_COMPILER} ${TOOLCHAIN_VERSION} is too old for the default C++20; falling back to C++17.
EOF
            TOOLCHAIN_STD="17"
            TOOLCHAIN_STD_ORIGIN="default-fallback"
        else
            output::error <<EOF
        Error: C++${TOOLCHAIN_STD} requires ${TOOLCHAIN_COMPILER} ${min_major} or newer, but ${TOOLCHAIN_COMPILER} ${TOOLCHAIN_VERSION} is installed.

        Use the 'heroku-24' stack (GCC 13), set CPP_COMPILER=clang, or lower the standard.
EOF
            utils::die "toolchain::standard-unsupported" "${TOOLCHAIN_COMPILER}-${TOOLCHAIN_VERSION}-c++${TOOLCHAIN_STD}"
        fi
    fi
    build_data::set_string "cxx_standard" "${TOOLCHAIN_STD}"
    build_data::set_string "cxx_standard_origin" "${TOOLCHAIN_STD_ORIGIN}"
}

# Export reproducibility and user-supplied flags. Existing CFLAGS/CXXFLAGS/LDFLAGS are preserved.
# Usage: toolchain::export_flags <build-dir>
function toolchain::export_flags() {
    local build_dir="${1}"
    local common=""
    if [[ "${CPP_CONFIG[CPP_REPRODUCIBLE]}" == "1" ]]; then
        # Build directories are random (/tmp/build_<id>); strip them from __FILE__ and debug info.
        # The flags travel in space-separated CFLAGS/CXXFLAGS strings, so a path with whitespace or shell
        # metacharacters would be split into broken compiler arguments. Such paths never occur on Heroku
        # (/tmp/build_<id>), but the buildpack is also run elsewhere: skip the mapping rather than fail the build.
        local word_safe='^[A-Za-z0-9_./+@:,-]+$'
        if [[ "${build_dir}" =~ ${word_safe} && "${CPP_VIEW_DIR}" =~ ${word_safe} ]]; then
            common="-ffile-prefix-map=${build_dir}=. -ffile-prefix-map=${CPP_VIEW_DIR}=/app/.heroku/cpp"
        else
            output::notice <<EOF
        Notice: reproducible path mapping (-ffile-prefix-map) was skipped because the build directory contains
        whitespace or shell metacharacters. The build itself is unaffected.
EOF
        fi
        export ZERO_AR_DATE=1
        if [[ -z "${SOURCE_DATE_EPOCH:-}" && -d "${build_dir}/.git" ]] && command -v git >/dev/null 2>&1; then
            SOURCE_DATE_EPOCH="$(git -C "${build_dir}" log -1 --format=%ct 2>/dev/null || true)"
            [[ -n "${SOURCE_DATE_EPOCH}" ]] && export SOURCE_DATE_EPOCH
        fi
    fi
    export CFLAGS="${CFLAGS:+${CFLAGS} }${common}${CPP_CONFIG[CPP_EXTRA_CFLAGS]:+ ${CPP_CONFIG[CPP_EXTRA_CFLAGS]}}"
    export CXXFLAGS="${CXXFLAGS:+${CXXFLAGS} }${common}${CPP_CONFIG[CPP_EXTRA_CXXFLAGS]:+ ${CPP_CONFIG[CPP_EXTRA_CXXFLAGS]}}"
    export LDFLAGS="${LDFLAGS:+${LDFLAGS} }${CPP_CONFIG[CPP_EXTRA_LDFLAGS]}"
    # Trim stray whitespace.
    CFLAGS="$(echo "${CFLAGS}" | xargs)"
    CXXFLAGS="$(echo "${CXXFLAGS}" | xargs)"
    LDFLAGS="$(echo "${LDFLAGS}" | xargs)"
    export CFLAGS CXXFLAGS LDFLAGS
}
