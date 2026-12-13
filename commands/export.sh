#!/usr/bin/env bash
#
# export 子命令 —— 轻量集群状态导出（适合 git 版本管理）。
#
# 与 backup 的区别：
#   backup  → 全量快照（含 etcd/PKI/日志），用于灾难恢复
#   export  → 纯 YAML 清单，用于 diff/版本管理/评审

cmd_export() {
  local __outdir="" __ns="" __format="" __rc=0

  cli_opt_init
  cli_opt __outdir --output-dir -o 1
  cli_opt __ns --namespace -n 1
  cli_opt __format --format "" 1
  cli_opts "$@" || return $?

  app_conf_load || return $?

  if [ -z "$__format" ]; then
    __format=$(k8s_conf EXPORT_FORMAT "yaml")
  fi

  if ! k8s_need_tools kubectl; then
    return "$SK_PRECOND"
  fi
  if ! k8s_cluster_reachable; then
    return "$SK_PRECOND"
  fi

  if [ -z "$__outdir" ]; then
    k8s_collect_root __outdir
    __outdir="$__outdir/export-$(k8s_ts)"
  fi
  fs_ensure_dir "$__outdir" 700 || return "$SK_ERR"

  log_info "导出集群状态到 $__outdir"

  # 1. 核心资源
  export_resources "$__outdir" "$__ns" || __rc=$?

  # 2. 节点与集群信息
  export_cluster_info "$__outdir" || __rc=$?

  # 3. 清单
  export_manifest "$__outdir" || __rc=$?

  if [ "$__rc" -eq 0 ]; then
    log_ok "导出完成: $__outdir"
    printf '%s\n' "$__outdir"
  fi
  return "$__rc"
}

# export_resources OUTDIR [NS] —— 导出资源 YAML
export_resources() {
  local __outdir=${1:-} __ns=${2:-} __file=""
  if [ -n "$__ns" ]; then
    __file="$__outdir/resources-$__ns.yaml"
    log_info "导出命名空间 $__ns"
    run --no-die k8s_kubectl get all,pvc,configmap,secret,ingress,networkpolicy,serviceaccount,role,rolebinding \
      -n "$__ns" -o yaml >"$__file" || return "$SK_ERR"
  else
    __file="$__outdir/resources-all.yaml"
    log_info "导出全集群资源"
    run --no-die k8s_kubectl get all,pvc,configmap,secret,ingress,networkpolicy,storageclass,clusterrole,clusterrolebinding \
      --all-namespaces -o yaml >"$__file" || return "$SK_ERR"
  fi
  # 校验
  if k8s_yaml_check "$__file"; then
    local __docs=""
    __docs=$(k8s_yaml_count "$__file")
    log_ok "资源已导出（${__docs} 个文档）"
  else
    log_warn "YAML 校验未通过"
  fi
  return 0
}

# export_cluster_info OUTDIR —— 节点、版本、命名空间
export_cluster_info() {
  local __outdir=${1:-}
  k8s_kubectl get nodes -o wide >"$__outdir/nodes.txt" 2>&1 || true
  k8s_kubectl get ns >"$__outdir/namespaces.txt" 2>&1 || true
  k8s_kubectl version >"$__outdir/version.txt" 2>&1 || true
  k8s_kubectl get deploy,sts,ds -A >"$__outdir/workloads.txt" 2>&1 || true
  log_ok "集群信息已导出"
  return 0
}

# export_manifest OUTDIR —— 写清单
export_manifest() {
  local __outdir=${1:-}
  {
    printf '# K8sToolbox export\n'
    printf 'created=%s\n' "$(date '+%F %T')"
    printf 'host=%s\n' "$(hostname 2>/dev/null || echo unknown)"
    printf 'context=%s\n' "$(k8s_conf K8S_CONTEXT '<current>')"
    printf '\n# files\n'
    ls -1 "$__outdir" 2>/dev/null
  } >"$__outdir/MANIFEST.txt"
  return 0
}

# help_export —— per-command --help
help_export() {
  cat <<'EOF'
k8stoolbox export — 轻量集群状态导出（适合 git 版本管理）

与 backup 的区别:
  backup  → 全量快照（etcd/PKI/日志），用于灾难恢复
  export  → 纯 YAML 清单，用于 diff / 版本管理 / 评审

用法:
  k8stoolbox export [选项]

选项:
  -o, --output-dir DIR   输出目录（默认 COLLECT_DIR/export-<时间戳>）
  -n, --namespace NS     只导出该命名空间
  --format FORMAT        输出格式（yaml，默认）

产物:
  resources-*.yaml       资源清单（可 kubectl apply 恢复）
  nodes.txt              节点列表
  namespaces.txt         命名空间
  workloads.txt          工作负载
  version.txt            版本信息
  MANIFEST.txt           清单

示例:
  k8stoolbox export                          # 全集群
  k8stoolbox export -n prod                  # 只导 prod
  k8stoolbox export -o /tmp/snapshot         # 指定目录

退出码: 0=成功  3=集群不可达
EOF
}

k8tb_cmd export "轻量集群状态导出（YAML 清单，适合 git 管理）" "export [-n NS] [-o DIR]" \
  --group "备份与恢复" --requires "kubectl" --risk low
