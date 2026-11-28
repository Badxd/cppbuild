#!/usr/bin/env bash
# Rootless "apt overlay" installer.
#
# Heroku builds run as an unprivileged user, so `apt-get install` is not available. Instead, this module
#   1. runs `apt-get update` against private state directories (no root needed),
#   2. resolves the dependency closure with a *simulated* install (`apt-get -s install`),
#   3. downloads the packages with `apt-get download` (apt verifies the signed repository metadata and
#      every package hash; no option that disables authentication is ever passed),
#   4. unpacks them with `dpkg-deb -x` into  <app>/.heroku/cpp/apt/root,
#   5. relocates .pc files and repairs symlinks so the overlay works at build time and at runtime.
#
# Only packages that are *missing* from the stack image are ever installed.

set -euo pipefail

# Schema 2: overlays now contain the SONAME links declared via update-alternatives (apt::apply_alternatives).
# Overlays cached with schema 1 lack them and must be rebuilt.
APT_SCHEMA_VERSION="2"

# Packages that must never be overlaid: replacing parts of the C library or core system packages with
# copies from an archive can break every program on the dyno.
APT_DENYLIST_REGEX='^(libc6|libc6-dev|libc-bin|libc-dev-bin|libc-gconv-modules-extra|linux-libc-dev|locales|base-files|base-passwd|dpkg|apt|bash|dash|coreutils|libgcc-s1|gcc-[0-9]+-base|libcrypt1|libcrypt-dev|libselinux1|libacl1|libattr1)$'

function apt::multiarch_triplet() {
    local arch
    arch="$(dpkg --print-architecture 2>/dev/null || echo amd64)"
    case "${arch}" in
        arm64) echo "aarch64-linux-gnu" ;;
        *) echo "x86_64-linux-gnu" ;;
    esac
}

function apt::real_root() {
    echo "${CPP_REAL_DIR:?}/apt/root"
}

function apt::view_root() {
    echo "${CPP_VIEW_DIR:?}/apt/root"
}

# Deterministic fingerprint of an install request: schema, stack, architecture, sorted package list
# and the contents of the lockfile (if used).
function apt::fingerprint() {
    local stack="${1}" lock_sha="${2}"
    shift 2
    {
        echo "schema=${APT_SCHEMA_VERSION}"
        echo "stack=${stack}"
        echo "arch=$(dpkg --print-architecture 2>/dev/null || echo unknown)"
        echo "lock=${lock_sha}"
        printf 'pkg=%s\n' "$@" | LC_ALL=C sort -u
    } | utils::sha256_stdin
}

# Some Debian libraries keep companion libraries in a private subdirectory and find them through an
# absolute RUNPATH/RPATH. The best known case is libpulse0: libpulse.so.0 needs libpulsecommon-*.so, which
# lives in /usr/lib/<triplet>/pulseaudio and is located via RUNPATH=/usr/lib/<triplet>/pulseaudio.
# The overlay is unpacked under .heroku/cpp/apt/root, so that absolute path does not exist on a dyno and the
# loader reports "libpulsecommon-16.1.so: cannot open shared object file".
#
# Prints, one per line, every absolute directory named in the RUNPATH/RPATH of an ELF file in the overlay
# that exists *inside* the overlay (as written in the RUNPATH, for example /usr/lib/x86_64-linux-gnu/pulseaudio).
# Callers prefix the overlay root. $ORIGIN-relative entries are skipped (the loader resolves those itself),
# as are the directories that are already on LD_LIBRARY_PATH.
#
# Usage: apt::private_lib_dirs <overlay-root>
function apt::private_lib_dirs() {
    local root="${1}" triplet file entry
    triplet="$(apt::multiarch_triplet)"
    [[ -d "${root}" ]] || return 0
    local -A seen=()
    while IFS= read -r -d '' file; do
        while IFS= read -r entry; do
            entry="${entry%/}"
            [[ "${entry}" == /usr/lib/* || "${entry}" == /lib/* ]] || continue
            [[ "${entry}" == *..* ]] && continue
            case "${entry}" in
                "/usr/lib/${triplet}" | /usr/lib | "/lib/${triplet}" | /lib) continue ;;
            esac
            [[ -d "${root}${entry}" ]] || continue
            seen["${entry}"]=1
        done < <(readelf -d "${file}" 2>/dev/null | sed -n -E 's/.*\((RPATH|RUNPATH)\)[^[]*\[(.*)\].*/\2/p' | tr ':' '\n' || true)
    done < <(find "${root}/usr/lib" "${root}/lib" "${root}/usr/bin" -type f \( -name '*.so' -o -name '*.so.*' -o -perm -u+x \) -print0 2>/dev/null || true)
    [[ "${#seen[@]}" -gt 0 ]] || return 0
    printf '%s\n' "${!seen[@]}" | LC_ALL=C sort
}

# Make the overlay visible to the compiler, linker, pkg-config, CMake and the dynamic loader.
# Uses the /app-based "view" path so that paths recorded by tools stay valid at runtime.
function apt::activate_env() {
    local root triplet
    root="$(apt::view_root)"
    triplet="$(apt::multiarch_triplet)"
    [[ -d "${root}" ]] || return 0

    # Private library directories (for example libpulse0's pulseaudio/ directory) are found through the
    # RUNPATH of the overlaid libraries; see apt::private_lib_dirs.
    local private_dirs="" entry
    while IFS= read -r entry; do
        [[ -n "${entry}" ]] && private_dirs+="${root}${entry}:"
    done < <(apt::private_lib_dirs "${root}")

    export PATH="${root}/usr/bin:${PATH}"
    export LD_LIBRARY_PATH="${root}/usr/lib/${triplet}:${root}/usr/lib:${root}/lib/${triplet}${private_dirs:+:${private_dirs%:}}${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
    export LIBRARY_PATH="${root}/usr/lib/${triplet}:${root}/usr/lib${LIBRARY_PATH:+:${LIBRARY_PATH}}"
    export C_INCLUDE_PATH="${root}/usr/include/${triplet}:${root}/usr/include${C_INCLUDE_PATH:+:${C_INCLUDE_PATH}}"
    export CPLUS_INCLUDE_PATH="${root}/usr/include/${triplet}:${root}/usr/include${CPLUS_INCLUDE_PATH:+:${CPLUS_INCLUDE_PATH}}"
    export PKG_CONFIG_PATH="${root}/usr/lib/${triplet}/pkgconfig:${root}/usr/lib/pkgconfig:${root}/usr/share/pkgconfig${PKG_CONFIG_PATH:+:${PKG_CONFIG_PATH}}"
    export CMAKE_PREFIX_PATH="${root}/usr${CMAKE_PREFIX_PATH:+:${CMAKE_PREFIX_PATH}}"
}

# sed-escape a replacement string for use with the '#' delimiter.
function apt::_sed_escape() {
    printf '%s' "${1}" | sed -e 's/[\\#&]/\\&/g'
}

# Point absolute /usr references in pkg-config files at the overlay.
function apt::rewrite_pc_files() {
    local real_root="${1}" view_root="${2}"
    local escaped
    escaped="$(apt::_sed_escape "${view_root}")"
    local dir pc
    for dir in "${real_root}"/usr/lib/*/pkgconfig "${real_root}"/usr/lib/pkgconfig "${real_root}"/usr/share/pkgconfig; do
        [[ -d "${dir}" ]] || continue
        for pc in "${dir}"/*.pc; do
            [[ -f "${pc}" && ! -L "${pc}" ]] || continue
            sed -i -E \
                -e "s#^([A-Za-z_][A-Za-z0-9_]*[[:space:]]*=[[:space:]]*)/usr#\\1${escaped}/usr#" \
                -e "s#(^|[[:space:]])-I/usr#\\1-I${escaped}/usr#g" \
                -e "s#(^|[[:space:]])-L/usr#\\1-L${escaped}/usr#g" \
                "${pc}"
        done
    done
}

# Development packages ship `libfoo.so -> libfoo.so.N` symlinks, but the runtime package providing
# libfoo.so.N is usually already on the stack image (so it was not overlaid). Re-point such dangling
# links at the system copy.
function apt::fix_dangling_symlinks() {
    local real_root="${1}" link target base system_dir candidate
    local triplet
    triplet="$(apt::multiarch_triplet)"
    while IFS= read -r -d '' link; do
        target="$(readlink "${link}")"
        base="$(basename "${target}")"
        for system_dir in "/usr/lib/${triplet}" "/lib/${triplet}" "/usr/lib" "/lib"; do
            candidate="${system_dir}/${base}"
            if [[ -e "${candidate}" ]]; then
                ln -sfn "${candidate}" "${link}"
                break
            fi
        done
    done < <(find "${real_root}/usr/lib" "${real_root}/lib" -type l -name '*.so*' ! -exec test -e {} \; -print0 2>/dev/null || true)
}

# Debian packages that offer interchangeable implementations of a library (libblas3, liblapack3, ...) ship the
# real file in a private subdirectory (usr/lib/<triplet>/blas/libblas.so.3) and let their postinst script create
# the name the loader looks for (usr/lib/<triplet>/libblas.so.3) with `update-alternatives --install`.
# `dpkg-deb -x` never runs maintainer scripts, so the overlay would contain the library but not its SONAME link
# and the dynamic loader reports "libblas.so.3: cannot open shared object file".
#
# This reads the `update-alternatives --install <link> <name> <path> <priority>` lines of a package's postinst
# (the script is only READ, never executed) and prints them tab separated: link, name, path, priority.
# Usage: apt::alternatives_from_deb <deb-file>
function apt::alternatives_from_deb() {
    local deb="${1}" ctrl
    ctrl="$(mktemp -d "${CPP_TMP:?}/ctrl.XXXXXX")"
    if dpkg-deb -e "${deb}" "${ctrl}" 2>/dev/null && [[ -f "${ctrl}/postinst" ]]; then
        # join continuation lines, drop comments, then take the four words after --install
        sed -e ':a;/\\$/N;s/\\\n[[:space:]]*/ /;ta' "${ctrl}/postinst" | awk '
            /^[[:space:]]*#/ { next }
            /update-alternatives/ {
                for (i = 1; i <= NF; i++) if ($i == "--install" && i + 4 <= NF) {
                    printf "%s\t%s\t%s\t%s\n", $(i + 1), $(i + 2), $(i + 3), $(i + 4)
                    break
                }
            }' || true
    fi
    rm -rf "${ctrl}"
}

# Only plain shared-library links under /usr/lib or /lib are applied; anything with variables, quotes, spaces or
# ".." is refused (the postinst is data here, not code).
function apt::_alternative_is_safe() {
    local link="${1}" target="${2}" prio="${3}"
    [[ "${link}" =~ ^/(usr/)?lib/[A-Za-z0-9_./+-]+$ && "${target}" =~ ^/(usr/)?lib/[A-Za-z0-9_./+-]+$ ]] || return 1
    [[ "${link}" == *..* || "${target}" == *..* ]] && return 1
    [[ "$(basename "${link}")" =~ \.so(\..+)?$ ]] || return 1
    [[ "${prio}" =~ ^-?[0-9]+$ ]]
}

# Creates the SONAME links declared by the unpacked packages, as relative symlinks inside the overlay (so they
# survive the slug being moved to /app). When several packages offer the same link the highest priority wins,
# as update-alternatives does. A link is only created when its target exists in the overlay (otherwise the system
# copy is used) and nothing is overwritten.
# Usage: apt::apply_alternatives <overlay-root> <deb-file>...
function apt::apply_alternatives() {
    local real_root="${1}"
    shift
    local deb link name target prio
    local -a rows=()
    for deb in "$@"; do
        [[ -f "${deb}" ]] || continue
        while IFS=$'\t' read -r link name target prio; do
            [[ -n "${link}" ]] || continue
            if apt::_alternative_is_safe "${link}" "${target}" "${prio}"; then
                rows+=("${link}"$'\t'"${prio}"$'\t'"${target}")
            elif [[ "${link}" == *.so* ]]; then
                output::warning <<EOF
        Warning: Not applying the update-alternatives entry for '${link}' from $(basename "${deb}"):
        it uses variables or an unusual path that the buildpack will not interpret.
EOF
            fi
        done < <(apt::alternatives_from_deb "${deb}")
    done
    [[ "${#rows[@]}" -gt 0 ]] || return 0

    local previous="" dest src count=0
    local -a created=()
    while IFS=$'\t' read -r link prio target; do
        [[ "${link}" == "${previous}" ]] && continue
        previous="${link}"
        dest="${real_root}${link}"
        src="${real_root}${target}"
        [[ -e "${src}" ]] || continue
        [[ -e "${dest}" || -L "${dest}" ]] && continue
        mkdir -p "$(dirname "${dest}")"
        ln -s "$(realpath -s -m --relative-to="$(dirname "${dest}")" "${src}")" "${dest}"
        created+=("$(basename "${link}")")
        count=$((count + 1))
    done < <(printf '%s\n' "${rows[@]}" | LC_ALL=C sort -t $'\t' -k1,1 -k2,2nr -k3,3)

    if [[ "${count}" -gt 0 ]]; then
        output::step "Linked ${count} shared librar$([[ ${count} -eq 1 ]] && echo y || echo ies) declared via update-alternatives"
        printf '%s\n' "${created[@]}" | LC_ALL=C sort | sed 's/^/       /'
    fi
    build_data::set_raw "apt_alternatives_linked" "${count}"
    return 0
}

# Debian ships clang as clang-NN; create the unversioned names (what update-alternatives would do).
function apt::link_compiler_names() {
    local real_root="${1}" bin_dir="${1}/usr/bin" versioned
    [[ -d "${bin_dir}" ]] || return 0
    versioned="$(find "${bin_dir}" -maxdepth 1 -name 'clang-[0-9]*' ! -name '*-*-*' | LC_ALL=C sort -V | tail -n 1)"
    if [[ -n "${versioned}" ]]; then
        [[ -e "${bin_dir}/clang" ]] || ln -s "$(basename "${versioned}")" "${bin_dir}/clang"
        [[ -e "${bin_dir}/clang++" ]] || ln -s "$(basename "${versioned}")" "${bin_dir}/clang++"
    fi
}

# Remove documentation and other bulk that is useless on a dyno.
function apt::prune_overlay() {
    local real_root="${1}"
    rm -rf \
        "${real_root}/usr/share/doc" "${real_root}/usr/share/man" "${real_root}/usr/share/info" \
        "${real_root}/usr/share/locale" "${real_root}/usr/share/lintian" "${real_root}/usr/share/bash-completion" \
        "${real_root}/usr/share/zsh" "${real_root}/var" "${real_root}/etc/apt"
}

# Parse `apt-get -s install` output into name=version lines.
function apt::_parse_simulation() {
    sed -n -E 's/^Inst ([^ ]+) (\[[^]]+\] )?\(([^ ]+) .*/\1=\3/p'
}

# Installs the requested packages (and their missing dependencies) into the overlay.
#
# Usage: apt::install <lockfile-or-empty> <package>...
function apt::install() {
    local lockfile="${1}"
    shift
    local -a requested=("$@")
    local real_root view_root work
    real_root="$(apt::real_root)"
    view_root="$(apt::view_root)"
    work="${CPP_TMP:?}/apt"

    rm -rf "${work}" "${real_root}"
    mkdir -p "${work}/state/lists/partial" "${work}/cache/archives/partial" "${work}/debs" "${real_root}"

    local -a opts=(
        -o debug::nolocking=true
        -o "dir::cache=${work}/cache"
        -o "dir::state=${work}/state"
        -o APT::Install-Recommends=false
        -o Acquire::Retries=3
    )

    output::step "Updating package index (private apt state, no root)"
    local update_log="${work}/update.log"
    if ! apt-get "${opts[@]}" update >"${update_log}" 2>&1; then
        tail -n 20 "${update_log}" | output::filter
        output::error <<EOF
        Error: 'apt-get update' failed.

        The buildpack needs the Ubuntu package index to install: ${requested[*]}
        Check that the build has network access to the Ubuntu archive and retry.
        Details are shown above.
EOF
        utils::die "apt::update-failed" "${requested[*]}"
    fi

    # Resolve the full list of packages and versions.
    local -a resolved=()
    local line
    if [[ -n "${lockfile}" ]]; then
        output::step "Using pinned package versions from $(basename "${lockfile}")"
        local pinned_pkg
        for pinned_pkg in "${requested[@]}"; do
            if ! grep -qE "^${pinned_pkg%%=*}=" "${lockfile}"; then
                output::error <<EOF
        Error: '${pinned_pkg%%=*}' is required but is not listed in $(basename "${lockfile}").

        The lockfile pins the complete package set. Regenerate it from the "Resolved packages"
        list printed by a build without a lockfile, or delete the lockfile to resolve freshly.
EOF
                utils::die "apt::lockfile-incomplete" "${pinned_pkg%%=*}"
            fi
        done
        while IFS= read -r line; do
            [[ -z "${line}" || "${line}" == \#* ]] && continue
            resolved+=("${line}")
        done <"${lockfile}"
    else
        local simulation
        if ! simulation="$(apt-get "${opts[@]}" -s install "${requested[@]}" 2>&1)"; then
            printf '%s\n' "${simulation}" | tail -n 20 | output::filter
            output::error <<EOF
        Error: Could not resolve the apt packages: ${requested[*]}

        A package name may be misspelt or unavailable on this stack. Details are shown above.
EOF
            utils::die "apt::resolve-failed" "${requested[*]}"
        fi
        while IFS= read -r line; do
            resolved+=("${line}")
        done < <(printf '%s\n' "${simulation}" | apt::_parse_simulation | LC_ALL=C sort -u)
    fi

    # Drop denied system packages.
    local -a to_download=()
    local entry name
    for entry in "${resolved[@]+"${resolved[@]}"}"; do
        name="${entry%%=*}"
        if [[ "${name}" =~ ${APT_DENYLIST_REGEX} ]]; then
            output::warning <<EOF
        Warning: Not overlaying core system package '${name}'; the stack's own copy is used.
EOF
            continue
        fi
        to_download+=("${entry}")
    done

    if [[ "${#to_download[@]}" -eq 0 ]]; then
        output::step "All requested packages are already part of the stack image"
        return 0
    fi

    output::step "Downloading ${#to_download[@]} package(s) (signature-verified by apt)"
    local download_log="${work}/download.log"
    if ! (cd "${work}/debs" && apt-get "${opts[@]}" download "${to_download[@]}" >"${download_log}" 2>&1); then
        tail -n 20 "${download_log}" | output::filter
        output::error <<EOF
        Error: Downloading packages failed.

        If you use a lockfile (cpp-apt.lock), a pinned version may no longer be available in the
        Ubuntu archive; regenerate the lockfile. Details are shown above.
EOF
        utils::die "apt::download-failed" "${to_download[*]}"
    fi

    local deb_count
    deb_count="$(find "${work}/debs" -maxdepth 1 -name '*.deb' | wc -l)"
    if ((deb_count < ${#to_download[@]})); then
        output::error <<EOF
        Error: Expected ${#to_download[@]} downloaded package(s) but found ${deb_count}.
EOF
        utils::die "apt::download-incomplete" "${deb_count}/${#to_download[@]}"
    fi

    output::step "Unpacking packages into the overlay"
    local deb manifest="${real_root}/../manifest"
    : >"${manifest}"
    for deb in "${work}"/debs/*.deb; do
        dpkg-deb -x "${deb}" "${real_root}"
        printf '%s=%s\n' "$(dpkg-deb -f "${deb}" Package)" "$(dpkg-deb -f "${deb}" Version)" >>"${manifest}"
    done
    LC_ALL=C sort -o "${manifest}" "${manifest}"

    apt::apply_alternatives "${real_root}" "${work}"/debs/*.deb
    apt::rewrite_pc_files "${real_root}" "${view_root}"
    apt::fix_dangling_symlinks "${real_root}"
    apt::link_compiler_names "${real_root}"
    apt::prune_overlay "${real_root}"

    output::step "Resolved packages (copy into cpp-apt.lock to pin these exact versions):"
    sed 's/^/       /' "${manifest}"
    build_data::set_raw "apt_package_count" "${#to_download[@]}"
}
