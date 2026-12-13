#!/usr/bin/env bash
#
# diag 子命令：按线索定位问题。范围：pod | node | network | api | all
# 输出是排障材料（事件、describe、日志摘要），不是检查清单。

cmd_diag() {
  local __scope="" __name="" __ns="" __outdir=""

  cli_opt_init
  cli_opt __name --name "" 1
  cli_opt __ns --namespace -n 1
  cli_opt __outdir --output-dir -o 1
  cli_opts "$@" || return $?

  app_conf_load || return $?

  __scope=${SK_OPTS_LEFT[0]:-all}
  if [ -n "$__ns" ]; then
    conf_set K8S_NAMESPACE "$__ns" || true
  fi

  # 用法校验先于环境前置（issue#1 同族）：动作名写错不依赖 kubectl
  case "$__scope" in
    pod | node | network | api | all) ;;
    *)
      k8s_suggest_action "${__scope}" pod node network api all
      return "$SK_USAGE"
      ;;
  esac

  if ! k8s_need_tools kubectl; then
    return "$SK_PRECOND"
  fi

  if [ -z "$__outdir" ]; then
    k8s_collect_root __outdir
    __outdir="$__outdir/diag-$(k8s_ts)"
  fi
  fs_ensure_dir "$__outdir" 700 || return "$SK_ERR"

  log_info "诊断产物目录: $__outdir"

  # 子项继续用「尽力而为」（单项失败不打断其余），但必须记账：
  # 全军覆没时不能再打 OK、不能再返回 0（issue#5）。
  local __ok=0 __fail=0 __frc=0
  case "$__scope" in
    pod | all)
      if diag_pod "$__name" "$__outdir"; then
        __ok=$((__ok + 1))
      else
        __frc=$?
        __fail=$((__fail + 1))
      fi
      ;;
  esac
  case "$__scope" in
    node | all)
      if diag_node "$__name" "$__outdir"; then
        __ok=$((__ok + 1))
      else
        __frc=$?
        __fail=$((__fail + 1))
      fi
      ;;
  esac
  case "$__scope" in
    network | all)
      if diag_network "$__outdir"; then
        __ok=$((__ok + 1))
      else
        __frc=$?
        __fail=$((__fail + 1))
      fi
      ;;
  esac
  case "$__scope" in
    api | all)
      if diag_api "$__outdir"; then
        __ok=$((__ok + 1))
      else
        __frc=$?
        __fail=$((__fail + 1))
      fi
      ;;
  esac

  if [ "$__ok" -eq 0 ] && [ "$__fail" -gt 0 ]; then
    # 子项已把 ERROR 打到 stderr：这里交出真实失败码（不可达=3、用法=2）
    return "$__frc"
  fi
  log_ok "诊断完成: $__outdir"
  printf '%s\n' "$__outdir"
  return 0
}

# diag_pod NAME OUTDIR —— Pod 排障
diag_pod() {
  local __name=${1:-} __outdir=${2:-} __ns="" __tail=""
  __ns=$(k8s_conf K8S_NAMESPACE "")
  __tail=$(k8s_conf LOG_TAIL_LINES "200")

  if ! k8s_cluster_reachable; then
    return "$SK_PRECOND"
  fi

  local __ns_args=()
  if [ -n "$__ns" ]; then
    __ns_args=(-n "$__ns")
  else
    __ns_args=(--all-namespaces)
  fi

  log_info "收集 Pod 状态与事件"
  k8s_kubectl get pods ${__ns_args[@]+"${__ns_args[@]}"} -o wide >"$__outdir/pods.txt" 2>&1 || true
  k8s_kubectl get events ${__ns_args[@]+"${__ns_args[@]}"} --sort-by=.lastTimestamp >"$__outdir/events.txt" 2>&1 || true

  # 异常 Pod 的 describe + 日志
  local __l="" __pod="" __pns=""
  while IFS= read -r __l || [ -n "$__l" ]; do
    [ -z "$__l" ] && continue
    __pns=$(printf '%s\n' "$__l" | awk '{print $1}')
    __pod=$(printf '%s\n' "$__l" | awk '{print $2}')
    [ -z "$__pod" ] && continue
    if [ -n "$__name" ] && [ "$__pod" != "$__name" ] && [ "$__pns/$__pod" != "$__name" ]; then
      continue
    fi
    log_info "describe $__pns/$__pod"
    k8s_kubectl describe pod -n "$__pns" "$__pod" >"$__outdir/describe-$__pns-$__pod.txt" 2>&1 || true
    log_info "logs $__pns/${__pod}（最近 ${__tail} 行）"
    k8s_kubectl logs -n "$__pns" "$__pod" --tail="$__tail" >"$__outdir/logs-$__pns-$__pod.txt" 2>&1 || true
    k8s_kubectl logs -n "$__pns" "$__pod" --previous --tail="$__tail" >"$__outdir/logs-prev-$__pns-$__pod.txt" 2>&1 || true
  done < <(k8s_kubectl get pods ${__ns_args[@]+"${__ns_args[@]}"} --no-headers 2>/dev/null \
    | awk '$0 !~ /Running|Completed|Succeeded/ {print $1, $2}')

  # 指定了名字就再导一份（无论它是否被上面的异常循环覆盖）
  if [ -n "$__name" ]; then
    k8s_kubectl describe pod ${__ns_args[@]+"${__ns_args[@]}"} "$__name" >"$__outdir/describe-target-$__name.txt" 2>&1 || true
    k8s_kubectl logs ${__ns_args[@]+"${__ns_args[@]}"} "$__name" --tail="$__tail" >"$__outdir/logs-target-$__name.txt" 2>&1 || true
  fi
  return 0
}

# diag_node NAME OUTDIR —— 节点排障
diag_node() {
  local __name=${1:-} __outdir=${2:-} __l="" __node=""
  if ! k8s_cluster_reachable; then
    return "$SK_PRECOND"
  fi

  k8s_kubectl get nodes -o wide >"$__outdir/nodes.txt" 2>&1 || true

  while IFS= read -r __l || [ -n "$__l" ]; do
    [ -z "$__l" ] && continue
    __node=$(printf '%s\n' "$__l" | awk '{print $1}')
    if [ -n "$__name" ] && [ "$__node" != "$__name" ]; then
      continue
    fi
    log_info "describe node $__node"
    k8s_kubectl describe node "$__node" >"$__outdir/node-$__node.txt" 2>&1 || true
  done < <(k8s_kubectl get nodes --no-headers 2>/dev/null)

  # 本机能看的节点面信息（在节点上执行才有意义）
  if os_has_cmd systemctl; then
    {
      printf '# kubelet status\n'
      systemctl status kubelet --no-pager 2>&1 || true
      printf '\n# kubelet recent journal\n'
      journalctl -u kubelet --no-pager -n 100 2>&1 || true
    } >"$__outdir/kubelet-local.txt"
    log_ok "已写入 kubelet-local.txt（本机视角）"
  fi
  return 0
}

# diag_network OUTDIR —— Service / Endpoints / DNS
diag_network() {
  local __outdir=${1:-}
  if ! k8s_cluster_reachable; then
    return "$SK_PRECOND"
  fi

  log_info "收集 Service / Endpoints / Ingress"
  k8s_kubectl get svc --all-namespaces -o wide >"$__outdir/services.txt" 2>&1 || true
  k8s_kubectl get endpoints --all-namespaces >"$__outdir/endpoints.txt" 2>&1 || true
  k8s_kubectl get ingress --all-namespaces >"$__outdir/ingress.txt" 2>&1 || true
  k8s_kubectl get networkpolicy --all-namespaces >"$__outdir/networkpolicy.txt" 2>&1 || true

  # 有 Service 无 Endpoints 是最常见的一类故障
  local __l="" __bad=0
  while IFS= read -r __l || [ -n "$__l" ]; do
    [ -z "$__l" ] && continue
    __bad=$((__bad + 1))
    log_warn "无后端端点: $__l"
  done < <(k8s_kubectl get endpoints --all-namespaces --no-headers 2>/dev/null \
    | awk '{if ($2 == "<none>" || $2 == "") print $1}')
  if [ "$__bad" -eq 0 ]; then
    log_ok "所有 Endpoints 有后端"
  fi

  # CoreDNS 日志摘要
  local __dns=""
  __dns=$(k8s_kubectl get pods -n kube-system --no-headers 2>/dev/null \
    | awk '/coredns|kube-dns/ {print $1; exit}')
  if [ -n "$__dns" ]; then
    k8s_kubectl logs -n kube-system "$__dns" --tail=100 >"$__outdir/dns-logs.txt" 2>&1 || true
    log_ok "已写入 dns-logs.txt"
  fi
  return 0
}

# diag_api OUTDIR —— apiserver / 控制面组件
diag_api() {
  local __outdir=${1:-} __p="" __l=""
  if ! k8s_cluster_reachable; then
    return "$SK_PRECOND"
  fi

  k8s_kubectl cluster-info >"$__outdir/cluster-info.txt" 2>&1 || true
  k8s_kubectl version >"$__outdir/version.txt" 2>&1 || true
  k8s_kubectl get --raw /readyz?verbose >"$__outdir/readyz.txt" 2>&1 || true

  # 控制面静态 Pod
  for __p in kube-apiserver kube-controller-manager kube-scheduler etcd; do
    local __pod=""
    __pod=$(k8s_kubectl get pods -n kube-system --no-headers 2>/dev/null \
      | awk -v p="$__p" '$2 ~ p {print $1; exit}')
    if [ -n "$__pod" ]; then
      k8s_kubectl logs -n kube-system "$__pod" --tail=150 >"$__outdir/log-$__pod.txt" 2>&1 || true
    fi
  done

  # 最近的 API 相关错误事件
  k8s_kubectl get events -n kube-system --sort-by=.lastTimestamp \
    >"$__outdir/kube-system-events.txt" 2>&1 || true

  log_ok "控制面诊断材料已收集"
  return 0
}

k8tb_cmd diag "排障取材（pod/node/network/api）" "diag [pod|node|network|api|all] [--name N] [-n NS] [-o DIR]" \
  --group "健康与排障" --requires "kubectl" --risk low

help_diag() {
  cat <<'EOF'
k8stoolbox diag — 排障取材

用法:
  k8stoolbox diag <范围> [选项]

范围:
  pod          异常 Pod 的 describe + 日志
  node         节点 describe + kubelet 日志
  network      Service/Endpoints/DNS/Ingress
  api          控制面组件日志
  all          全部

选项:
  --name NAME              指定目标（Pod/节点名）
  -n, --namespace NS       命名空间
  -o, --output-dir DIR     输出目录（默认 COLLECT_DIR/diag-<时间戳>）

示例:
  k8stoolbox diag pod --name nginx-xxx -n prod
  k8stoolbox diag network
  k8stoolbox diag all -o /tmp/incident

退出码: 0=成功（产物落在输出目录）
EOF
}
