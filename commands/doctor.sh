#!/usr/bin/env bash
#
# doctor 子命令：工具链与工程自检。不连集群也能跑。

cmd_doctor() {
  local __ok=0 __warn=0 __fail=0
  cli_opt_init
  cli_opts "$@" || return $?

  log_section "环境自检"

  # Bash 版本
  if require_bash 3 2 >/dev/null 2>&1; then
    printf '[ OK ] bash %s\n' "${BASH_VERSION:-unknown}"
    __ok=$((__ok + 1))
  else
    printf '[FAIL] bash %s 太老，需要 3.2+\n' "${BASH_VERSION:-unknown}"
    __fail=$((__fail + 1))
  fi

  # 核心工具
  local __t="" __need="" __opt=""
  __need="kubectl tar"
  __opt="etcdctl kubeadm kubelet crictl docker openssl jq shellcheck"
  for __t in $__need; do
    if os_has_cmd "$__t"; then
      printf '[ OK ] %s: %s\n' "$__t" "$(command -v "$__t")"
      __ok=$((__ok + 1))
    else
      printf '[FAIL] %s: 未安装（必需）\n' "$__t"
      __fail=$((__fail + 1))
    fi
  done
  for __t in $__opt; do
    if os_has_cmd "$__t"; then
      printf '[ OK ] %s: %s\n' "$__t" "$(command -v "$__t")"
      __ok=$((__ok + 1))
    else
      printf '[SKIP] %s: 未安装（可选，相关功能会跳过）\n' "$__t"
      __warn=$((__warn + 1))
    fi
  done

  # 工程自带库
  if [ -r "$APP_ROOT/vendor/shellkit/lib/bootstrap.sh" ]; then
    printf '[ OK ] vendor/shellkit: %s\n' "$(tr -d '[:space:]' <"$APP_ROOT/vendor/shellkit/VERSION" 2>/dev/null || echo '?')"
    __ok=$((__ok + 1))
  else
    printf '[FAIL] vendor/shellkit 缺失（离线不可用）\n'
    __fail=$((__fail + 1))
  fi

  # 基础层与注册表
  if [ "${K8TB_API_VERSION:-0}" -ge 1 ] 2>/dev/null; then
    printf '[ OK ] 基础层 API v%s，已注册命令 %s 个\n' "$K8TB_API_VERSION" "${#K8TB_REG_NAME[@]}"
    __ok=$((__ok + 1))
  else
    printf '[FAIL] 基础层未加载（lib/bootstrap.sh）\n'
    __fail=$((__fail + 1))
  fi

  local __ext=0 __i=0
  while [ "$__i" -lt "${#K8TB_REG_NAME[@]}" ]; do
    case "${K8TB_REG_ORIGIN[$__i]}" in
      ext:*) __ext=$((__ext + 1)) ;;
    esac
    __i=$((__i + 1))
  done
  printf '[ OK ] 扩展: %s 个命令来自扩展\n' "$__ext"

  # 命令依赖体检
  local __miss=0
  for __t in $(k8tb_cmd_list); do
    if ! k8tb_cmd_ready "$__t" 2>/dev/null; then
      __miss=$((__miss + 1))
      printf '[WARN] %s 依赖不齐（k8stoolbox extend doc / api 看 --requires）\n' "$__t"
    fi
  done
  if [ "$__miss" -eq 0 ]; then
    printf '[ OK ] 全部命令依赖满足\n'
  fi

  # 配置文件
  if [ -f "$APP_CONF" ]; then
    printf '[ OK ] 配置文件: %s\n' "$APP_CONF"
  else
    printf '[SKIP] 配置文件不存在（用默认值）: %s\n' "$APP_CONF"
    printf '       可从 %s 复制\n' "$APP_ROOT/config.example"
    __warn=$((__warn + 1))
  fi

  # 目录可写
  local __d=""
  for __d in "$(k8s_conf BACKUP_DIR /var/backups/k8stoolbox)" "$(k8s_conf COLLECT_DIR /var/tmp/k8stoolbox)"; do
    if mkdir -p "$__d" 2>/dev/null && [ -w "$__d" ]; then
      printf '[ OK ] 可写: %s\n' "$__d"
      __ok=$((__ok + 1))
    else
      printf '[WARN] 不可写: %s（备份/收集会失败，改 config 或用 -o 指定目录）\n' "$__d"
      __warn=$((__warn + 1))
    fi
  done

  # 集群可达性（只提示，不算失败）
  if os_has_cmd kubectl; then
    if k8s_cluster_reachable 2>/dev/null; then
      printf '[ OK ] 集群可达（context=%s）\n' "$(k8s_conf K8S_CONTEXT '<current>')"
    else
      printf '[SKIP] 集群不可达（离线或未配置 kubeconfig；备份/巡检类命令会受影响）\n'
      __warn=$((__warn + 1))
    fi
  fi

  printf '%s\n' "----- 自检汇总: ok=${__ok} warn=${__warn} fail=${__fail} -----"
  if [ "$__fail" -gt 0 ]; then
    return "$SK_ERR"
  fi
  return 0
}

k8tb_cmd doctor "工具链与工程自检" "doctor" \
  --group "收集与工具" --risk low
