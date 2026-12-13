#!/usr/bin/env bash
#
# upgrade 子命令：集群升级前后的固定动作。
# 动作：precheck | plan | backup | apply | status
# 离线前提：所有二进制/镜像已提前分发到节点，本工具只做检查、编排与记录。

cmd_upgrade() {
  local __action="" __to="" __yes="" __dir="" __rc=0 __json=""

  cli_opt_init
  cli_opt __to --to "" 1
  cli_opt __dir --dir -d 1
  cli_opt __yes --yes -y
  cli_opt __json --json -j
  cli_opts "$@" || return $?

  app_conf_load || return $?

  __action=${SK_OPTS_LEFT[0]:-precheck}

  case "$__action" in
    precheck | plan | backup | apply | status) ;;
    *)
      k8s_suggest_action "${__action}" precheck plan backup apply status
      return "$SK_USAGE"
      ;;
  esac

  if ! k8s_need_tools kubectl; then
    return "$SK_PRECOND"
  fi

  case "$__action" in
    precheck)
      if [ -n "$__json" ]; then
        _k8s_upgrade_precheck_json || __rc=$?
      else
        upgrade_precheck || __rc=$?
      fi
      ;;
    plan)
      upgrade_plan "$__to" || __rc=$?
      ;;
    backup)
      log_info "调用 backup all（升级前快照）"
      cmd_backup all || __rc=$?
      ;;
    apply)
      upgrade_apply "$__to" "$__yes" || __rc=$?
      ;;
    status)
      upgrade_status || __rc=$?
      ;;
  esac
  return "$__rc"
}

# upgrade_precheck —— 只读检查，给出能不能升的结论
upgrade_precheck() {
  local __nodes="" __ver="" __min="" __pods_bad=0
  k8s_check_begin "升级前检查"

  if ! k8s_cluster_reachable; then
    k8s_check_fail "集群不可达"
    k8s_check_end
    return "$SK_ERR"
  fi
  k8s_check_ok "集群可达"

  __ver=$(k8s_kubectl version -o yaml 2>/dev/null | awk '/serverVersion:/{f=1} f&&/gitVersion:/{print $2; exit}' | tr -d '"')
  if [ -n "$__ver" ]; then
    k8s_check_ok "当前 server 版本: $__ver"
  else
    k8s_check_warn "取不到 server 版本"
  fi

  # 版本偏差：kubelet 与 apiserver 最多差一个次版本
  __nodes=$(k8s_kubectl get nodes --no-headers 2>/dev/null | awk '{print $1, $5}' || true)
  if [ -z "$__nodes" ]; then
    k8s_check_fail "取不到节点列表"
  else
    k8s_check_ok "节点数: $(printf '%s\n' "$__nodes" | k8s_count_lines)"
  fi

  # 未就绪节点
  local __not_ready=""
  __not_ready=$(k8s_kubectl get nodes --no-headers 2>/dev/null | awk '$2 != "Ready" {print $1}' | k8s_count_lines)
  if [ "${__not_ready:-0}" -gt 0 ]; then
    k8s_check_fail "存在未 Ready 节点（${__not_ready} 个）"
  else
    k8s_check_ok "所有节点 Ready"
  fi

  # 异常 Pod 不能带进升级窗口
  __pods_bad=$(k8s_kubectl get pods --all-namespaces --no-headers 2>/dev/null \
    | awk '$4 != "Running" && $4 != "Completed" {n++} END {print n+0}')
  if [ "${__pods_bad:-0}" -gt 0 ]; then
    k8s_check_warn "存在非 Running/Completed Pod（${__pods_bad} 个），建议先处理"
  else
    k8s_check_ok "无异常 Pod"
  fi

  # PDB 覆盖情况：升级时保护业务
  if k8s_kubectl get pdb --all-namespaces --no-headers 2>/dev/null | k8s_count_lines | grep -qx '0'; then
    k8s_check_warn "没有任何 PodDisruptionBudget，升级驱逐不受保护"
  else
    k8s_check_ok "PDB 已配置"
  fi

  # 证书有效期（kubeadm 证书）
  upgrade_check_certs

  # etcd 健康
  if os_has_cmd etcdctl; then
    local __ep="" __cacert="" __cert="" __key=""
    __ep=$(k8s_conf ETCD_ENDPOINTS "https://127.0.0.1:2379")
    __cacert=$(k8s_conf_dd ETCD_CACERT "/var/lib/rancher/k3s/server/tls/etcd/ca.crt" "/etc/kubernetes/pki/etcd/ca.crt")
    __cert=$(k8s_conf_dd ETCD_CERT "/var/lib/rancher/k3s/server/tls/etcd/server.crt" "/etc/kubernetes/pki/etcd/server.crt")
    __key=$(k8s_conf_dd ETCD_KEY "/var/lib/rancher/k3s/server/tls/etcd/server.key" "/etc/kubernetes/pki/etcd/server.key")
    if [ -f "$__cacert" ] && [ -f "$__cert" ] && [ -f "$__key" ]; then
      if run --no-die etcdctl --endpoints="$__ep" --cacert="$__cacert" --cert="$__cert" --key="$__key" endpoint health >/dev/null 2>&1; then
        k8s_check_ok "etcd 健康"
      else
        k8s_check_fail "etcd 健康检查失败"
      fi
    else
      k8s_check_skip "etcd 检查: 证书不在本机（非控制面）"
    fi
  else
    k8s_check_skip "etcd 检查: 无 etcdctl"
  fi

  k8s_check_end
}

# upgrade_check_certs —— 证书到期提醒（复用检查记账）
upgrade_check_certs() {
  local __pki="" __f="" __left="" __warn_days=""
  __pki=$(k8s_conf_dd KUBEADM_PKI_DIR "/var/lib/rancher/k3s/server/tls" "/etc/kubernetes/pki")
  __warn_days=$(k8s_conf HEALTH_CERT_WARN_DAYS "30")

  if [ ! -d "$__pki" ]; then
    k8s_check_skip "证书检查: 无 PKI 目录"
    return 0
  fi
  if ! os_has_cmd openssl; then
    k8s_check_skip "证书检查: 无 openssl"
    return 0
  fi

  for __f in "$__pki"/*.crt "$__pki"/*/*.crt; do
    [ -f "$__f" ] || continue
    __left=$(openssl x509 -in "$__f" -noout -checkend "$((__warn_days * 86400))" 2>/dev/null && echo ok || echo expiring)
    if [ "$__left" = "ok" ]; then
      k8s_check_ok "证书有效(>${__warn_days}d): $(basename "$__f")"
    else
      k8s_check_warn "证书即将过期(<${__warn_days}d): $__f"
    fi
  done
  return 0
}

# upgrade_plan TO —— 打印可执行的升级步骤（离线版）
upgrade_plan() {
  local __to=${1:-} __cur=""
  __cur=$(k8s_kubectl version -o yaml 2>/dev/null | awk '/serverVersion:/{f=1} f&&/gitVersion:/{print $2; exit}' | tr -d '"')

  if [ "$(k8s_distro)" = "k3s" ]; then
    printf '%s\n' "# K3s 升级计划（离线）" \
      "当前版本: ${__cur:-unknown}" \
      "目标版本: ${__to:-（未指定，用 --to 填）}" \
      "" \
      "## 0. 前置" \
      "  k8stoolbox upgrade precheck" \
      "  k8stoolbox backup all            # 必须先有备份" \
      "  # 分发离线包: k3s 二进制（或 install.sh）+ 目标版本镜像 tar" \
      "" \
      "## 1. 控制面（逐台）" \
      "  # 换二进制: install -m755 k3s /usr/local/bin/k3s" \
      "  systemctl stop k3s && install -m755 k3s /usr/local/bin/k3s && systemctl start k3s" \
      "  kubectl drain <node> --ignore-daemonsets --delete-emptydir-data" \
      "  kubectl uncordon <node>" \
      "" \
      "## 2. 工作节点（逐台，配合 PDB）" \
      "  kubectl drain <node> --ignore-daemonsets --delete-emptydir-data" \
      "  # 换 k3s 二进制后重启: systemctl restart k3s" \
      "  kubectl uncordon <node>" \
      "" \
      "## 3. 收尾" \
      "  k8stoolbox health all" \
      "  k8stoolbox upgrade status"
    return 0
  fi

  printf '%s\n' "# K8s 升级计划（离线）" \
    "当前版本: ${__cur:-unknown}" \
    "目标版本: ${__to:-（未指定，用 --to 填）}" \
    "" \
    "## 0. 前置" \
    "  k8stoolbox upgrade precheck" \
    "  k8stoolbox backup all            # 必须先有备份" \
    "  # 分发离线包: kubeadm/kubelet/kubectl 二进制 + 目标版本镜像 tar" \
    "" \
    "## 1. 控制面（逐台）" \
    "  kubeadm upgrade plan" \
    "  kubeadm upgrade apply v<目标版本> --yes" \
    "  # 换二进制: install -m755 kubeadm /usr/bin/ && systemctl daemon-reload && systemctl restart kubelet" \
    "  kubectl drain <node> --ignore-daemonsets --delete-emptydir-data" \
    "  # 换 kubelet/kubectl 二进制后 uncordon" \
    "  kubectl uncordon <node>" \
    "" \
    "## 2. 工作节点（逐台，配合 PDB）" \
    "  kubectl drain <node> --ignore-daemonsets --delete-emptydir-data" \
    "  kubeadm upgrade node" \
    "  # 换 kubelet 二进制, daemon-reload, restart kubelet" \
    "  kubectl uncordon <node>" \
    "" \
    "## 3. 收尾" \
    "  k8stoolbox health all" \
    "  k8stoolbox upgrade status"
  return 0
}

# upgrade_apply TO YES —— 只在控制面执行 kubeadm upgrade apply
upgrade_apply() {
  local __to=${1:-} __yes=${2:-}

  if [ -z "$__to" ]; then
    log_error "必须指定目标版本: --to v1.xx.y"
    return "$SK_USAGE"
  fi
  if [ "$(k8s_distro)" = "k3s" ]; then
    log_error "k3s 环境没有 kubeadm，upgrade apply 不适用；k3s 升级步骤："
    log_error "  1) systemctl stop k3s（控制面逐台）"
    log_error "  2) install -m755 k3s /usr/local/bin/k3s（离线包里的目标版本二进制）"
    log_error "  3) systemctl start k3s，kubectl get nodes 确认 Ready 后再下一台"
    log_error "  详细计划见: k8stoolbox upgrade plan --to $__to"
    return "$SK_PRECOND"
  fi
  if ! os_has_cmd kubeadm; then
    log_error "本机没有 kubeadm（升级只在控制面节点执行）"
    return "$SK_PRECOND"
  fi
  if [ -z "$__yes" ]; then
    if ! confirm "确认执行 kubeadm upgrade apply ${__to}？"; then
      log_warn "已取消"
      return 0
    fi
    # 第二道：危险操作必须输入命令名
    if ! k8s_confirm_danger "upgrade apply --to $__to" high; then
      log_warn "已取消"
      return 0
    fi
  fi

  log_info "kubeadm upgrade plan"
  run --no-die kubeadm upgrade plan || true

  log_info "kubeadm upgrade apply $__to"
  if ! run --no-die kubeadm upgrade apply "$__to" --yes; then
    log_error "kubeadm upgrade apply 失败"
    return "$SK_ERR"
  fi
  log_ok "控制面已升级到 $__to"
  log_info "记得逐台替换 kubelet/kubectl 二进制并重启 kubelet"
  return 0
}

# upgrade_status —— 升级后各组件版本对齐情况
upgrade_status() {
  local __server="" __l=""
  __server=$(k8s_kubectl version -o yaml 2>/dev/null | awk '/serverVersion:/{f=1} f&&/gitVersion:/{print $2; exit}' | tr -d '"')
  printf 'server=%s\n' "${__server:-unknown}"
  printf '%-40s %-20s %s\n' "NODE" "KUBELET" "STATUS"
  while IFS= read -r __l || [ -n "$__l" ]; do
    [ -z "$__l" ] && continue
    printf '%s\n' "$__l"
  done < <(k8s_kubectl get nodes -o custom-columns='NODE:.metadata.name,KUBELET:.status.nodeInfo.kubeletVersion,STATUS:.status.conditions[-1].type' --no-headers 2>/dev/null)
  return 0
}

k8tb_cmd upgrade "集群升级（precheck/plan/backup/apply/status）" "upgrade [precheck|plan|backup|apply|status] [--to VER]" \
  --group "升级与部署" --requires "kubectl" --risk high

help_upgrade() {
  cat <<'EOF'
k8stoolbox upgrade — 集群升级

用法:
  k8stoolbox upgrade <动作> [选项]

动作:
  precheck     只读检查能不能升（节点/Pod/PDB/证书/etcd）
  plan         打印离线升级步骤
  backup       升级前自动备份（等价于 backup all）
  apply        执行 kubeadm upgrade apply（需 --to，仅控制面）
  status       各节点 kubelet 版本对齐情况

选项:
  --to VER             目标版本（如 v1.30.0）
  -d, --dir DIR        备份目录
  -y, --yes            跳过确认

示例:
  k8stoolbox upgrade precheck               # 先检查
  k8stoolbox upgrade backup                 # 备份
  k8stoolbox upgrade plan --to v1.30.0      # 看步骤
  k8stoolbox upgrade apply --to v1.30.0     # 执行

退出码: 0=可升级  1=有阻塞项  3=缺 kubeadm
EOF
}

# _k8s_upgrade_precheck_json —— 机器可读升级前置检查
_k8s_upgrade_precheck_json() {
  local __reachable=0 __ver="" __nodes=0 __not_ready=0 __pods_bad=0 __pdb=0

  if ! k8s_cluster_reachable 2>/dev/null; then
    printf '{"reachable":false,"error":"cluster unreachable"}\n'
    return "$SK_PRECOND"
  fi
  __reachable=1

  __ver=$(k8s_kubectl version -o yaml 2>/dev/null | awk '/serverVersion:/{f=1} f&&/gitVersion:/{print $2; exit}' | tr -d '"')
  __nodes=$(k8s_kubectl get nodes --no-headers 2>/dev/null | k8s_count_lines)
  __not_ready=$(k8s_kubectl get nodes --no-headers 2>/dev/null | awk '$2 != "Ready" {n++} END {print n+0}')
  __pods_bad=$(k8s_kubectl get pods --all-namespaces --no-headers 2>/dev/null \
    | awk '$4 != "Running" && $4 != "Completed" {n++} END {print n+0}')
  __pdb=$(k8s_kubectl get pdb --all-namespaces --no-headers 2>/dev/null | k8s_count_lines)

  local __ready=1
  [ "$__not_ready" -gt 0 ] && __ready=0

  printf '{"reachable":%s,"server_version":"%s","nodes":%s,"not_ready_nodes":%s,"bad_pods":%s,"pdb_count":%s,"upgrade_ready":%s}\n' \
    "$__reachable" "$(k8s_json_escape "${__ver:-unknown}")" \
    "$__nodes" "$__not_ready" "$__pods_bad" "$__pdb" "$__ready"

  if [ "$__ready" -eq 0 ]; then return "$SK_ERR"; fi
  return 0
}
