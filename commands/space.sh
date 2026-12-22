#!/usr/bin/env bash
#
# space 子命令：空间占用一目了然。动作：report | analyze
# report 给节点/磁盘/PV 层面的用量；analyze 深挖集群里谁占地方。

cmd_space() {
  local __action="" __outdir="" __json=""

  cli_opt_init
  cli_opt __outdir --output-dir -o 1
  cli_opt __json --json -j
  cli_opts "$@" || return $?

  app_conf_load || return $?

  __action=${SK_OPTS_LEFT[0]:-report}

  case "$__action" in
    report | analyze) ;;
    *)
      k8s_suggest_action "${__action}" report analyze
      return "$SK_USAGE"
      ;;
  esac

  if [ -n "$__json" ] && [ "$__action" = "report" ]; then
    _k8s_space_json
    return $?
  fi

  if [ -z "$__outdir" ]; then
    k8s_collect_root __outdir
    __outdir="$__outdir/space-$(k8s_ts)"
  fi
  fs_ensure_dir "$__outdir" 700 || return "$SK_ERR"

  case "$__action" in
    report) space_report "$__outdir" || true ;;
    analyze) space_analyze "$__outdir" || true ;;
  esac

  log_ok "空间报告: $__outdir"
  printf '%s\n' "$__outdir"
  return 0
}

# space_report OUTDIR —— 本机磁盘 + 节点/PV 用量
space_report() {
  local __outdir=${1:-} __mp="" __pct="" __warn=""
  __warn=$(k8s_conf HEALTH_DISK_THRESHOLD "85")

  log_info "本机磁盘用量"
  {
    printf '# 本机磁盘 %s\n' "$(date '+%F %T')"
    df -h 2>/dev/null || true
    printf '\n# 重点目录\n'
    du -sh /var/lib /var/log /var/lib/etcd /var/lib/containerd /var/lib/docker 2>/dev/null || true
  } >"$__outdir/disk-local.txt"

  printf '%-24s %8s %s\n' "MOUNT" "USED%" "STATUS"
  for __mp in / /var /var/lib /var/log /var/lib/etcd /var/lib/containerd; do
    [ -d "$__mp" ] || continue
    __pct=$(k8s_percent_used "$__mp")
    if [ -z "$__pct" ]; then
      continue
    fi
    if [ "$__pct" -ge "$__warn" ]; then
      printf '%-24s %7s%% %s\n' "$__mp" "$__pct" "OVER(${__warn}%)"
    else
      printf '%-24s %7s%% %s\n' "$__mp" "$__pct" "ok"
    fi
  done

  if k8s_cluster_reachable; then
    log_info "集群节点与 PV 用量"
    k8s_kubectl get nodes -o custom-columns='NODE:.metadata.name,CPU:.status.capacity.cpu,MEM:.status.capacity.memory,DISK:.status.capacity.ephemeral-storage' \
      >"$__outdir/nodes-capacity.txt" 2>&1 || true
    k8s_kubectl get pv -o custom-columns='PV:.metadata.name,CAP:.spec.capacity.storage,CLAIM:.spec.claimRef.name,STATUS:.status.phase,STORAGECLASS:.spec.storageClassName' \
      >"$__outdir/pv.txt" 2>&1 || true

    if k8s_kubectl top nodes >/dev/null 2>&1; then
      k8s_kubectl top nodes >"$__outdir/nodes-usage.txt" 2>&1 || true
    else
      log_warn "metrics-server 不可用，没有实时用量"
    fi
  fi
  return 0
}

# space_analyze OUTDIR —— 谁占了空间：Pod 用量 top / 大 PVC / 镜像
space_analyze() {
  local __outdir=${1:-} __l=""
  if ! k8s_cluster_reachable; then
    return "$SK_PRECOND"
  fi

  if k8s_kubectl top pods --all-namespaces >/dev/null 2>&1; then
    log_info "Pod 用量 Top"
    k8s_kubectl top pods --all-namespaces --sort-by=cpu >"$__outdir/pods-top-cpu.txt" 2>&1 || true
    k8s_kubectl top pods --all-namespaces --sort-by=memory >"$__outdir/pods-top-mem.txt" 2>&1 || true

    printf '%s\n' "# CPU Top 10"
    head -11 "$__outdir/pods-top-cpu.txt" 2>/dev/null || true
    printf '%s\n' "# Memory Top 10"
    head -11 "$__outdir/pods-top-mem.txt" 2>/dev/null || true
  else
    log_warn "metrics-server 不可用，跳过 Pod 用量分析"
  fi

  log_info "PVC 容量占用"
  k8s_kubectl get pvc --all-namespaces -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,STATUS:.status.phase,CAP:.status.capacity.storage,STORAGECLASS:.spec.storageClassName,AGE:.metadata.creationTimestamp' \
    >"$__outdir/pvc.txt" 2>&1 || true
  cat "$__outdir/pvc.txt" 2>/dev/null || true

  # 镜像占用（本机运行时）
  if os_has_cmd crictl; then
    crictl images >"$__outdir/images.txt" 2>&1 || true
  elif os_has_cmd docker; then
    docker system df >"$__outdir/docker-df.txt" 2>&1 || true
  fi

  # etcd 大小（控制面；委托 etcd 工具箱，未安装时跳过）
  if k8s_etcd_toolbox_load && etcd_client_available; then
    k8s_etcd_settings
    if [ -f "$K8S_ETCD_CACERT" ]; then
      etcd_endpoint_status \
        --endpoints "$K8S_ETCD_ENDPOINTS" \
        --cacert "$K8S_ETCD_CACERT" \
        --cert "$K8S_ETCD_CERT" \
        --key "$K8S_ETCD_KEY" \
        >"$__outdir/etcd-status.txt" 2>&1 || true
      etcd_db_size \
        --endpoints "$K8S_ETCD_ENDPOINTS" \
        --cacert "$K8S_ETCD_CACERT" \
        --cert "$K8S_ETCD_CERT" \
        --key "$K8S_ETCD_KEY" \
        >"$__outdir/etcd-db-size.txt" 2>&1 || true
    fi
  fi
  return 0
}

k8tb_cmd space "空间用量（report/analyze）" "space [report|analyze] [-o DIR]" \
  --group "清理与空间" --requires "kubectl" --risk low

help_space() {
  cat <<'EOF'
k8stoolbox space — 空间用量

用法:
  k8stoolbox space <动作> [选项]

动作:
  report      本机磁盘 + 节点容量 + PV + metrics 用量
  analyze     谁占了空间（Pod Top / PVC / 镜像 / etcd）

选项:
  -o, --output-dir DIR     输出目录

示例:
  k8stoolbox space report
  k8stoolbox space analyze

退出码: 0=成功
EOF
}

# _k8s_space_json —— 机器可读磁盘用量
_k8s_space_json() {
  local __warn="" __mp="" __pct="" __items=""
  __warn=$(k8s_conf HEALTH_DISK_THRESHOLD "85")
  for __mp in / /var /var/lib /var/log /var/lib/etcd /var/lib/containerd; do
    [ -d "$__mp" ] || continue
    __pct=$(k8s_percent_used "$__mp")
    [ -z "$__pct" ] && continue
    [ -n "$__items" ] && __items="$__items,"
    __items="$__items{\"mount\":\"$__mp\",\"used_pct\":$__pct}"
  done
  printf '{"threshold":%s,"mounts":[%s]}\n' "$__warn" "$__items"
  return 0
}
