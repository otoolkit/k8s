#!/usr/bin/env bash
# lib/k8s.sh 纯函数：不碰集群、不写盘。
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

# shellcheck source=../lib/k8s.sh
. "$TEST_ROOT/vendor/shellkit/lib/bootstrap.sh"
. "$TEST_ROOT/lib/k8s.sh"

# CASE: k8s_is_number
assert_true k8s_is_number 0
assert_true k8s_is_number 42
assert_false k8s_is_number ""
assert_false k8s_is_number abc
assert_false k8s_is_number "4a"
assert_false k8s_is_number "-1"

# CASE: k8s_human_size
assert_eq "512B" "$(k8s_human_size 512)" "bytes"
assert_eq "2K" "$(k8s_human_size 2048)" "kilobytes"
assert_eq "3M" "$(k8s_human_size 3145728)" "megabytes"

# CASE: k8s_json_escape
assert_eq 'a\"b' "$(k8s_json_escape 'a"b')" "escape quotes"
assert_eq 'a\\\\b' "$(k8s_json_escape 'a\\b')" "escape backslash"

# CASE: k8s_count_lines / k8s_have_line
assert_eq "3" "$(printf 'a\nb\nc\n' | k8s_count_lines)" "count 3 lines"
assert_eq "0" "$(printf '' | k8s_count_lines)" "empty input is 0"
got=0
if printf 'a\nb\n' | k8s_have_line b; then got=1; fi
assert_eq "1" "$got" "finds existing line"
got=0
if printf 'a\nb\n' | k8s_have_line z; then got=1; fi
assert_eq "0" "$got" "missing line returns nonzero"

# CASE: k8s_check_note 记账与退出码
k8s_check_begin "unit"
k8s_check_ok "fine"
k8s_check_warn "careful"
assert_eq "1" "$K8S_CHK_OK" "ok counter"
assert_eq "1" "$K8S_CHK_WARN" "warn counter"
k8s_check_end >/dev/null
assert_eq "0" "$?" "warn only still exits 0"

k8s_check_begin "unit"
k8s_check_fail "bad"
out=$(k8s_check_end)
rc=$?
assert_eq "1" "$rc" "fail makes check_end return SK_ERR"
assert_contains "$out" "fail=1" "summary reports the fail count"

# CASE: k8s_check_summary_json
k8s_check_begin "t"
k8s_check_ok "x"
out=$(k8s_check_summary_json)
assert_contains "$out" '"ok":1' "json has ok count"
assert_contains "$out" '"title":"t"' "json has title"
