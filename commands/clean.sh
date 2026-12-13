#!/usr/bin/env bash
#
# clean 子命令：清掉确定无用的东西。动作：pods | jobs | images | logs | all
# 默认演练；--apply 才真正删。删之前把清单落到收集目录。

cmd_clean() {
  local __action="" __apply="" __ns="" __outdir="" __rc=0

  cli_opt_init
  cli_opt __apply --apply -a
  cli_opt __ns --namespace -n 1
  cli_opt __outdir --output-dir -o 1
  cli_opts "$@" || return $?

  app_conf_load || return $?

  __action=${SK_OPTS_LEFT[0]:-all}
  if [ -n "$__ns" ]; then
    conf_set K8S_NAMESPACE "$__ns" || true
  fi

  case "$__action" in
    pods | jobs | images | logs | all) ;;
    *)
      k8s_suggest_action "${__action}" pods jobs images logs all
      return "$SK_USAGE"
      ;;
  esac

  if [ -z "$__outdir" ]; then
    k8s_collect_root __outdir
    __outdir="$__outdir/clean-$(k8s_ts)"
  fi
  fs_ensure_dir "$__outdir" 700 || return "$SK_ERR"

  # --apply 才真正删：先看清单，再双重确认
  if [ -n "$__apply" ]; then
    log_info "即将清理 ${__action}（清单已生成到 ${__outdir}）"
    if ! k8s_confirm_danger "clean $__action --apply" high; then
      log_warn "已取消"
      return 0
    fi
  fi

  case "$__action" in
    pods | all) clean_pods "$__apply" "$__outdir" || __rc=$? ;;
  esac
  case "$__action" in
    jobs | all) clean_jobs "$__apply" "$__outdir" || __rc=$? ;;
  esac
  case "$__action" in
    images | all) clean_images "$__apply" "$__outdir" || __rc=$? ;;
  esac
  case "$__action" in
    logs | all) clean_logs "$__apply" "$__outdir" || __rc=$? ;;
  esac

  if [ -z "$__apply" ]; then
    log_warn "演练模式结束。核对 $__outdir 里的清单后，加 --apply 真正执行"
  fi
  printf '%s\n' "$__outdir"
  return "$__rc"
}

# clean_pods APPLY OUTDIR —— 删 Evicted / Completed(Succeeded) / Failed 的 Pod
clean_pods() {
  local __apply=${1:-} __outdir=${2:-} __l="" __pns="" __pod="" __phase="" __n=0
  if ! k8s_cluster_reachable; then
    return "$SK_PRECOND"
  fi

  : >"$__outdir/pods-to-delete.txt"
  # jsonpath 取真实 phase（kubectl 表格列显示 Completed，phase 实际是 Succeeded）
  while IFS= read -r __l || [ -n "$__l" ]; do
    [ -z "$__l" ] && continue
    __pns=$(printf '%s\n' "$__l" | awk '{print $1}')
    __pod=$(printf '%s\n' "$__l" | awk '{print $2}')
    __phase=$(printf '%s\n' "$__l" | awk '{print $3}')
    __n=$((__n + 1))
    printf '%s %s %s\n' "$__pns" "$__pod" "$__phase" >>"$__outdir/pods-to-delete.txt"
    if [ -n "$__apply" ]; then
      log_info "删除 Pod $__pns/$__pod ($__phase)"
      run --no-die k8s_kubectl delete pod -n "$__pns" "$__pod" --wait=false || true
    else
      log_info "演练: kubectl delete pod -n $__pns $__pod ($__phase)"
    fi
  done < <(k8s_kubectl get pods --all-namespaces \
    -o jsonpath='{range .items[*]}{.metadata.namespace}{" "}{.metadata.name}{" "}{.status.phase}{"\n"}{end}' 2>/dev/null \
    | awk '$3 == "Succeeded" || $3 == "Failed" {print $1, $2, $3}')

  # Evicted 的 pod phase 可能仍是 Pending/Running，单独按 reason 抓
  while IFS= read -r __l || [ -n "$__l" ]; do
    [ -z "$__l" ] && continue
    __pns=$(printf '%s\n' "$__l" | awk '{print $1}')
    __pod=$(printf '%s\n' "$__l" | awk '{print $2}')
    __n=$((__n + 1))
    printf '%s %s Evicted\n' "$__pns" "$__pod" >>"$__outdir/pods-to-delete.txt"
    if [ -n "$__apply" ]; then
      log_info "删除 Pod $__pns/$__pod (Evicted)"
      run --no-die k8s_kubectl delete pod -n "$__pns" "$__pod" --wait=false || true
    else
      log_info "演练: kubectl delete pod -n $__pns $__pod (Evicted)"
    fi
  done < <(k8s_kubectl get pods --all-namespaces \
    -o jsonpath='{range .items[*]}{.metadata.namespace}{" "}{.metadata.name}{" "}{.status.reason}{"\n"}{end}' 2>/dev/null \
    | awk '$3 == "Evicted" {print $1, $2}')

  if [ "$__n" -eq 0 ]; then
    log_ok "没有需要清理的 Pod"
  else
    log_ok "命中 $__n 个 Pod，清单: $__outdir/pods-to-delete.txt"
  fi
  return 0
}

# clean_jobs APPLY OUTDIR —— 删已完成的 Job 与缩到 0 的旧 ReplicaSet
clean_jobs() {
  local __apply=${1:-} __outdir=${2:-} __l="" __pns="" __job="" __n=0
  if ! k8s_cluster_reachable; then
    return "$SK_PRECOND"
  fi

  : >"$__outdir/jobs-to-delete.txt"
  # 列：NS NAME COMPLETIONS DURATION AGE；COMPLETIONS 形如 1/1
  while IFS= read -r __l || [ -n "$__l" ]; do
    [ -z "$__l" ] && continue
    __pns=$(printf '%s\n' "$__l" | awk '{print $1}')
    __job=$(printf '%s\n' "$__l" | awk '{print $2}')
    __n=$((__n + 1))
    printf '%s %s\n' "$__pns" "$__job" >>"$__outdir/jobs-to-delete.txt"
    if [ -n "$__apply" ]; then
      log_info "删除 Job $__pns/$__job"
      run --no-die k8s_kubectl delete job -n "$__pns" "$__job" || true
    else
      log_info "演练: kubectl delete job -n $__pns $__job"
    fi
  done < <(k8s_kubectl get jobs --all-namespaces --no-headers 2>/dev/null \
    | awk '{split($3,a,"/"); if (a[1] == a[2] && a[1]+0 > 0) print $1, $2}')

  if [ "$__n" -eq 0 ]; then
    log_ok "没有已完成的 Job 需要清理"
  else
    log_ok "命中 $__n 个 Job，清单: $__outdir/jobs-to-delete.txt"
  fi

  # 旧 ReplicaSet：desired/current/ready 全 0（列：NS NAME DESIRED CURRENT READY AGE）
  : >"$__outdir/rs-to-delete.txt"
  while IFS= read -r __l || [ -n "$__l" ]; do
    [ -z "$__l" ] && continue
    __pns=$(printf '%s\n' "$__l" | awk '{print $1}')
    __job=$(printf '%s\n' "$__l" | awk '{print $2}')
    printf '%s %s\n' "$__pns" "$__job" >>"$__outdir/rs-to-delete.txt"
    if [ -n "$__apply" ]; then
      log_info "删除 ReplicaSet $__pns/$__job"
      run --no-die k8s_kubectl delete rs -n "$__pns" "$__job" || true
    else
      log_info "演练: kubectl delete rs -n $__pns $__job"
    fi
  done < <(k8s_kubectl get rs --all-namespaces --no-headers 2>/dev/null \
    | awk '$3 == "0" && $4 == "0" && $5 == "0" {print $1, $2}')

  return 0
}

# clean_images APPLY OUTDIR —— 节点上的悬空镜像（需要 crictl/docker）
clean_images() {
  local __apply=${1:-} __outdir=${2:-}
  if os_has_cmd crictl; then
    crictl images >"$__outdir/images.txt" 2>&1 || true
    if [ -n "$__apply" ]; then
      log_info "清理悬空镜像（crictl rmi --prune）"
      run --no-die crictl rmi --prune || true
    else
      log_info "演练: crictl rmi --prune"
    fi
    return 0
  fi
  if os_has_cmd docker; then
    docker images >"$__outdir/images.txt" 2>&1 || true
    if [ -n "$__apply" ]; then
      log_info "清理悬空镜像（docker image prune -f）"
      run --no-die docker image prune -f || true
    else
      log_info "演练: docker image prune -f"
    fi
    return 0
  fi
  log_warn "本机没有 crictl/docker，跳过镜像清理"
  return 0
}

# clean_logs APPLY OUTDIR —— 节点容器日志轮转/清空（高危，需 root）
clean_logs() {
  local __apply=${1:-} __outdir=${2:-} __dir="" __warn=""
  __dir=$(k8s_conf CONTAINER_LOG_DIR "/var/log/containers")
  __warn=$(k8s_conf HEALTH_DISK_THRESHOLD "85")

  if [ ! -d "$__dir" ] && [ ! -d /var/log/pods ]; then
    log_warn "找不到容器日志目录（$__dir / /var/log/pods），跳过"
    return 0
  fi

  {
    printf '# container log disk usage %s\n' "$(date '+%F %T')"
    du -sh /var/log/containers /var/log/pods 2>/dev/null || true
  } >"$__outdir/log-usage.txt"

  local __pct=""
  __pct=$(k8s_percent_used /var/log)
  if [ -n "$__pct" ]; then
    log_info "/var/log 已用 ${__pct}%（阈值 ${__warn}%）"
  fi

  if [ -z "$__apply" ]; then
    log_info "演练: 截断超过阈值的容器日志（kubectl logs 本身不受影响，这里指节点上的 json 日志）"
    return 0
  fi

  # 只截断超大文件，不删（删会让 kubelet 重新创建句柄文件）
  local __f="" __n=0
  for __f in /var/log/containers/*.log /var/log/pods/*/*/*.log; do
    [ -f "$__f" ] || continue
    if [ "$(wc -c <"$__f" | tr -d ' ')" -gt 104857600 ]; then
      log_info "截断大日志: $__f"
      : >"$__f" || true
      __n=$((__n + 1))
    fi
  done
  log_ok "已截断 $__n 个超过 100MB 的日志文件"
  return 0
}

k8tb_cmd clean "清理无用对象（pods/jobs/images/logs）" "clean [pods|jobs|images|logs|all] [--apply] [-n NS] [-o DIR]" \
  --group "清理与空间" --requires "kubectl" --risk high

help_clean() {
  cat <<'EOF'
k8stoolbox clean — 清理无用对象（默认演练！）

用法:
  k8stoolbox clean <动作> [选项]

动作:
  pods        删 Succeeded/Failed/Evicted Pod
  jobs        删已完成 Job + 缩 0 的 ReplicaSet
  images      清理悬空镜像（crictl/docker）
  logs        截断超 100MB 的容器日志
  all         全部

选项:
  -a, --apply              真正执行（默认只演练并列清单）
  -n, --namespace NS       命名空间
  -o, --output-dir DIR     清单输出目录

示例:
  k8stoolbox clean pods                # 演练：看会删什么
  k8stoolbox clean pods --apply        # 确认后真删
  k8stoolbox clean jobs --apply

退出码: 0=成功  3=集群不可达
EOF
}
