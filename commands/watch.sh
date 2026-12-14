#!/usr/bin/env bash
#
# watch 子命令 —— 持续监控集群健康。
# 间隔巡检，状态变化时告警，可设最大轮次。
#
# 与 health 的区别：health 是单次快照，watch 是连续观察。
# 适合挂终端实时看，或 --json-lines 输出给采集系统。

cmd_watch() {
  local __interval="" __max_rounds="" __json="" __scope=""
  local __ns="" __rc=0

  cli_opt_init
  cli_opt __interval --interval -i 1
  cli_opt __max_rounds --count -c 1
  cli_opt __json --json-lines -j
  cli_opt __ns --namespace -n 1
  cli_opts "$@" || return $?

  app_conf_load || return $?

  __scope=${SK_OPTS_LEFT[0]:-all}
  if [ -z "$__interval" ]; then
    __interval=$(k8s_conf WATCH_INTERVAL "30")
  fi
  if [ -z "$__max_rounds" ]; then
    __max_rounds=$(k8s_conf WATCH_COUNT "0")   # 0 = 无限
  fi
  if [ -n "$__ns" ]; then
    conf_set K8S_NAMESPACE "$__ns" || true
  fi

  case "$__scope" in
    all | nodes | pods | pvc | events) ;;
    *)
      k8s_suggest_action "${__scope}" all nodes pods pvc events
      return "$SK_USAGE"
      ;;
  esac

  if ! k8s_need_tools kubectl; then
    return "$SK_PRECOND"
  fi

  # 非 TTY 且没指定次数 → 拒绝（避免脚本里挂死）
  if [ ! -t 0 ] && [ "$__max_rounds" = "0" ]; then
    log_error "非交互环境请指定 --count N（避免无限循环）"
    return "$SK_PRECOND"
  fi

  local __round=0 __prev="" __cur="" __changed=0
  local __last_ok="" __last_fail=""

  log_info "开始监控（范围=$__scope 间隔=${__interval}s 次数=${__max_rounds}）"

  while :; do
    __round=$((__round + 1))
    __cur=$(_watch_snapshot "$__scope")
    __rc=$?

    # 状态变化检测
    if [ "$__round" -gt 1 ] && [ "$__cur" != "$__prev" ]; then
      __changed=$((__changed + 1))
      if [ -n "$__json" ]; then
        printf '{"round":%s,"changed":true,"rc":%s,"snapshot":%s}\n' \
          "$__round" "$__rc" "$(k8s_json_escape "$__cur")"
      else
        log_warn "状态变化（第 $__round 轮）:"
        printf '%s\n' "$__cur"
      fi
    elif [ -n "$__json" ]; then
      printf '{"round":%s,"changed":false,"rc":%s}\n' "$__round" "$__rc"
    elif [ "$__round" -eq 1 ] || [ "$__rc" -ne "$__last_fail" ]; then
      # 首轮或状态变化时打印
      if [ "$__rc" -eq 0 ]; then
        log_ok "第 $__round 轮: 健康"
      else
        log_warn "第 $__round 轮: 有故障 (rc=$__rc)"
        printf '%s\n' "$__cur"
      fi
    fi

    __last_fail=$__rc
    __prev=$__cur

    # 终止条件
    if [ "$__max_rounds" != "0" ] && [ "$__round" -ge "$__max_rounds" ]; then
      break
    fi
    sleep "$__interval"
  done

  log_info "监控结束：共 $__round 轮，状态变化 $__changed 次"
  if [ "$__last_fail" -ne 0 ]; then
    return "$SK_ERR"
  fi
  return 0
}

# _watch_snapshot SCOPE —— 跑一轮检查，输出紧凑摘要（stdout），返回 rc
_watch_snapshot() {
  local __scope=${1:-all} __tmp="" __rc=0
  __tmp=$(mktemp "${TMPDIR:-/tmp}/k8tb-watch.XXXXXX")
  trap 'rm -f "$__tmp"' RETURN

  # 在子 shell 里跑，避免污染主循环的计数器
  (
    # shellcheck disable=SC1091
    . "$APP_ROOT/lib/find_shellkit.sh" 2>/dev/null
    # shellcheck disable=SC1091
    load_shellkit "$APP_ROOT" 2>/dev/null
    . "$APP_ROOT/lib/k8s.sh" 2>/dev/null
    . "$APP_ROOT/lib/registry.sh" 2>/dev/null
    app_conf_load 2>/dev/null || true
    k8s_check_begin "watch"
    case "$__scope" in
      all)
        _watch_nodes
        _watch_pods
        ;;
      nodes) _watch_nodes ;;
      pods) _watch_pods ;;
      pvc) _watch_pvc ;;
      events) _watch_events ;;
    esac
    if [ "${K8S_CHK_FAIL:-0}" -gt 0 ]; then
      printf 'FAIL ok=%s warn=%s fail=%s\n' "${K8S_CHK_OK:-0}" "${K8S_CHK_WARN:-0}" "${K8S_CHK_FAIL:-0}"
      exit 1
    fi
    printf 'OK ok=%s warn=%s\n' "${K8S_CHK_OK:-0}" "${K8S_CHK_WARN:-0}"
    exit 0
  ) >"$__tmp" 2>/dev/null
  __rc=$?

  cat "$__tmp"
  rm -f "$__tmp"
  trap - RETURN
  return "$__rc"
}

# 以下检查函数复用 health 的逻辑，但只输出计数不打明细
_watch_nodes() {
  local __l="" __n=0 __bad=0
  while IFS= read -r __l || [ -n "$__l" ]; do
    [ -z "$__l" ] && continue
    __n=$((__n + 1))
    case "$__l" in *NotReady*) __bad=$((__bad + 1)) ;; esac
  done < <(k8s_kubectl get nodes --no-headers 2>/dev/null | awk '{print $1, $2}')
  [ "$__bad" -gt 0 ] && k8s_check_fail "节点 $__bad/$__n 未就绪"
  [ "$__bad" -eq 0 ] && k8s_check_ok "节点 $__n/$__n 就绪"
  return 0
}

_watch_pods() {
  local __bad=0 __l=""
  while IFS= read -r __l || [ -n "$__l" ]; do
    [ -z "$__l" ] && continue
    __bad=$((__bad + 1))
  done < <(k8s_kubectl get pods --all-namespaces \
    -o jsonpath='{range .items[*]}{.status.phase}{"\n"}{end}' 2>/dev/null \
    | awk '$1 != "Running" && $1 != "Succeeded" {n++} END {print n+0}')
  if [ "$__bad" -gt 0 ]; then
    k8s_check_fail "异常 Pod $__bad 个"
  else
    k8s_check_ok "Pod 全部正常"
  fi
  return 0
}

_watch_pvc() {
  local __bad=0
  __bad=$(k8s_kubectl get pvc --all-namespaces \
    -o jsonpath='{range .items[*]}{.status.phase}{"\n"}{end}' 2>/dev/null \
    | awk '$1 != "Bound" {n++} END {print n+0}')
  if [ "${__bad:-0}" -gt 0 ]; then
    k8s_check_fail "PVC 未绑定 $__bad 个"
  else
    k8s_check_ok "PVC 全部 Bound"
  fi
  return 0
}

_watch_events() {
  local __n=0
  __n=$(k8s_kubectl get events --all-namespaces --field-selector type=Warning --no-headers 2>/dev/null | k8s_count_lines)
  if [ "${__n:-0}" -gt 0 ]; then
    k8s_check_warn "Warning 事件 $__n 条"
  else
    k8s_check_ok "无 Warning 事件"
  fi
  return 0
}

# help_watch —— per-command --help
help_watch() {
  cat <<'EOF'
k8stoolbox watch — 持续监控集群健康

用法:
  k8stoolbox watch [范围] [选项]

范围:
  all         节点 + Pod（默认）
  nodes       节点状态
  pods        Pod 状态
  pvc         PVC 绑定
  events      Warning 事件

选项:
  -i, --interval SEC      巡检间隔秒数（默认 30）
  -c, --count N           巡检轮数（默认 0=无限）
  -j, --json-lines        每轮输出一行 JSON（给采集系统）
  -n, --namespace NS      命名空间

示例:
  k8stoolbox watch                              # 实时监控（需 TTY）
  k8stoolbox watch --count 10                   # 跑 10 轮
  k8stoolbox watch --interval 60 --json-lines   # 每分钟一行 JSON
  k8stoolbox watch nodes --count 5              # 只看节点，5 轮

退出码: 0=全程健康  1=有故障轮次  3=前置不满足
EOF
}

k8tb_cmd watch "持续监控集群健康（间隔巡检+状态变化告警）" "watch [all|nodes|pods|pvc|events] [-i SEC] [-c N] [--json-lines]" \
  --group "健康与排障" --requires "kubectl" --risk low
