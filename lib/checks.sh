#!/usr/bin/env bash
# Platform / environment checks.

set -euo pipefail

CPP_BUILDPACK_VERSION="1.0.0"

# heroku-24 (Ubuntu 24.04, GCC 13) is the supported and primary stack. heroku-22 and heroku-26 are
# accepted with a warning because this buildpack has not been verified against them.
function checks::ensure_supported_stack() {
    local stack="${1}"

    case "${stack}" in
        heroku-24)
            return 0
            ;;
        heroku-22 | heroku-26)
            output::warning <<EOF
        Warning: The '${stack}' stack has not been verified with this buildpack.

        This buildpack is developed and tested for 'heroku-24' (Ubuntu 24.04).
        Compiler versions differ on other stacks; C++20 needs GCC 10+ (GCC 11+ recommended).
EOF
            build_data::set_string "stack_support" "untested"
            return 0
            ;;
        cedar* | heroku-16 | heroku-18 | heroku-20)
            output::error <<EOF
        Error: The '${stack}' stack is no longer supported.

        '${stack}' has reached end-of-life, and its compilers are too old for C++20.
        Upgrade to a newer stack to continue using this buildpack:
          heroku stack:set heroku-24 --app <your-app>

        https://devcenter.heroku.com/articles/stack#stack-support-details
EOF
            utils::die "checks::stack::eol" "${stack}"
            ;;
        *)
            output::error <<EOF
        Error: The '${stack}' stack isn't recognised.

        This buildpack supports the 'heroku-24' stack (and warns on 'heroku-22'/'heroku-26').
        Use 'heroku stack' to see the stack your app is using.
EOF
            utils::die "checks::stack::unknown" "${stack}"
            ;;
    esac
}

# On heroku-24 the build image is Ubuntu 24.04. A mismatch usually means the buildpack is being run
# outside Heroku (local Docker/CI), which is fine but worth saying out loud.
function checks::os_release() {
    local stack="${1}"
    local os_release_file="${CPP_OS_RELEASE_FILE:-/etc/os-release}"
    [[ "${stack}" == "heroku-24" ]] || return 0
    [[ -r "${os_release_file}" ]] || return 0

    local version_id=""
    version_id="$(awk -F= '$1 == "VERSION_ID" { gsub(/"/, "", $2); print $2 }' "${os_release_file}")"
    build_data::set_string "os_version_id" "${version_id}"
    if [[ "${version_id}" != "24.04" ]]; then
        output::warning <<EOF
        Warning: STACK is 'heroku-24' but this machine reports Ubuntu ${version_id:-unknown}.

        The heroku-24 stack is based on Ubuntu 24.04. Build results may differ if you are
        running this buildpack outside of Heroku.
EOF
    fi
}

function checks::duplicate_cpp_buildpack() {
    local build_dir="${1}"
    # CPP_BUILDPACK_HOME is only set by the `export` file of an earlier run of this buildpack.
    if [[ -f "${build_dir}/.heroku/cpp/.buildpack-ran" && -v CPP_BUILDPACK_HOME ]]; then
        output::error <<EOF
        Error: The C++ buildpack has already been run during this build.

        This normally means the buildpack is listed twice on your app. Remove the duplicate:
          heroku buildpacks --app <your-app>
          heroku buildpacks:remove <duplicate-url> --app <your-app>
EOF
        utils::die "checks::duplicate-cpp-buildpack"
    fi
}

function checks::existing_cpp_dir_present() {
    local build_dir="${1}"
    if [[ -e "${build_dir}/.heroku/cpp" ]]; then
        output::error <<EOF
        Error: Existing '.heroku/cpp/' directory found.

        Your app's source contains a directory named '.heroku/cpp/', which is where this
        buildpack installs its files. It contains:

$(find "${build_dir}/.heroku/cpp/" -maxdepth 2 2>/dev/null | sed 's/^/        /' || true)

        Remove it from your repository (git rm -r --cached .heroku/cpp) and add it to .gitignore.
        If an earlier buildpack or bin/pre_compile hook created it, change that to use another path.
EOF
        utils::die "checks::existing-cpp-dir"
    fi
}

# Bash >= 4.3 is needed (namerefs). Heroku stacks ship 5.x.
function checks::bash_version() {
    if ((BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 3))); then
        output::error <<EOF
        Error: Bash 4.3 or newer is required (found ${BASH_VERSION}).
EOF
        utils::die "checks::bash-version" "${BASH_VERSION}"
    fi
}

# A compiler is required for every build mode.
function checks::command_present() {
    local command_name="${1}" hint="${2}"
    if ! command -v "${command_name}" >/dev/null 2>&1; then
        output::error <<EOF
        Error: Required tool '${command_name}' was not found on the build image.

        ${hint}
EOF
        utils::die "checks::missing-tool" "${command_name}"
    fi
}
