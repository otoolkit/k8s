#!/usr/bin/env bash
#
# collect 子命令：把一次运维现场打成一个可搬运的包。
# 动作：bundle（默认）| list
# 包里固定放：健康巡检、日志、空间、备份索引、环境信息。离线可传。

cmd_collect() {
  local __action="" __outdir="" __keep="" __rc=0

  cli_opt_init
  cli_opt __outdir --output-dir -o 1
  cli_opt __keep --keep "" 1
  cli_opts "$@" || return $?

  app_conf_load || return $?

  __action=${SK_OPTS_LEFT[0]:-bundle}

  case "$__action" in
    bundle)
      collect_bundle "$__outdir" || __rc=$?
      ;;
    list)
      collect_list "$__outdir" || __rc=$?
      ;;
    *)
      log_error "未知动作: ${__action}（可用: bundle|list）"
      return "$SK_USAGE"
      ;;
  esac
  return "$__rc"
}

# collect_bundle OUTDIR —— 打包
collect_bundle() {
  local __outdir=${1:-} __root="" __parent="" __stage="" __tar="" __keep=7
  __keep=$(k8s_conf COLLECT_KEEP "7")

  k8s_collect_root __root
  if [ -n "$__outdir" ]; then
    __parent="$__outdir"
  else
    __parent="$__root"
  fi
  __stage="$__parent/bundle-src-$(k8s_ts)"
  __tar="$__parent/bundle-$(k8s_ts).tar.gz"
  fs_ensure_dir "$__stage" 700 || return "$SK_ERR"
  # 打包失败时清理暂存目录，不留半成品
  trap_push "rm -rf '$__stage'"

  log_info "开始打包现场: $__stage"

  # 1. 环境信息
  {
    printf '# k8stoolbox bundle\n'
    printf 'created=%s\n' "$(date '+%F %T')"
    printf 'host=%s\n' "$(hostname 2>/dev/null || echo unknown)"
    printf 'os=%s\n' "$(uname -sr 2>/dev/null || echo unknown)"
    printf 'toolbox=%s\n' "$(cat "$APP_ROOT/VERSION" 2>/dev/null || echo dev)"
    printf '\n# tool versions\n'
    for __t in kubectl kubeadm kubelet etcdctl crictl docker; do
      if os_has_cmd "$__t"; then
        printf '%s: %s\n' "$__t" "$(k8s_tool_version "$__t")"
      else
        printf '%s: (absent)\n' "$__t"
      fi
    done
    printf '\n# config\n'
    printf 'K8S_CONTEXT=%s\n' "$(k8s_conf K8S_CONTEXT "")"
    printf 'K8S_NAMESPACE=%s\n' "$(k8s_conf K8S_NAMESPACE "")"
    printf 'BACKUP_DIR=%s\n' "$(k8s_conf BACKUP_DIR "/var/backups/k8stoolbox")"
  } >"$__stage/environment.txt"

  # 2. 健康巡检
  log_info "跑健康巡检并归档"
  cmd_health all >"$__stage/health.txt" 2>"$__stage/health.log" || true

  # 3. 日志收集
  log_info "收集日志"
  cmd_logs collect -o "$__stage/logs" >/dev/null 2>&1 || true

  # 4. 空间
  log_info "收集空间用量"
  cmd_space report -o "$__stage/space" >/dev/null 2>&1 || true

  # 5. 备份索引（不复制备份本体，只留索引）
  local __broot=""
  k8s_backup_root __broot
  if [ -d "$__broot" ]; then
    ls -la "$__broot" >"$__stage/backup-index.txt" 2>&1 || true
    du -sh "$__broot"/* >"$__stage/backup-sizes.txt" 2>&1 || true
  fi

  # 6. 压成一个 tar.gz
  if run --no-die tar -czf "$__tar" -C "$(dirname "$__stage")" "$(basename "$__stage")"; then
    log_ok "打包完成: $__tar"
    log_info "包大小: $(du -sh "$__tar" 2>/dev/null | awk '{print $1}')"
    # 超量清理
    collect_prune "$__parent" "$__keep"
    printf '%s\n' "$__tar"
    return 0
  fi
  log_error "打包失败，材料留在 $__stage"
  return "$SK_ERR"
}

# collect_prune ROOT KEEP —— 只保留最新 KEEP 个 bundle
collect_prune() {
  local __root=${1:-} __keep=${2:-7} __f="" __n=0 __total=0
  local __list=""
  __list=$(ls -1 "$__root"/bundle-*.tar.gz 2>/dev/null | sort || true)
  while IFS= read -r __f || [ -n "$__f" ]; do
    [ -z "$__f" ] && continue
    __total=$((__total + 1))
  done <<<"$__list"

  if [ "$__total" -le "$__keep" ]; then
    return 0
  fi

  local __drop=$((__total - __keep)) __i=0
  while IFS= read -r __f || [ -n "$__f" ]; do
    [ -z "$__f" ] && continue
    __i=$((__i + 1))
    if [ "$__i" -le "$__drop" ]; then
      log_info "清理旧 bundle: $__f"
      rm -f "$__f" || true
    fi
  done <<<"$__list"
  return 0
}

# collect_list —— 列出现有 bundle
collect_list() {
  local __outdir=${1:-} __root="" __f="" __n=0
  k8s_collect_root __root
  if [ -n "$__outdir" ]; then
    __root="$__outdir"
  fi
  printf '%s\n' "# collect dir: $__root"
  printf '%-40s %10s %s\n' "BUNDLE" "SIZE" "MODIFIED"
  for __f in "$__root"/bundle-*.tar.gz; do
    [ -f "$__f" ] || continue
    __n=$((__n + 1))
    printf '%-40s %10s %s\n' \
      "$(basename "$__f")" \
      "$(du -sh "$__f" 2>/dev/null | awk '{print $1}')" \
      "$(date -r "$__f" '+%F %T' 2>/dev/null || stat -c '%y' "$__f" 2>/dev/null | cut -d. -f1)"
  done
  printf 'total=%s\n' "$__n"
  return 0
}

k8tb_cmd collect "打包运维现场（巡检+日志+空间+备份索引）" "collect [bundle|list] [-o DIR]" \
  --group "收集与工具" --requires "kubectl,tar" --risk low

help_collect() {
  cat <<'EOF'
k8stoolbox collect — 打包运维现场

用法:
  k8stoolbox collect [动作] [选项]

动作:
  bundle      打包（巡检+日志+空间+环境+备份索引）→ tar.gz
  list        列出现有 bundle

选项:
  -o, --output-dir DIR     输出目录（默认 COLLECT_DIR）

示例:
  k8stoolbox collect bundle -o /tmp/incident
  k8stoolbox collect list

退出码: 0=成功
EOF
}
