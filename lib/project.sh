#!/usr/bin/env bash
# Project detection: build system, C++ standard and dependency hints.
# All scanning is read-only, bounded in depth and skips vendored / generated directories.

set -euo pipefail

# Extra directory name to prune (the configured build directory), set by bin/compile.
PROJECT_EXTRA_PRUNE="${PROJECT_EXTRA_PRUNE:-__none__}"

# find wrapper that prunes VCS, build output and vendored third-party trees.
#
# Usage: project::find <dir> <maxdepth> <find-test-expression...>
function project::find() {
    local dir="${1}" depth="${2}"
    shift 2
    find "${dir}" -maxdepth "${depth}" \
        \( -type d -not -path "${dir}" \( -name .git -o -name .heroku -o -name node_modules -o -name build \
        -o -name 'cmake-build-*' -o -name _deps -o -name third_party -o -name thirdparty -o -name external \
        -o -name extern -o -name vendor -o -name deps -o -name .cache -o -name CMakeFiles \
        -o -name "${PROJECT_EXTRA_PRUNE}" \) -prune \) \
        -o -type f \( "$@" \) -print
}

function project::has_cpp_sources() {
    local dir="${1}"
    local found
    found="$(project::find "${dir}" 3 -name '*.cpp' -o -name '*.cc' -o -name '*.cxx' -o -name '*.c++' -o -name '*.cppm' -o -name '*.ixx' | head -n 1 || true)"
    [[ -n "${found}" ]]
}

function project::cpp_sources() {
    local dir="${1}"
    project::find "${dir}" 3 -name '*.cpp' -o -name '*.cc' -o -name '*.cxx' -o -name '*.c++' | LC_ALL=C sort
}

function project::has_makefile() {
    local dir="${1}"
    [[ -f "${dir}/GNUmakefile" || -f "${dir}/makefile" || -f "${dir}/Makefile" ]]
}

# Prints the build system to use: cmake | meson | make | direct | none
# Usage: project::detect_build_system <source-dir> <requested>
function project::detect_build_system() {
    local dir="${1}" requested="${2}"
    if [[ "${requested}" != "auto" ]]; then
        echo "${requested}"
        return 0
    fi
    if [[ -f "${dir}/CMakeLists.txt" ]]; then
        echo "cmake"
    elif [[ -f "${dir}/meson.build" ]]; then
        echo "meson"
    elif project::has_makefile "${dir}"; then
        echo "make"
    elif project::has_cpp_sources "${dir}"; then
        echo "direct"
    else
        echo "none"
    fi
}

# Prints the highest C++ standard (two digits, e.g. 17 or 20) that the project's build files
# explicitly request, or nothing if none is requested. Comment lines are ignored.
function project::detect_standard() {
    local dir="${1}"
    local pattern='CMAKE_CXX_STANDARD[ ="]+[0-9]{2}|cxx_std_[0-9]{2}|[^_]CXX_STANDARD[ ]+[0-9]{2}|-std=(c|gnu)\+\+([0-9]{2}|2[abc]|1[zy])|cpp_std[ ]*=[ ]*["'"'"']?(c|gnu)\+\+[0-9]{2}'
    {
        project::find "${dir}" 3 -name CMakeLists.txt -o -name '*.cmake' -o -name Makefile -o -name makefile \
            -o -name GNUmakefile -o -name '*.mk' -o -name meson.build -o -name CMakePresets.json -o -name CMakeUserPresets.json
    } | tr '\n' '\0' \
        | { xargs -0 -r sed -E '/^[[:space:]]*#/d' 2>/dev/null || true; } \
        | { grep -oiE "${pattern}" || true; } \
        | tr -d "\"' " \
        | awk '{
            n = substr($0, length($0) - 1)
            if (n == "2a") n = 20; else if (n == "2b") n = 23; else if (n == "2c") n = 26
            else if (n == "1z") n = 17; else if (n == "1y") n = 14
            if (n ~ /^[0-9][0-9]$/) print n }' \
        | sort -n | tail -n 1
}

# Writes a NUL-separated list of files worth scanning for dependency hints to the given file.
function project::scan_file_list() {
    local dir="${1}" list="${2}"
    project::find "${dir}" 5 -name CMakeLists.txt -o -name '*.cmake' -o -name Makefile -o -name makefile \
        -o -name GNUmakefile -o -name '*.mk' -o -name meson.build -o -name '*.cpp' -o -name '*.cc' -o -name '*.cxx' \
        -o -name '*.h' -o -name '*.hpp' -o -name '*.hh' -o -name '*.hxx' -o -name '*.ipp' | tr '\n' '\0' >"${list}"
}

function project::_list_matches() {
    local list="${1}" regex="${2}" matches
    matches="$({ xargs -0 -r -a "${list}" grep -lsiE -- "${regex}" || true; } | head -n 1)"
    [[ -n "${matches}" ]]
}

# Prints dependency names (from the registry) that the project appears to use, one per line.
# Heuristic: looks for find_package()/pkg_check_modules() calls, #include lines and -l flags.
function project::detect_deps() {
    local dir="${1}" list
    list="$(mktemp "${TMPDIR:-/tmp}/cpp-scan.XXXXXX")"
    project::scan_file_list "${dir}" "${list}"

    local inc='#[[:space:]]*include[[:space:]]*[<"]'
    project::_list_matches "${list}" "find_package\\(OpenSSL|OpenSSL::|pkg_check_modules\\([^)]*(openssl|libssl)|${inc}openssl/|-lssl|-lcrypto" && echo "openssl"
    project::_list_matches "${list}" "find_package\\(ZLIB|ZLIB::ZLIB|${inc}zlib\\.h|-lz([[:space:]]|\$)|pkg_check_modules\\([^)]*zlib" && echo "zlib"
    project::_list_matches "${list}" "find_package\\(SQLite3|SQLite::SQLite3|${inc}sqlite3\\.h|-lsqlite3|pkg_check_modules\\([^)]*sqlite3" && echo "sqlite3"
    project::_list_matches "${list}" "find_package\\(CURL|CURL::libcurl|${inc}curl/curl\\.h|-lcurl|libcurl" && echo "curl"
    project::_list_matches "${list}" "find_package\\(Boost|Boost::|${inc}boost/|-lboost_" && echo "boost"
    project::_list_matches "${list}" "find_package\\(nlohmann_json|nlohmann_json::|${inc}nlohmann/json" && echo "nlohmann-json"
    project::_list_matches "${list}" "find_package\\((mongoc|bson)-1\\.0|mongo::mongoc|mongoc-1\\.0|libmongoc|libbson|${inc}(mongoc|bson)/" && echo "mongoc"
    project::_list_matches "${list}" "libavcodec|libavformat|libavutil|libswresample|libswscale|find_package\\(FFmpeg|-lavcodec|-lavformat|${inc}libav" && echo "ffmpeg"
    project::_list_matches "${list}" "ntgcalls" && echo "ntgcalls"
    rm -f "${list}"
    return 0
}

# Prints Boost component names (lower-case, underscores) referenced by the project.
function project::detect_boost_components() {
    local dir="${1}" list
    list="$(mktemp "${TMPDIR:-/tmp}/cpp-scan.XXXXXX")"
    project::scan_file_list "${dir}" "${list}"
    {
        { xargs -0 -r -a "${list}" grep -ohE -- 'Boost::[a-z_0-9]+' || true; } | sed 's/^Boost:://'
        { xargs -0 -r -a "${list}" grep -ohE -- '-lboost_[a-z_0-9]+' || true; } | sed 's/^-lboost_//'
        { xargs -0 -r -a "${list}" grep -ohE -- 'find_package\(Boost[^)]*COMPONENTS[^)]*\)' || true; } \
            | sed -E 's/.*COMPONENTS//; s/\)//' | tr -s ' \t' '\n' | tr 'A-Z' 'a-z' | grep -E '^[a-z0-9_]+$' | grep -vE '^(required|quiet|config|exact)$' || true
    } | { grep -vE '^(boost|headers|diagnostic_definitions|disable_autolinking|dynamic_linking|mpi)$' || true; } | LC_ALL=C sort -u
    rm -f "${list}"
}

# Prints the project name from `project(NAME ...)` in CMakeLists.txt, if any.
function project::cmake_project_name() {
    local dir="${1}"
    [[ -f "${dir}/CMakeLists.txt" ]] || return 0
    sed -n -E 's/^[[:space:]]*[Pp][Rr][Oo][Jj][Ee][Cc][Tt][[:space:]]*\([[:space:]]*([A-Za-z0-9_.+-]+).*/\1/p' "${dir}/CMakeLists.txt" | head -n 1 || true
}

# Does the CMake project define install rules?
function project::cmake_has_install_rules() {
    local dir="${1}" list
    list="$(mktemp "${TMPDIR:-/tmp}/cpp-scan.XXXXXX")"
    project::find "${dir}" 3 -name CMakeLists.txt -o -name '*.cmake' | tr '\n' '\0' >"${list}"
    local result=1
    if project::_list_matches "${list}" '^[[:space:]]*install[[:space:]]*\([[:space:]]*(TARGETS|FILES|PROGRAMS|DIRECTORY)'; then
        result=0
    fi
    rm -f "${list}"
    return "${result}"
}
