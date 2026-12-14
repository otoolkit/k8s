#!/usr/bin/env bash
# 回归 issue#14：宿主机 kubeconfig 指向黑洞 context 时的健壮性
#   1. k8s_kubectl 未显式给 --request-timeout 时注入默认值（否则单次调用等 TCP 超时）
#   2. k8s_cluster_reachable 进程内缓存（health all/菜单 banner 只探一次）
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

# shellcheck source=../lib/k8s.sh
. "$TEST_ROOT/vendor/shellkit/lib/bootstrap.sh"
. "$TEST_ROOT/lib/k8s.sh"

stub_reset
unset _K8TB_REACHABLE 2>/dev/null || true

# CASE: 默认注入 --request-timeout=10s（调用点没给时）
stub kubectl --exit 0
unset _K8TB_REACHABLE 2>/dev/null || true
k8s_kubectl get pods >/dev/null 2>&1
assert_stub_args kubectl "--request-timeout=10s" "default request-timeout injected"
unset -f kubectl

# CASE: K8S_CMD_TIMEOUT 可覆盖默认值
stub kubectl --exit 0
K8S_CMD_TIMEOUT=3s k8s_kubectl get nodes >/dev/null 2>&1
assert_stub_args kubectl "--request-timeout=3s" "K8S_CMD_TIMEOUT overrides default"
unset -f kubectl

# CASE: 调用方显式给 --request-timeout 时不重复注入
stub kubectl --exit 0
k8s_kubectl version --request-timeout=99s >/dev/null 2>&1
n=$(grep -c -- "--request-timeout" "$(_sk_stub_log kubectl)")
assert_eq "1" "$n" "explicit request-timeout must not be duplicated"
unset -f kubectl

# CASE: 可达性进程内缓存——两次调用只探测一次（reachable）
stub kubectl --exit 0
unset _K8TB_REACHABLE 2>/dev/null || true
k8s_cluster_reachable; r1=$?
k8s_cluster_reachable; r2=$?
assert_eq "0" "$r1" "first probe reachable"
assert_eq "0" "$r2" "second probe reachable(cached)"
n=$(grep -c -- "version" "$(_sk_stub_log kubectl)")
assert_eq "1" "$n" "reachability probe must run only once per process"
unset -f kubectl

# CASE: 不可达同样缓存（一次探测，多次调用一致非 0）
stub kubectl --exit 1
unset _K8TB_REACHABLE 2>/dev/null || true
k8s_cluster_reachable; r1=$?
k8s_cluster_reachable; r2=$?
assert_ne "0" "$r1" "probe fails when unreachable"
assert_ne "0" "$r2" "cached unreachable stays failing"
n=$(grep -c -- "version" "$(_sk_stub_log kubectl)")
assert_eq "1" "$n" "unreachable probe must also be cached"
unset -f kubectl
