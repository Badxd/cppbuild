# Security and robustness regression tests: archive extraction, unusual build paths, file permissions, secrets.
# All of these run the real buildpack against real files; the only mock is curl (no network), which hands back a local
# file for the checksum-verified libntgcalls download.

_ntg_archive_app() {   # <archive-file>: a direct build that tries to install libntgcalls from the given archive
    local archive="${1}"
    fixture direct_hello
    use_mock curl
    export MOCK_CURL_FILE="${archive}"
    set_cfg CPP_DEPS ntgcalls
    set_cfg NTGCALLS_URL "https://example.invalid/$(basename "${archive}")"   # the extension selects tar or unzip
    set_cfg NTGCALLS_SHA256 "$(sha256sum "${archive}" | awk '{print $1}')"
}

test_security_tar_symlink_then_write_cannot_escape_the_install_directory() {
    kind real "real tar extraction of a crafted archive"
    mkdir -p "${T}/outside"
    python3 - "${T}" <<'EOF'
import sys, tarfile, io
t = sys.argv[1]
a = tarfile.open(t + '/evil.tar', 'w')
ti = tarfile.TarInfo('ntgcalls'); ti.type = tarfile.SYMTYPE; ti.linkname = t + '/outside'; a.addfile(ti)
d = b'owned\n'; ti = tarfile.TarInfo('ntgcalls/owned.txt'); ti.size = len(d); a.addfile(ti, io.BytesIO(d))
a.close()
EOF
    _ntg_archive_app "${T}/evil.tar"
    compile_fails
    assert_log_lacks "Unsupported archive type"      # the build must get as far as extracting, or this test proves nothing
    assert_log_has "Downloading libntgcalls (SHA-256 verified)"
    assert_log_has "could not be extracted"
    assert_log_lacks "Re-run with BUILDPACK_XTRACE"  # a clear message, not an internal-error stack trace
    assert_contains "$("${BP}/bin/report" "${APP}" "${CACHE}" "${ENVD}")" "ntgcalls::extract-failed"
    assert_no_file "${APP}/.heroku/cpp/ntgcalls"      # no partial installation is left behind
    assert_eq "$(ls -A "${T}/outside" | wc -l)" "0" "a file was written outside the extraction directory"
}

test_security_zip_symlink_then_write_cannot_escape_the_install_directory() {
    kind real "real unzip extraction of a crafted archive"
    command -v unzip >/dev/null 2>&1 || skip "unzip is not installed"
    mkdir -p "${T}/outside"
    python3 - "${T}" <<'EOF'
import sys, zipfile
t = sys.argv[1]
z = zipfile.ZipFile(t + '/evil.zip', 'w')
zi = zipfile.ZipInfo('ntgcalls'); zi.create_system = 3; zi.external_attr = (0o120777 << 16)
z.writestr(zi, t + '/outside')
z.writestr('ntgcalls/owned.txt', 'owned\n')
z.close()
EOF
    _ntg_archive_app "${T}/evil.zip"
    compile_fails
    assert_log_lacks "Unsupported archive type"      # the build must get as far as extracting, or this test proves nothing
    assert_log_has "Downloading libntgcalls (SHA-256 verified)"
    assert_log_has "could not be extracted"
    assert_log_lacks "Re-run with BUILDPACK_XTRACE"  # a clear message, not an internal-error stack trace
    assert_contains "$("${BP}/bin/report" "${APP}" "${CACHE}" "${ENVD}")" "ntgcalls::extract-failed"
    assert_no_file "${APP}/.heroku/cpp/ntgcalls"      # no partial installation is left behind
    assert_eq "$(ls -A "${T}/outside" | wc -l)" "0" "a file was written outside the extraction directory"
}

test_security_build_path_with_spaces_and_shell_metacharacters_works() {
    kind real "real build in a directory whose name contains spaces, quotes and shell metacharacters"
    APP="${T}/my app & co (v1) \$HOME 'q'"
    mkdir -p "${APP}"
    fixture direct_hello
    compile_ok
    assert_file "${APP}/build/app"
    bash -n "${APP}/.profile.d/cpp.sh" || fail ".profile.d/cpp.sh is not valid bash for this path"
    assert_contains "$(env -i HOME="${APP}" bash -c 'for f in "$HOME"/.profile.d/*.sh; do source "$f"; done; "$HOME/build/app"')" "direct 42"
    [[ ! -e "${T}/my" && ! -e "${T}/co" ]] || fail "word splitting created stray paths"
}

test_security_slug_has_no_world_writable_files_or_directories() {
    kind real "real build, real find"
    fixture make_hello
    compile_ok
    local bad
    bad="$(find "${APP}/.heroku" "${APP}/.profile.d" ! -type l -perm -o+w 2>/dev/null || true)"
    [[ -z "${bad}" ]] || fail "world-writable paths in the slug: ${bad}"
}

test_security_config_secrets_never_land_in_slug_files() {
    kind real "real build; a distinctive secret is set as a config var and searched for in every slug file"
    fixture make_hello
    set_cfg DATABASE_URL "postgres://user:Tr0ub4dor-needle-9f3a@db.example.invalid/x"
    set_cfg TELEGRAM_BOT_TOKEN "123456789:needle-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    compile_ok
    local hits
    hits="$(grep -rIl -e 'Tr0ub4dor-needle' -e 'needle-AAAA' "${APP}" 2>/dev/null || true)"
    [[ -z "${hits}" ]] || fail "secret value found in: ${hits}"
}

test_security_profile_d_scripts_are_valid_and_free_of_eval() {
    kind real "real build, real bash -n"
    fixture make_hello
    compile_ok
    local f
    for f in "${APP}"/.profile.d/*.sh; do
        bash -n "${f}" || fail "${f} is not valid bash"
        ! grep -qE '\beval\b' "${f}" || fail "${f} uses eval"
    done
}

_benign_ntg_archives() {   # builds ${T}/benign.tar and ${T}/benign.zip with a real (tiny) shared library
    mkdir -p "${T}/benign/include" "${T}/benign/lib"
    : >"${T}/benign/include/ntgcalls.h"
    echo 'int ntg_fake(void){ return 1; }' >"${T}/ntg.cpp"
    g++ -shared -fPIC -o "${T}/benign/lib/libntgcalls.so" "${T}/ntg.cpp"
    tar -cf "${T}/benign.tar" -C "${T}/benign" .
    python3 - "${T}" <<'EOF'
import sys, zipfile, os
t = sys.argv[1]
z = zipfile.ZipFile(t + '/benign.zip', 'w')
for r, _, fs in os.walk(t + '/benign'):
    for f in fs:
        p = os.path.join(r, f)
        z.write(p, os.path.relpath(p, t + '/benign'))
z.close()
EOF
}

test_security_positive_control_benign_tar_archive_installs() {
    kind real "real tar extraction; proves the escape tests above fail BECAUSE of the attack, not because archives never work"
    _benign_ntg_archives
    _ntg_archive_app "${T}/benign.tar"
    compile_ok
    assert_log_has "libntgcalls: found header"
    assert_file "${APP}/.heroku/cpp/ntgcalls/lib/libntgcalls.so"
}

test_security_positive_control_benign_zip_archive_installs() {
    kind real "real unzip extraction; proves the zip escape test fails BECAUSE of the attack"
    command -v unzip >/dev/null 2>&1 || skip "unzip is not installed"
    _benign_ntg_archives
    _ntg_archive_app "${T}/benign.zip"
    compile_ok
    assert_log_has "libntgcalls: found header"
    assert_file "${APP}/.heroku/cpp/ntgcalls/lib/libntgcalls.so"
}

test_ntgcalls_zip_archive_without_unzip_fails_with_a_clear_message() {
    kind real "real build with unzip hidden from PATH"
    command -v unzip >/dev/null 2>&1 || skip "unzip is not installed, so it cannot be hidden"
    _benign_ntg_archives
    _ntg_archive_app "${T}/benign.zip"
    hide_tools unzip
    compile_fails
    assert_log_has "unzip"
    assert_contains "$("${BP}/bin/report" "${APP}" "${CACHE}" "${ENVD}")" "ntgcalls::no-unzip"
}

test_ntgcalls_download_failure_is_reported_and_leaves_no_cache_entry() {
    kind mock "curl is the offline mock and exits 6 (no file configured)"
    fixture direct_hello
    use_mock curl
    unset MOCK_CURL_FILE
    set_cfg CPP_DEPS ntgcalls
    set_cfg NTGCALLS_URL "https://example.invalid/ntgcalls.tar.gz"
    set_cfg NTGCALLS_SHA256 "$(printf 'a%.0s' {1..64})"
    compile_fails
    assert_log_has "Downloading libntgcalls failed"
    assert_eq "$(ls "${CACHE}/cpp" 2>/dev/null | grep -c '^ntgcalls-' || true)" "0"
}

test_ntgcalls_url_and_dir_together_are_rejected() {
    kind real "config validation"
    fixture direct_hello
    set_cfg CPP_DEPS ntgcalls
    set_cfg NTGCALLS_URL "https://example.invalid/x.tar.gz"
    set_cfg NTGCALLS_SHA256 "$(printf 'b%.0s' {1..64})"
    set_cfg NTGCALLS_DIR "vendor/ntgcalls"
    compile_fails
    assert_log_has "NTGCALLS_URL and NTGCALLS_DIR are both set"
}

test_ntgcalls_archive_with_an_unsupported_extension_is_rejected_clearly() {
    kind real "the build stops at the archive-type check with a clear message and records the reason"
    _benign_ntg_archives
    cp "${T}/benign.tar" "${T}/benign.pkg"
    _ntg_archive_app "${T}/benign.pkg"
    compile_fails
    assert_log_has "Unsupported archive type 'benign.pkg'"
    assert_log_lacks "Re-run with BUILDPACK_XTRACE"
    assert_contains "$("${BP}/bin/report" "${APP}" "${CACHE}" "${ENVD}")" "ntgcalls::archive-type"
}
