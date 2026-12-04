# Unit tests for small helpers that no other test reaches (found by the coverage run): build_data::get,
# build_data::get_previous, utils::quote and utils::abort_internal_error. Real shell functions, no mocks.

test_unit_build_data_get_returns_the_last_value_and_nothing_for_unknown_keys() {
    load_libs
    build_data::set_string "color" "red"
    build_data::set_string "color" "blue"
    build_data::set_raw "count" "7"
    assert_eq "$(build_data::get color)" "blue" "the last recorded value wins"
    assert_eq "$(build_data::get count)" "7"
    assert_eq "$(build_data::get missing)" ""
    build_data::set_string "tabbed" $'a\tb\nc'
    assert_eq "$(build_data::get tabbed)" "a b c" "control characters must be sanitised"
}

test_unit_build_data_get_without_a_data_file_is_empty_not_an_error() {
    load_libs
    rm -f "${BUILD_DATA_FILE}"
    assert_eq "$(build_data::get anything)" ""
    rm -f "${PREVIOUS_BUILD_DATA_FILE}"
    assert_eq "$(build_data::get_previous anything)" ""
}

test_unit_build_data_get_previous_reads_the_previous_build() {
    load_libs
    build_data::set_string "cache_status" "empty"
    build_data::setup                                   # a new build starts: the current data becomes the previous data
    build_data::set_string "cache_status" "reused"
    assert_eq "$(build_data::get cache_status)" "reused"
    assert_eq "$(build_data::get_previous cache_status)" "empty"
}

test_unit_quote_output_is_safe_to_reuse_in_the_shell() {
    load_libs
    local v quoted back
    for v in 'plain' 'with space' "single'quote" 'dq"uote' '$HOME `id` $(id)' $'new\nline' '*glob?' '; rm -rf /' ''; do
        quoted="$(utils::quote "${v}")"
        # test-only eval: proves the quoting round-trips every value without executing any of it
        eval "back=${quoted}"
        [[ "${back}" == "${v}" ]] || fail "value did not round-trip through utils::quote: [${v}] -> [${back}]"
    done
}

test_unit_abort_internal_error_exits_nonzero_reports_and_records_the_reason() {
    load_libs
    local out rc=0
    out="$( (utils::abort_internal_error "Unhandled build system: bogus") 2>&1 )" || rc=$?
    assert_eq "${rc}" "1"
    assert_contains "${out}" "Internal Error: Unhandled build system: bogus"
    assert_eq "$(build_data::get failure_reason)" "internal-error::abort"
    assert_contains "$(build_data::get failure_detail)" "Unhandled build system: bogus"
}
