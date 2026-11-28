#!/usr/bin/env bash
# Builds a tiny offline "Ubuntu archive" of FAKE -dev packages (real .deb files built with dpkg-deb)
# for the mock apt-get. The libraries implement only the few symbols the fixtures use. They are
# test doubles: they prove the buildpack's install/relocate/link pipeline, NOT compatibility with
# the real OpenSSL, zlib, SQLite, libcurl, Boost or nlohmann-json.

TRIPLET="x86_64-linux-gnu"

# fake_lib <staging> <libname> <source-text>   -> static library in the multiarch lib dir
fake_lib() {
    local stage="${1}" lib="${2}" src="${3}"
    mkdir -p "${stage}/usr/lib/${TRIPLET}"
    local tmp
    tmp="$(mktemp -d)"
    printf '%s\n' "${src}" >"${tmp}/${lib}.c"
    gcc -c -O1 "${tmp}/${lib}.c" -o "${tmp}/${lib}.o"
    ar rcs "${stage}/usr/lib/${TRIPLET}/lib${lib}.a" "${tmp}/${lib}.o"
    rm -rf "${tmp}"
}

# fake_pc <staging> <module> <libs>
fake_pc() {
    local stage="${1}" module="${2}" libs="${3}"
    mkdir -p "${stage}/usr/lib/${TRIPLET}/pkgconfig"
    cat >"${stage}/usr/lib/${TRIPLET}/pkgconfig/${module}.pc" <<EOF
prefix=/usr
libdir=\${prefix}/lib/${TRIPLET}
includedir=\${prefix}/include

Name: ${module}
Description: FAKE test double for ${module}
Version: 9.9.9
Libs: -L\${libdir} ${libs}
Cflags: -I\${includedir}
EOF
}

# mkdeb <repo> <name> <version> <deps> <installed> <staging-dir>
mkdeb() {
    local repo="${1}" name="${2}" version="${3}" deps="${4}" installed="${5}" stage="${6}"
    mkdir -p "${stage}/DEBIAN" "${repo}/debs"
    cat >"${stage}/DEBIAN/control" <<EOF
Package: ${name}
Version: ${version}
Architecture: amd64
Maintainer: test <test@example.invalid>
Description: fake package for buildpack tests
EOF
    dpkg-deb --build --root-owner-group "${stage}" "${repo}/debs/${name}_${version//:/%3a}_amd64.deb" >/dev/null
    echo "${name}|${version}|${deps}|${installed}" >>"${repo}/index"
}

# build_fake_repo <repo-dir>
build_fake_repo() {
    local repo="${1}" work s
    work="$(mktemp -d)"
    mkdir -p "${repo}"
    : >"${repo}/index"

    # --- zlib1g-dev (depends on a runtime package, plus libc6 which must never be overlaid)
    s="${work}/zlib"; mkdir -p "${s}/usr/include"
    echo 'extern "C" { const char* zlibVersion(void); unsigned long compressBound(unsigned long); }' >"${s}/usr/include/zlib.h"
    fake_lib "${s}" z 'const char* zlibVersion(void){return "fake-zlib-9.9.9";} unsigned long compressBound(unsigned long n){return n+n/1000+13;}'
    fake_pc "${s}" zlib "-lz"
    mkdeb "${repo}" zlib1g-dev "1:1.3.dfsg-3.1ubuntu2.3" "libfakeruntime1 libc6" 0 "${s}"

    s="${work}/rt"; mkdir -p "${s}/usr/share/fakeruntime" "${s}/usr/share/doc/libfakeruntime1"
    echo marker >"${s}/usr/share/fakeruntime/marker"; echo doc >"${s}/usr/share/doc/libfakeruntime1/copyright"
    mkdeb "${repo}" libfakeruntime1 "1.0-1" "" 0 "${s}"

    # --- openssl
    s="${work}/ssl"; mkdir -p "${s}/usr/include/openssl"
    echo 'extern "C" { unsigned char* SHA256(const unsigned char*, unsigned long, unsigned char*); const char* OpenSSL_version(int); }' >"${s}/usr/include/openssl/ssl.h"
    fake_lib "${s}" crypto 'unsigned char* SHA256(const unsigned char* d, unsigned long n, unsigned char* o){ for(unsigned long i=0;i<n;++i) o[i%32]^=d[i]; return o; }'
    fake_lib "${s}" ssl 'const char* OpenSSL_version(int t){ (void)t; return "fake-openssl"; }'
    fake_pc "${s}" openssl "-lssl -lcrypto"
    mkdeb "${repo}" libssl-dev "3.0.13-0ubuntu3.16" "" 0 "${s}"

    # --- sqlite3 (declares a dependency on libc6 to exercise the overlay denylist)
    s="${work}/sqlite"; mkdir -p "${s}/usr/include"
    echo 'extern "C" const char* sqlite3_libversion(void);' >"${s}/usr/include/sqlite3.h"
    fake_lib "${s}" sqlite3 'const char* sqlite3_libversion(void){return "fake-sqlite-9.9.9";}'
    fake_pc "${s}" sqlite3 "-lsqlite3"
    mkdeb "${repo}" libsqlite3-dev "3.45.1-1ubuntu2" "libc6" 0 "${s}"

    # --- libcurl
    s="${work}/curl"; mkdir -p "${s}/usr/include/curl"
    echo 'extern "C" const char* curl_version(void);' >"${s}/usr/include/curl/curl.h"
    fake_lib "${s}" curl 'const char* curl_version(void){return "fake-curl-9.9.9";}'
    fake_pc "${s}" libcurl "-lcurl"
    mkdeb "${repo}" libcurl4-openssl-dev "8.5.0-2ubuntu10.6" "" 0 "${s}"

    # --- boost (header only) + a compiled component
    s="${work}/boost"; mkdir -p "${s}/usr/include/boost"
    echo '#define BOOST_VERSION 109999' >"${s}/usr/include/boost/version.hpp"
    mkdeb "${repo}" libboost-dev "1.83.0.1ubuntu2" "" 0 "${s}"
    s="${work}/boostsys"
    fake_lib "${s}" boost_system 'int fake_boost_system_symbol(void){return 1;}'
    mkdeb "${repo}" libboost-system-dev "1.83.0.1ubuntu2" "" 0 "${s}"

    # --- nlohmann-json (header only + pkg-config)
    s="${work}/json"; mkdir -p "${s}/usr/include/nlohmann"
    cat >"${s}/usr/include/nlohmann/json.hpp" <<'EOF'
#pragma once
#include <map>
#include <string>
namespace nlohmann {
struct json {
    std::map<std::string, std::string> m;
    std::string& operator[](const std::string& k) { return m[k]; }
    std::string dump() const {
        std::string out = "{";
        for (auto& [k, v] : m) out += (out.size() > 1 ? "," : "") + std::string("\"") + k + "\":\"" + v + "\"";
        return out + "}";
    }
};
}
EOF
    mkdir -p "${s}/usr/share/pkgconfig"
    cat >"${s}/usr/share/pkgconfig/nlohmann_json.pc" <<'EOF'
prefix=/usr
includedir=${prefix}/include
Name: nlohmann_json
Description: FAKE nlohmann json
Version: 9.9.9
Cflags: -I${includedir}
EOF
    mkdeb "${repo}" nlohmann-json3-dev "3.11.3-1" "" 0 "${s}"

    # --- an extra package for CPP_APT_PACKAGES tests
    s="${work}/extra"; mkdir -p "${s}/usr/share/extra"
    echo extra >"${s}/usr/share/extra/file"
    mkdeb "${repo}" libtestextra-dev "2.0-1" "" 0 "${s}"

    # --- FFmpeg runtime test doubles. NOT the real FFmpeg or PulseAudio.
    # libfakepulse.so.0 mimics Debian's libpulse.so.0: it needs a companion library that lives in a PRIVATE
    # subdirectory and finds it through an ABSOLUTE RUNPATH, exactly as libpulse0 does with libpulsecommon-16.1.so.
    # The directory is called fakepulseaudio (not pulseaudio) so the doubles can never collide with a real
    # PulseAudio installation on the machine that runs the tests. `ffmpeg` is a tiny program that links to it.
    s="${work}/fakepulse"; mkdir -p "${s}/usr/lib/${TRIPLET}/fakepulseaudio"
    echo 'int fakepulse_common_value(void){ return 41; }' >"${work}/fpc.c"
    gcc -shared -fPIC -Wl,-soname,libfakepulsecommon-16.1.so \
        -o "${s}/usr/lib/${TRIPLET}/fakepulseaudio/libfakepulsecommon-16.1.so" "${work}/fpc.c"
    echo 'int fakepulse_common_value(void); int fakepulse_value(void){ return fakepulse_common_value() + 1; }' >"${work}/fp.c"
    gcc -shared -fPIC -Wl,-soname,libfakepulse.so.0 -o "${s}/usr/lib/${TRIPLET}/libfakepulse.so.0" "${work}/fp.c" \
        -L"${s}/usr/lib/${TRIPLET}/fakepulseaudio" -l:libfakepulsecommon-16.1.so \
        -Wl,--enable-new-dtags -Wl,-rpath,"/usr/lib/${TRIPLET}/fakepulseaudio"
    mkdeb "${repo}" libfakepulse0 "16.1-1fake" "" 0 "${s}"

    s2="${work}/fakeffmpeg"; mkdir -p "${s2}/usr/bin"
    cat >"${work}/ff.c" <<'EOF'
#include <stdio.h>
#include <string.h>
int fakepulse_value(void);
int main(int argc, char** argv) {
    if (argc > 1 && strcmp(argv[1], "-version") == 0) {
        printf("ffmpeg version fake-6.1.1 (test double, pulse=%d)\n", fakepulse_value());
        return 0;
    }
    fprintf(stderr, "fake ffmpeg: only -version is implemented\n");
    return 1;
}
EOF
    gcc -O1 -o "${s2}/usr/bin/ffmpeg" "${work}/ff.c" \
        -L"${s}/usr/lib/${TRIPLET}" -l:libfakepulse.so.0 -Wl,-rpath-link,"${s}/usr/lib/${TRIPLET}/fakepulseaudio"
    mkdeb "${repo}" ffmpeg "7:6.1.1-3fake1" "libfakepulse0" 0 "${s2}"

    # libc6 appears in the index so the mock can resolve it; the buildpack must never overlay it.
    echo "libc6|2.39-0ubuntu8.6||0" >>"${repo}/index"

    rm -rf "${work}"
}
