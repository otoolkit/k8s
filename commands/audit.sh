#!/usr/bin/env bash
#
# audit 子命令 —— 安全基线审计。
# 检查常见的 K8s 安全配置问题。

cmd_audit() {
  local __scope="" __ns=""

  cli_opt_init
  cli_opt __ns --namespace -n 1
  cli_opts "$@" || return $?

  app_conf_load || return $?

  __scope=${SK_OPTS_LEFT[0]:-all}

  case "$__scope" in
    all | rbac | network | pod | secret | node) ;;
    *)
      k8s_suggest_action "${__scope}" all rbac network pod secret node
      return "$SK_USAGE"
      ;;
  esac

  if ! k8s_need_tools kubectl; then
    return "$SK_PRECOND"
  fi
  if ! k8s_cluster_reachable; then
    return "$SK_PRECOND"
  fi

  k8s_check_begin "安全基线审计"

  case "$__scope" in
    all)
      audit_rbac
      audit_network
      audit_pods
      audit_secrets
      audit_nodes
      ;;
    rbac) audit_rbac ;;
    network) audit_network ;;
    pod) audit_pods ;;
    secret) audit_secrets ;;
    node) audit_nodes ;;
  esac

  k8s_check_end
}

# audit_rbac —— RBAC 检查
audit_rbac() {
  # 1. 匿名用户权限
  local __anon=""
  __anon=$(k8s_kubectl get clusterrolebindings -o jsonpath='{range .items[*]}{.metadata.name}{" "}{range .roleRef}{"\n"}{end}{end}' 2>/dev/null | grep -B1 "system:anonymous" | head -1)
  if [ -n "$__anon" ]; then
    k8s_check_fail "匿名用户有集群权限: $__anon"
  else
    k8s_check_ok "匿名用户无集群权限"
  fi

  # 2. cluster-admin 绑定数量
  local __admin_count=0
  __admin_count=$(k8s_kubectl get clusterrolebindings -o json 2>/dev/null \
    | grep -c '"roleRef":{"kind":"ClusterRole","name":"cluster-admin"' || true)
  if [ "$__admin_count" -gt 3 ]; then
    k8s_check_warn "cluster-admin 绑定较多（$__admin_count 个），检查是否都需要"
  else
    k8s_check_ok "cluster-admin 绑定数量正常（${__admin_count}）"
  fi

  # 3. ServiceAccount 有无权限
  local __sa_count=0
  __sa_count=$(k8s_kubectl get clusterrolebindings -o json 2>/dev/null \
    | grep -c '"kind":"ServiceAccount"' || true)
  if [ "$__sa_count" -gt 20 ]; then
    k8s_check_warn "绑定到 ServiceAccount 的 clusterrolebinding 较多（${__sa_count}）"
  else
    k8s_check_ok "ServiceAccount 集群绑定数量正常（${__sa_count}）"
  fi
  return 0
}

# audit_network —— 网络策略检查
audit_network() {
  local __np_count=0 __ns_count=0
  __np_count=$(k8s_kubectl get networkpolicy --all-namespaces --no-headers 2>/dev/null | k8s_count_lines)
  __ns_count=$(k8s_kubectl get ns --no-headers 2>/dev/null | k8s_count_lines)

  if [ "$__np_count" -eq 0 ]; then
    k8s_check_warn "没有任何 NetworkPolicy（所有 Pod 可互访）"
  elif [ "$__np_count" -lt "$__ns_count" ]; then
    k8s_check_warn "NetworkPolicy 覆盖不全（$__np_count 个策略 / $__ns_count 个命名空间）"
  else
    k8s_check_ok "NetworkPolicy 覆盖良好（$__np_count 个策略）"
  fi

  # 默认拒绝策略
  local __default_deny=0
  __default_deny=$(k8s_kubectl get networkpolicy --all-namespaces -o json 2>/dev/null \
    | grep -c '"podSelector":{}' || true)
  if [ "$__default_deny" -eq 0 ]; then
    k8s_check_warn "没有默认拒绝的 NetworkPolicy"
  else
    k8s_check_ok "存在默认拒绝策略（$__default_deny 个）"
  fi
  return 0
}

# audit_pods —— Pod 安全检查
audit_pods() {
  # 1. privileged 容器
  local __priv=0
  __priv=$(k8s_kubectl get pods --all-namespaces -o json 2>/dev/null \
    | grep -c '"privileged":true' || true)
  if [ "$__priv" -gt 0 ]; then
    k8s_check_fail "存在 privileged 容器（$__priv 个）"
  else
    k8s_check_ok "无 privileged 容器"
  fi

  # 2. hostNetwork
  local __hostnet=0
  __hostnet=$(k8s_kubectl get pods --all-namespaces -o json 2>/dev/null \
    | grep -c '"hostNetwork":true' || true)
  if [ "$__hostnet" -gt 0 ]; then
    k8s_check_warn "存在 hostNetwork Pod（$__hostnet 个）"
  else
    k8s_check_ok "无 hostNetwork Pod"
  fi

  # 3. root 用户
  local __root=0
  __root=$(k8s_kubectl get pods --all-namespaces -o json 2>/dev/null \
    | grep -c '"runAsNonRoot":false' || true)
  if [ "$__root" -gt 0 ]; then
    k8s_check_warn "存在以 root 运行的 Pod（$__root 个）"
  else
    k8s_check_ok "无显式 root 运行的 Pod"
  fi

  # 4. 默认 namespace 有 Pod
  local __def_ns=0
  __def_ns=$(k8s_kubectl get pods -n default --no-headers 2>/dev/null | k8s_count_lines)
  if [ "$__def_ns" -gt 0 ]; then
    k8s_check_warn "default 命名空间有 $__def_ns 个 Pod（建议移到专用 ns）"
  else
    k8s_check_ok "default 命名空间无 Pod"
  fi
  return 0
}

# audit_secrets —— Secret 管理检查
audit_secrets() {
  # 1. Secret 数量
  local __sec_count=0
  __sec_count=$(k8s_kubectl get secrets --all-namespaces --no-headers 2>/dev/null | k8s_count_lines)
  if [ "$__sec_count" -gt 200 ]; then
    k8s_check_warn "Secret 数量较多（${__sec_count}），注意清理"
  else
    k8s_check_ok "Secret 数量正常（${__sec_count}）"
  fi

  # 2. 默认 namespace 的 Secret
  local __def_sec=0
  __def_sec=$(k8s_kubectl get secrets -n default --no-headers 2>/dev/null | k8s_count_lines)
  if [ "$__def_sec" -gt 0 ]; then
    k8s_check_warn "default 命名空间有 $__def_sec 个 Secret"
  else
    k8s_check_ok "default 命名空间无 Secret"
  fi

  # 3. ServiceAccount token 自动挂载
  local __sa_auto=0
  __sa_auto=$(k8s_kubectl get serviceaccounts --all-namespaces -o json 2>/dev/null \
    | grep -c '"automountServiceAccountToken":true' || true)
  if [ "$__sa_auto" -gt 10 ]; then
    k8s_check_warn "较多 ServiceAccount 自动挂载 token（${__sa_auto}）"
  else
    k8s_check_ok "ServiceAccount token 挂载正常"
  fi
  return 0
}

# audit_nodes —— 节点安全检查
audit_nodes() {
  # 1. kubelet 匿名认证
  # 这个需要在节点上查，这里只检查已知信息

  # 2. 节点标签敏感信息
  local __sensitive=0
  __sensitive=$(k8s_kubectl get nodes -o json 2>/dev/null \
    | grep -cE '"(password|token|secret|key)"' || true)
  if [ "$__sensitive" -gt 0 ]; then
    k8s_check_warn "节点标签可能包含敏感信息"
  else
    k8s_check_ok "节点标签无敏感信息"
  fi

  # 3. 未就绪节点（安全角度）
  local __not_ready=0
  __not_ready=$(k8s_kubectl get nodes --no-headers 2>/dev/null | awk '$2 != "Ready" {n++} END {print n+0}')
  if [ "$__not_ready" -gt 0 ]; then
    k8s_check_warn "有 $__not_ready 个节点未就绪（可能被攻击或故障）"
  else
    k8s_check_ok "所有节点就绪"
  fi
  return 0
}

# help_audit —— per-command --help
help_audit() {
  cat <<'EOF'
k8stoolbox audit — 安全基线审计

用法:
  k8stoolbox audit [范围]

范围:
  all         全部检查（默认）
  rbac        RBAC 权限（匿名用户、cluster-admin 数量）
  network     网络策略（覆盖、默认拒绝）
  pod         Pod 安全（privileged、hostNetwork、root）
  secret      Secret 管理（数量、default ns、token 挂载）
  node        节点安全（标签敏感信息、就绪状态）

示例:
  k8stoolbox audit                    # 全量审计
  k8stoolbox audit rbac               # 只查 RBAC
  k8stoolbox audit pod                # 只查 Pod 安全

退出码: 0=无 FAIL（可有告警）  1=有 FAIL  3=集群不可达
EOF
}

k8tb_cmd audit "安全基线审计（RBAC/网络/Pod/Secret/节点）" "audit [all|rbac|network|pod|secret|node]" \
  --group "健康与排障" --requires "kubectl" --risk low
