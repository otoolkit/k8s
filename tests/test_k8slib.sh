#!/usr/bin/env bash
# lib/k8s.sh 纯函数：不碰集群、不写盘。
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

# shellcheck source=../lib/k8s.sh
. "$TEST_ROOT/vendor/shellkit/lib/bootstrap.sh"
. "$TEST_ROOT/lib/k8s.sh"

# 本文件按用例自己管理 KUBECONFIG（“显式 KUBECONFIG 优先/无文件不发现”两类断言），
# 清掉 runner 的全局隔离值，避免互相打架。
unset KUBECONFIG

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

# CASE: k8s_distro 环境变量覆盖
assert_eq "k3s" "$(K8S_DISTRO=k3s k8s_distro)" "env override k3s"
assert_eq "kubeadm" "$(K8S_DISTRO=kubeadm k8s_distro)" "env override kubeadm"

# CASE: k8s_distro 自动判定结果只可能是三种取值之一
# （本机可能真的装了 k3s/kubeadm，所以不断言具体值，只断言合法）
_d=$(k8s_distro)
case "$_d" in
  k3s | kubeadm | unknown) assert_true true ;;
  *) assert_false true ;;
esac

# CASE: k8s_conf_dd 按发行版选默认值
assert_eq "k3s-default" "$(K8S_DISTRO=k3s k8s_conf_dd K8TB_TEST_KEY k3s-default km-default)" "k3s picks k3s default"
assert_eq "km-default" "$(K8S_DISTRO=kubeadm k8s_conf_dd K8TB_TEST_KEY k3s-default km-default)" "kubeadm picks kubeadm default"
assert_eq "km-default" "$(K8S_DISTRO=unknown k8s_conf_dd K8TB_TEST_KEY k3s-default km-default)" "unknown falls back to kubeadm default (compat)"

# CASE: k8s_conf_dd 不破坏取值优先级（环境变量仍然压过默认值）
assert_eq "from-env" "$(K8S_DISTRO=k3s K8TB_TEST_KEY=from-env k8s_conf_dd K8TB_TEST_KEY k3s-default km-default)" "env wins over distro default"

# CASE: k8s_context_args 自动发现 k3s kubeconfig
#   - 本机若无 /etc/rancher/k3s/k3s.yaml，即使判定为 k3s 也不硬造路径
#   - 显式 KUBECONFIG 永远优先
__r=""
K8S_DISTRO=k3s k8s_context_args __r
if [ -f /etc/rancher/k3s/k3s.yaml ]; then
  assert_contains "$__r" "--kubeconfig /etc/rancher/k3s/k3s.yaml" "auto-discovers k3s kubeconfig on k3s host"
else
  assert_eq "" "$__r" "no discovery without the file present"
fi
__r=""
KUBECONFIG=/tmp/k8tb-test-kc.yaml k8s_context_args __r
assert_contains "$__r" "--kubeconfig /tmp/k8tb-test-kc.yaml" "explicit KUBECONFIG wins"
