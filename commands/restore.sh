#!/usr/bin/env bash
#
# restore 子命令：从 backup 产物恢复。动作：etcd | resources | config
# 恢复是高危操作：默认要求 --yes 或交互确认；etcd 恢复默认只演练并给出命令。

cmd_restore() {
  local __dir="" __action="" __yes="" __apply=""
  local __rc=0

  cli_opt_init
  cli_opt __dir --dir -d 1
  cli_opt __yes --yes -y
  cli_opt __apply --apply -a
  cli_opts "$@" || return $?

  app_conf_load || return $?

  __action=${SK_OPTS_LEFT[0]:-}
  if [ -z "$__dir" ]; then
    __dir=${SK_OPTS_LEFT[1]:-}
  fi

  case "$__action" in
    etcd | resources | config) ;;
    *)
      log_error "用法: k8stoolbox restore <etcd|resources|config> --dir <备份目录> [--apply]"
      return "$SK_USAGE"
      ;;
  esac

  if [ -z "$__dir" ] || [ ! -d "$__dir" ]; then
    log_error "备份目录无效: ${__dir:-（未提供）}"
    return "$SK_PRECOND"
  fi

  if [ -z "$__yes" ]; then
    if ! confirm "确认从 $__dir 恢复 ${__action}？这会改动集群状态"; then
      log_warn "已取消"
      return 0
    fi
  fi

  # --apply 真正执行时，加一道危险确认（除非已传 --yes）
  if [ -n "$__apply" ] && [ -z "$__yes" ]; then
    if ! k8s_confirm_danger "restore $__action --apply" high; then
      log_warn "已取消"
      return 0
    fi
  fi

  case "$__action" in
    etcd)
      restore_do_etcd "$__dir" "$__apply" || __rc=$?
      ;;
    resources)
      restore_do_resources "$__dir" "$__apply" || __rc=$?
      ;;
    config)
      restore_do_config "$__dir" || __rc=$?
      ;;
  esac
  return "$__rc"
}

# restore_do_etcd DIR APPLY —— etcd 快照恢复
# 快照恢复要求先停 kube-apiserver，且必须在控制面节点执行。
# 默认只输出可复制的命令序列；--apply 才真正动手。
restore_do_etcd() {
  local __dir=${1:-} __apply=${2:-} __snap="" __data="" __ep="" __cacert="" __cert="" __key=""
  __snap="$__dir/etcd.snapshot"
  __data=$(k8s_conf ETCD_RESTORE_DIR "/var/lib/etcd-restore")

  if [ ! -f "$__snap" ]; then
    log_error "快照不存在: $__snap"
    return "$SK_PRECOND"
  fi
  if ! os_has_cmd etcdctl; then
    log_error "缺少 etcdctl"
    return "$SK_PRECOND"
  fi

  __ep=$(k8s_conf ETCD_ENDPOINTS "https://127.0.0.1:2379")
  __cacert=$(k8s_conf_dd ETCD_CACERT "/var/lib/rancher/k3s/server/tls/etcd/ca.crt" "/etc/kubernetes/pki/etcd/ca.crt")
  __cert=$(k8s_conf_dd ETCD_CERT "/var/lib/rancher/k3s/server/tls/etcd/server.crt" "/etc/kubernetes/pki/etcd/server.crt")
  __key=$(k8s_conf_dd ETCD_KEY "/var/lib/rancher/k3s/server/tls/etcd/server.key" "/etc/kubernetes/pki/etcd/server.key")

  log_info "快照: $__snap"
  log_info "恢复目标数据目录: $__data"

  if [ -z "$__apply" ]; then
    log_warn "演练模式（加 --apply 才执行）。恢复 etcd 需要按顺序："
    if [ "$(k8s_distro)" = "k3s" ]; then
      printf '%s\n' \
        "# 1) 停掉 k3s（k3s 内嵌 etcd，数据目录 /var/lib/rancher/k3s/server/db/etcd）" \
        "systemctl stop k3s" \
        "# 2) 校验并恢复快照到新目录" \
        "etcdctl snapshot status $__snap" \
        "etcdctl snapshot restore $__snap --data-dir=$__data \\" \
        "  --endpoints=$__ep --cacert=$__cacert --cert=$__cert --key=$__key" \
        "# 3) 换数据目录：备份旧 etcd 数据后把 restore 目录移过去" \
        "mv /var/lib/rancher/k3s/server/db/etcd /var/lib/rancher/k3s/server/db/etcd.bak.\$(date +%Y%m%d%H%M%S) && mv $__data /var/lib/rancher/k3s/server/db/etcd" \
        "# 4) 重启 k3s 让控制面回来" \
        "systemctl start k3s"
    else
      printf '%s\n' \
        "# 1) 停掉控制面（以 kubeadm 静态 Pod 为例）" \
        "crictl stop \$(crictl ps -q --label io.kubernetes.pod.name=kube-apiserver-\$(hostname)) 2>/dev/null || true" \
        "# 2) 校验并恢复快照到新目录" \
        "etcdctl snapshot status $__snap" \
        "etcdctl snapshot restore $__snap --data-dir=$__data \\" \
        "  --endpoints=$__ep --cacert=$__cacert --cert=$__cert --key=$__key" \
        "# 3) 换数据目录：备份旧 /var/lib/etcd 后把 restore 目录移过去" \
        "mv /var/lib/etcd /var/lib/etcd.bak.\$(date +%Y%m%d%H%M%S) && mv $__data /var/lib/etcd" \
        "# 4) 重启 kubelet 让静态 Pod 回来" \
        "systemctl restart kubelet"
    fi
    return 0
  fi

  if ! run --no-die etcdctl snapshot status "$__snap"; then
    log_error "快照状态异常，终止恢复"
    return "$SK_VERIFY"
  fi

  fs_ensure_dir "$__data" 700 || return "$SK_ERR"
  if ! run --no-die etcdctl snapshot restore "$__snap" \
    --data-dir="$__data" \
    --endpoints="$__ep" --cacert="$__cacert" --cert="$__cert" --key="$__key"; then
    log_error "etcd snapshot restore 失败"
    return "$SK_ERR"
  fi
  log_ok "快照已恢复到 $__data"
  log_warn "请自行停控制面、切换 /var/lib/etcd 并重启 kubelet（命令见演练模式输出）"
  return 0
}

# restore_do_resources DIR APPLY —— apply 备份里的资源 YAML
restore_do_resources() {
  local __dir=${1:-} __apply=${2:-} __f="" __found=0
  if ! k8s_cluster_reachable; then
    return "$SK_PRECOND"
  fi

  for __f in "$__dir"/resources-*.yaml; do
    [ -f "$__f" ] || continue
    __found=1
    if [ -z "$__apply" ]; then
      log_info "演练: kubectl apply -f $__f"
    else
      log_info "apply $__f"
      if ! run --no-die k8s_kubectl apply -f "$__f"; then
        log_error "apply 失败: $__f"
        return "$SK_ERR"
      fi
    fi
  done

  if [ "$__found" -eq 0 ]; then
    log_error "目录里没有 resources-*.yaml"
    return "$SK_PRECOND"
  fi
  if [ -z "$__apply" ]; then
    log_warn "演练模式结束，加 --apply 真正执行"
  else
    log_ok "资源已 apply"
  fi
  return 0
}

# restore_do_config DIR —— 把 kubeconfig / kubeadm 配置还原回原路径（先备份现文件）
restore_do_config() {
  local __dir=${1:-} __kc="" __kadm=""
  __kc=$(k8s_conf KUBECONFIG "")
  if [ -z "$__kc" ]; then
    __kc="${HOME}/.kube/config"
  fi
  __kadm=$(k8s_conf KUBEADM_CONF "/etc/kubernetes/kubeadm-config.yaml")

  if [ -f "$__dir/kubeconfig" ]; then
    fs_backup "$__kc" 5 || true
    fs_atomic_copy "$__dir/kubeconfig" "$__kc" || return "$SK_ERR"
    chmod 600 "$__kc" 2>/dev/null || true
    log_ok "已还原 kubeconfig -> $__kc"
  else
    log_warn "备份里没有 kubeconfig"
  fi

  if [ -f "$__dir/kubeadm-config.yaml" ]; then
    fs_backup "$__kadm" 5 || true
    fs_atomic_copy "$__dir/kubeadm-config.yaml" "$__kadm" || return "$SK_ERR"
    log_ok "已还原 kubeadm 配置 -> $__kadm"
  fi

  if [ -f "$__dir/pki.tar.gz" ]; then
    log_warn "PKI 包需手动解压到 /etc/kubernetes（含私钥，不自动覆盖）:"
    printf '%s\n' "  tar -xzf $__dir/pki.tar.gz -C /etc/kubernetes --keep-newer-files"
  fi
  return 0
}

k8tb_cmd restore "从备份恢复（etcd/resources/config）" "restore <etcd|resources|config> --dir DIR [--apply]" \
  --group "备份与恢复" --requires "kubectl" --risk high

help_restore() {
  cat <<'EOF'
k8stoolbox restore — 从备份恢复

用法:
  k8stoolbox restore <动作> --dir <备份目录> [选项]

动作:
  etcd        恢复 etcd 快照（默认演练，--apply 才执行）
  resources   apply 备份的资源 YAML（默认演练）
  config      还原 kubeconfig / kubeadm 配置

选项:
  -d, --dir DIR          备份目录（必填）
  -a, --apply            真正执行（默认只演练）
  -y, --yes              跳过确认

示例:
  k8stoolbox restore etcd --dir /var/backups/xxx        # 演练
  k8stoolbox restore resources --dir /tmp/bak --apply   # 执行
  k8stoolbox restore config --dir /tmp/bak              # 还原配置

退出码: 0=成功  2=用法错  3=目录不存在  5=校验失败
EOF
}
