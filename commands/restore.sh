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
    etcd | resources | config | full | preflight) ;;
    *)
      log_error "用法: k8stoolbox restore <etcd|resources|config> --dir <备份目录> [--apply]"
      return "$SK_USAGE"
      ;;
  esac

  if [ -z "$__dir" ] || [ ! -d "$__dir" ]; then
    log_error "备份目录无效: ${__dir:-（未提供）}"
    return "$SK_PRECOND"
  fi

  # preflight 是只读检查，不需要确认
  if [ "$__action" = "preflight" ]; then
    restore_preflight "$__dir" || return $?
    return 0
  fi

  # etcd/resources 不带 --apply 是只读演练：先打印计划，不应要求确认
  # （否则非交互下默认 n 直接「已取消」，演练计划永远看不到）。
  local __dry=0
  case "$__action" in
    etcd | resources)
      [ -z "$__apply" ] && __dry=1
      ;;
  esac
  if [ "$__dry" != "1" ] && [ -z "$__yes" ]; then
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
    preflight)
      restore_preflight "$__dir" || __rc=$?
      return "$__rc"
      ;;
    etcd)
      restore_do_etcd "$__dir" "$__apply" || __rc=$?
      ;;
    resources)
      restore_do_resources "$__dir" "$__apply" || __rc=$?
      ;;
    config)
      restore_do_config "$__dir" || __rc=$?
      ;;
    full)
      # 先预检，再按顺序恢复
      restore_preflight "$__dir" || {
        log_error "预检未通过，拒绝全量恢复"
        return "$SK_PRECOND"
      }
      restore_do_config "$__dir" || __rc=$?
      restore_do_resources "$__dir" "$__apply" || __rc=$?
      if [ "$__rc" -eq 0 ]; then
        log_ok "全量恢复完成（etcd 快照需单独在控制面执行）"
      fi
      ;;
  esac
  return "$__rc"
}

# restore_do_etcd DIR APPLY —— etcd 快照恢复（委托 etcd 工具箱）
# 快照恢复要求先停控制面、必须在控制面节点执行；停服务/切换数据目录等
# kubeadm/k3s 编排留在 k8s，etcd 工具箱只负责恢复到指定 data-dir。
# 默认只输出可复制的命令序列；--apply 才真正动手。
restore_do_etcd() {
  local __dir=${1:-} __apply=${2:-} __snap="" __data=""
  __snap="$__dir/etcd.snapshot"
  __data=$(k8s_conf ETCD_RESTORE_DIR "/var/lib/etcd-restore")

  if [ ! -f "$__snap" ]; then
    log_error "快照不存在: $__snap"
    return "$SK_PRECOND"
  fi

  k8s_etcd_settings

  log_info "快照: $__snap"
  log_info "恢复目标数据目录: $__data"

  if [ -z "$__apply" ]; then
    log_warn "演练模式（加 --apply 才执行）。恢复 etcd 需要按顺序："
    if [ "$(k8s_distro)" = "k3s" ]; then
      printf '%s\n' \
        "# 1) 停掉 k3s（k3s 内嵌 etcd，数据目录 /var/lib/rancher/k3s/server/db/etcd）" \
        "systemctl stop k3s" \
        "# 2) 校验并恢复快照到新目录（etcd 工具箱）" \
        "etcdtoolbox snapshot status $__snap" \
        "etcdtoolbox snapshot restore $__snap --data-dir $__data \\" \
        "  --endpoints $K8S_ETCD_ENDPOINTS --cacert $K8S_ETCD_CACERT --cert $K8S_ETCD_CERT --key $K8S_ETCD_KEY --apply" \
        "# 3) 换数据目录：备份旧 etcd 数据后把 restore 目录移过去" \
        "mv /var/lib/rancher/k3s/server/db/etcd /var/lib/rancher/k3s/server/db/etcd.bak.\$(date +%Y%m%d%H%M%S) && mv $__data /var/lib/rancher/k3s/server/db/etcd" \
        "# 4) 重启 k3s 让控制面回来" \
        "systemctl start k3s"
    else
      printf '%s\n' \
        "# 1) 停掉控制面（以 kubeadm 静态 Pod 为例）" \
        "crictl stop \$(crictl ps -q --label io.kubernetes.pod.name=kube-apiserver-\$(hostname)) 2>/dev/null || true" \
        "# 2) 校验并恢复快照到新目录（etcd 工具箱）" \
        "etcdtoolbox snapshot status $__snap" \
        "etcdtoolbox snapshot restore $__snap --data-dir $__data \\" \
        "  --endpoints $K8S_ETCD_ENDPOINTS --cacert $K8S_ETCD_CACERT --cert $K8S_ETCD_CERT --key $K8S_ETCD_KEY --apply" \
        "# 3) 换数据目录：备份旧 /var/lib/etcd 后把 restore 目录移过去" \
        "mv /var/lib/etcd /var/lib/etcd.bak.\$(date +%Y%m%d%H%M%S) && mv $__data /var/lib/etcd" \
        "# 4) 重启 kubelet 让静态 Pod 回来" \
        "systemctl restart kubelet"
    fi
    return 0
  fi

  if ! k8s_etcd_toolbox_load; then
    log_error "未安装 etcd 工具箱，无法恢复 etcd 快照（安装 etcdtoolbox 后重试）"
    return "$SK_PRECOND"
  fi
  if ! etcd_client_available; then
    log_error "缺少 etcdctl"
    return "$SK_PRECOND"
  fi

  if ! etcd_snapshot_verify "$__snap"; then
    log_error "快照状态异常，终止恢复"
    return "$SK_VERIFY"
  fi

  fs_ensure_dir "$__data" 700 || return "$SK_ERR"
  if ! etcd_snapshot_restore "$__snap" "$__data" \
    --endpoints "$K8S_ETCD_ENDPOINTS" \
    --cacert "$K8S_ETCD_CACERT" \
    --cert "$K8S_ETCD_CERT" \
    --key "$K8S_ETCD_KEY"; then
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

k8tb_cmd restore "从备份恢复（etcd/resources/config/full/preflight）" "restore <etcd|resources|config|full|preflight> --dir DIR [--apply]" \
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
  full        全量恢复（config + resources，自动先预检）
  preflight   恢复前安全检查（SHA256/YAML/年龄/集群可达）

选项:
  -d, --dir DIR          备份目录（必填）
  -a, --apply            真正执行（默认只演练）
  -y, --yes              跳过确认

示例:
  k8stoolbox restore preflight --dir /var/backups/xxx   # 先检查
  k8stoolbox restore full --dir /var/backups/xxx        # 全量恢复
  k8stoolbox restore etcd --dir /var/backups/xxx        # 演练
  k8stoolbox restore resources --dir /tmp/bak --apply   # 执行

退出码: 0=成功  2=用法错  3=目录不存在/预检失败  5=校验失败
EOF
}

# restore_preflight DIR —— 恢复前安全检查
restore_preflight() {
  local __dir=${1:-} __sum="" __rc=0

  if [ -z "$__dir" ] || [ ! -d "$__dir" ]; then
    log_error "备份目录无效: ${__dir:-（未提供）}"
    return "$SK_PRECOND"
  fi

  k8s_check_begin "恢复前检查"

  # 1. 备份目录存在且有内容
  local __file_count=0
  __file_count=$(ls -1 "$__dir" 2>/dev/null | wc -l | tr -d ' ')
  if [ "$__file_count" -gt 0 ]; then
    k8s_check_ok "备份目录有 $__file_count 个文件"
  else
    k8s_check_fail "备份目录为空"
    k8s_check_end
    return "$SK_ERR"
  fi

  # 2. SHA256 校验
  __sum="$__dir/SHA256SUMS"
  if [ -f "$__sum" ] && [ -s "$__sum" ]; then
    if os_has_cmd sha256sum; then
      (cd "$__dir" && sha256sum -c SHA256SUMS >/dev/null 2>&1) && k8s_check_ok "SHA256 校验通过" || k8s_check_fail "SHA256 校验失败（文件可能损坏）"
    elif os_has_cmd shasum; then
      (cd "$__dir" && shasum -a 256 -c SHA256SUMS >/dev/null 2>&1) && k8s_check_ok "SHA256 校验通过" || k8s_check_fail "SHA256 校验失败（文件可能损坏）"
    else
      k8s_check_skip "SHA256 校验: 无 sha256sum/shasum"
    fi
  else
    k8s_check_warn "无 SHA256SUMS（旧备份或非标准格式）"
  fi

  # 3. YAML 资源可解析
  local __yaml=""
  __yaml=$(ls "$__dir"/resources-*.yaml 2>/dev/null | head -1)
  if [ -n "$__yaml" ]; then
    if k8s_yaml_check "$__yaml"; then
      local __docs=""
      __docs=$(k8s_yaml_count "$__yaml")
      k8s_check_ok "YAML 可解析（${__docs} 个文档）"
    else
      k8s_check_fail "YAML 语法错误（恢复会失败）"
    fi
  else
    k8s_check_warn "备份里没有 resources YAML（仅能恢复配置）"
  fi

  # 4. kubeconfig
  if [ -f "$__dir/kubeconfig" ]; then
    k8s_check_ok "有 kubeconfig"
  else
    k8s_check_warn "无 kubeconfig（集群配置不会恢复）"
  fi

  # 5. etcd 快照
  if [ -f "$__dir/etcd.snapshot" ]; then
    k8s_check_ok "有 etcd 快照（需在控制面单独恢复）"
  else
    k8s_check_skip "etcd 快照: 不在此备份中"
  fi

  # 6. 集群可达性（resources 恢复需要）
  if k8s_cluster_reachable 2>/dev/null; then
    k8s_check_ok "集群可达"
  else
    k8s_check_warn "集群不可达（resources 恢复会失败，config 恢复不受影响）"
  fi

  # 7. 备份年龄
  local __mtime="" __age_days=0
  __mtime=$(k8s_file_mtime "$__dir" 2>/dev/null || echo 0)
  if [ "$__mtime" -gt 0 ]; then
    __age_days=$(( ($(date +%s) - __mtime) / 86400 ))
    if [ "$__age_days" -gt 30 ]; then
      k8s_check_warn "备份已有 ${__age_days} 天（较旧，恢复前确认数据是否还适用）"
    elif [ "$__age_days" -gt 7 ]; then
      k8s_check_warn "备份已有 ${__age_days} 天"
    else
      k8s_check_ok "备份较新（${__age_days} 天内）"
    fi
  fi

  k8s_check_end
}
