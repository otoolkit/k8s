#!/usr/bin/env bash
#
# logs 子命令：把日志收拢到一个目录。动作：collect | pod | events | node
# collect 是「一键全收」，其它是单点取材。

cmd_logs() {
  local __action="" __name="" __ns="" __outdir="" __tail=""

  cli_opt_init
  cli_opt __name --name "" 1
  cli_opt __ns --namespace -n 1
  cli_opt __outdir --output-dir -o 1
  cli_opt __tail --tail "" 1
  cli_opts "$@" || return $?

  app_conf_load || return $?

  __action=${SK_OPTS_LEFT[0]:-collect}
  if [ -n "$__ns" ]; then
    conf_set K8S_NAMESPACE "$__ns" || true
  fi
  if [ -z "$__tail" ]; then
    __tail=$(k8s_conf LOG_TAIL_LINES "500")
  fi

  case "$__action" in
    collect | pod | events | node) ;;
    *)
      k8s_suggest_action "${__action}" collect pod events node
      return "$SK_USAGE"
      ;;
  esac

  # 用法校验先于环境前置（issue#1 同族）：缺 --name 是用法错，
  # 不能因为本机没装 kubectl 就退化成 rc=3
  if [ "$__action" = "pod" ] && [ -z "$__name" ]; then
    log_error "用法: k8stoolbox logs pod --name <pod> [-n NS]"
    return "$SK_USAGE"
  fi

  if ! k8s_need_tools kubectl; then
    return "$SK_PRECOND"
  fi

  if [ -z "$__outdir" ]; then
    k8s_collect_root __outdir
    __outdir="$__outdir/logs-$__action-$(k8s_ts)"
  fi
  fs_ensure_dir "$__outdir" 700 || return "$SK_ERR"

  # 子项失败码必须交出来（issue#5）：集群不可达=3、缺 --name=2，
  # 都已经被子项打过 ERROR——这里再打 [OK] + rc0 就是自相矛盾。
  local __arc=0
  case "$__action" in
    collect)
      logs_collect "$__outdir" "$__tail" || __arc=$?
      ;;
    pod)
      logs_pod "$__name" "$__outdir" "$__tail" || __arc=$?
      ;;
    events)
      logs_events "$__outdir" || __arc=$?
      ;;
    node)
      logs_node "$__name" "$__outdir" || __arc=$?
      ;;
  esac

  if [ "$__arc" -ne 0 ]; then
    return "$__arc"
  fi
  log_ok "日志已收集: $__outdir"
  printf '%s\n' "$__outdir"
  return 0
}

# logs_collect OUTDIR TAIL —— 全量收：集群概要 + 各命名空间 Pod 日志 + 事件
logs_collect() {
  local __outdir=${1:-} __tail=${2:-500} __l="" __pns="" __pod="" __n=0
  if ! k8s_cluster_reachable; then
    return "$SK_PRECOND"
  fi

  log_info "收集集群概要"
  k8s_kubectl get nodes -o wide >"$__outdir/nodes.txt" 2>&1 || true
  k8s_kubectl get pods --all-namespaces -o wide >"$__outdir/pods.txt" 2>&1 || true
  k8s_kubectl get events --all-namespaces --sort-by=.lastTimestamp >"$__outdir/events.txt" 2>&1 || true
  k8s_kubectl get deploy,sts,ds --all-namespaces >"$__outdir/workloads.txt" 2>&1 || true

  log_info "逐个收集 Pod 日志（tail=${__tail}）"
  while IFS= read -r __l || [ -n "$__l" ]; do
    [ -z "$__l" ] && continue
    __pns=$(printf '%s\n' "$__l" | awk '{print $1}')
    __pod=$(printf '%s\n' "$__l" | awk '{print $2}')
    [ -z "$__pod" ] && continue
    __n=$((__n + 1))
    k8s_kubectl logs -n "$__pns" "$__pod" --tail="$__tail" \
      >"$__outdir/pod-$__pns-$__pod.log" 2>&1 || true
  done < <(k8s_kubectl get pods --all-namespaces --no-headers 2>/dev/null)

  log_ok "共收集 $__n 个 Pod 日志"
  return 0
}

# logs_pod NAME OUTDIR TAIL —— 指定 Pod（可带前一个容器的日志）
logs_pod() {
  local __name=${1:-} __outdir=${2:-} __tail=${3:-500} __ns=""
  __ns=$(k8s_conf K8S_NAMESPACE "")

  if [ -z "$__name" ]; then
    log_error "用法: k8stoolbox logs pod --name <pod> [-n NS]"
    return "$SK_USAGE"
  fi
  if ! k8s_cluster_reachable; then
    return "$SK_PRECOND"
  fi

  local __ns_args=()
  if [ -n "$__ns" ]; then
    __ns_args=(-n "$__ns")
  fi

  k8s_kubectl describe pod ${__ns_args[@]+"${__ns_args[@]}"} "$__name" \
    >"$__outdir/describe-$__name.txt" 2>&1 || true
  k8s_kubectl logs ${__ns_args[@]+"${__ns_args[@]}"} "$__name" --tail="$__tail" \
    >"$__outdir/$__name.log" 2>&1 || true
  k8s_kubectl logs ${__ns_args[@]+"${__ns_args[@]}"} "$__name" --previous --tail="$__tail" \
    >"$__outdir/$__name.previous.log" 2>&1 || true

  # 多容器时把每个容器都取一份
  local __c=""
  while IFS= read -r __c || [ -n "$__c" ]; do
    [ -z "$__c" ] && continue
    k8s_kubectl logs ${__ns_args[@]+"${__ns_args[@]}"} "$__name" -c "$__c" --tail="$__tail" \
      >"$__outdir/$__name.$__c.log" 2>&1 || true
  done < <(k8s_kubectl get pod ${__ns_args[@]+"${__ns_args[@]}"} "$__name" \
    -o jsonpath='{range .spec.containers[*]}{.name}{"\n"}{end}' 2>/dev/null)

  log_ok "Pod 日志已取: $__name"
  return 0
}

# logs_events OUTDIR —— 事件（含 Warning 专项）
logs_events() {
  local __outdir=${1:-}
  if ! k8s_cluster_reachable; then
    return "$SK_PRECOND"
  fi
  k8s_kubectl get events --all-namespaces --sort-by=.lastTimestamp \
    >"$__outdir/events.txt" 2>&1 || true
  k8s_kubectl get events --all-namespaces --field-selector type=Warning \
    --sort-by=.lastTimestamp >"$__outdir/events-warning.txt" 2>&1 || true
  log_ok "事件已收集"
  return 0
}

# logs_node NAME OUTDIR —— 节点侧日志（journalctl / 容器运行时）
logs_node() {
  local __name=${1:-} __outdir=${2:-}
  if os_has_cmd journalctl; then
    journalctl -u kubelet --no-pager -n 500 >"$__outdir/kubelet-journal.txt" 2>&1 || true
    journalctl -u containerd --no-pager -n 300 >"$__outdir/containerd-journal.txt" 2>&1 || true
    log_ok "已收集 kubelet/containerd journal"
  else
    log_warn "本机没有 journalctl，跳过节点日志"
  fi

  if os_has_cmd crictl; then
    crictl ps -a >"$__outdir/crictl-ps.txt" 2>&1 || true
  fi

  # 也把集群视角的该节点事件带上
  if [ -n "$__name" ] && k8s_cluster_reachable; then
    k8s_kubectl get events --all-namespaces --field-selector "involvedObject.name=$__name" \
      --sort-by=.lastTimestamp >"$__outdir/events-node-$__name.txt" 2>&1 || true
  fi
  return 0
}

k8tb_cmd logs "日志收集（collect/pod/events/node）" "logs [collect|pod|events|node] [--name N] [-n NS] [-o DIR] [--tail N]" \
  --group "健康与排障" --requires "kubectl" --risk low

help_logs() {
  cat <<'EOF'
k8stoolbox logs — 日志收集

用法:
  k8stoolbox logs <动作> [选项]

动作:
  collect      全集群 Pod 日志 + 事件 + 节点
  pod          指定 Pod 的 describe + 日志（含 previous/多容器）
  events       事件收集（含 Warning 专项）
  node         本机 kubelet/containerd journal

选项:
  --name NAME              指定 Pod（logs pod 时必填）
  -n, --namespace NS       命名空间
  -o, --output-dir DIR     输出目录
  --tail N                 日志行数（默认 500）

示例:
  k8stoolbox logs collect -o /tmp/logs
  k8stoolbox logs pod --name web-0 -n prod --tail 1000
  k8stoolbox logs events

退出码: 0=成功
EOF
}
