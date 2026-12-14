#!/usr/bin/env bash
#
# health 子命令：只读巡检。范围：all|nodes|pods|pvc|certs|events|quota|api
# 退出码：0=无故障（可有告警），1=存在 FAIL 项。报告打到 stdout，进度到 stderr。

cmd_health() {
  local __scope="" __ns="" __json="" __drc=0 __erc=0

  cli_opt_init
  cli_opt __ns --namespace -n 1
  cli_opt __json --json -j
  cli_opts "$@" || return $?

  app_conf_load || return $?

  __scope=${SK_OPTS_LEFT[0]:-all}
  if [ -n "$__ns" ]; then
    conf_set K8S_NAMESPACE "$__ns" || true
  fi

  # ⚠️ 用法错（未知动作）必须**优先于环境前置条件**（issue#1 的另一半）：
  # 「缺 kubectl」是环境问题、「未知动作」是用法问题 —— 两者都是非 0 退出，
  # 但用户看到的那条消息必须指向真正要改的地方。
  # 反证（macos-latest CI 实测）：runner 上没装 kubectl ⇒
  #   health nosuchsub 先撞上 k8s_need_tools ⇒ 退 3（前置不满足），
  #   断言「未知动作必须 rc=2」当场红；而 ubuntu runner 有 kubectl ⇒ 同一条
  #   命令退 2 ⇒ 绿。⇒ 同一个缺陷在两个平台给出两个不同的退出码，
  #   且都把用户的拼写错误报成了「你少装了 kubectl」。
  if ! _k8s_health_scope_ok "$__scope"; then
    return "$SK_USAGE"
  fi

  if ! k8s_need_tools kubectl; then
    return "$SK_PRECOND"
  fi

  # --json 模式：明细行走 stderr，stdout 只留 JSON（机器可读不许被日志污染）
  # 注意：{ } 不是子shell，检查记账的计数器仍然共享
  if [ -n "$__json" ]; then
    {
      k8s_check_begin "健康巡检 ($__scope)"
      _k8s_health_dispatch "$__scope" || __drc=$?
    } >&2
    k8s_check_summary_json
    # 用法错（未知动作）优先于巡检结果：ERROR 已经打了，退出码必须非 0（issue#1）
    if [ "$__drc" -ne 0 ]; then
      return "$__drc"
    fi
    if [ "${K8S_CHK_FAIL:-0}" -gt 0 ]; then
      return "$SK_ERR"
    fi
    return 0
  fi

  k8s_check_begin "健康巡检 ($__scope)"
  _k8s_health_dispatch "$__scope" || __drc=$?
  k8s_check_end || __erc=$?
  # dispatch 的返回码（如未知动作 rc=2）不能被 k8s_check_end 的 fail 计数覆盖
  if [ "$__drc" -ne 0 ]; then
    return "$__drc"
  fi
  return "$__erc"
}

# _k8s_health_scope_ok SCOPE —— 作用域在册否（不在册 ⇒ 打印建议，返回非 0）
#
# ⚠️ 作用域清单的**唯一事实源**在这里。_k8s_health_dispatch 里那份 case 是
# 「派发映射」，不是清单 —— 两处各写一份必然漂：只改这里不改派发 ⇒ 新作用域
# 被判「未知动作」；只改派发不改这里 ⇒ 校验放行、派发兜底报错。
# ⇒ 新增作用域必须两处一起改。
_k8s_health_scope_ok() {
  case "${1:-}" in
    all | nodes | pods | pvc | certs | events | quota | api) return 0 ;;
  esac
  k8s_suggest_action "${1:-}" all nodes pods pvc certs events quota api
  return 1
}

# _k8s_health_dispatch SCOPE —— 按范围跑检查项
_k8s_health_dispatch() {
  local __scope=${1:-all}
  case "$__scope" in
    all)
      # 分级进度（stderr）：长巡检时让用户知道跑到哪一项（共 7 项）
      local __i=0 __m=""
      for __m in nodes pods pvc certs events quota api; do
        __i=$((__i + 1))
        log_info "[$__i/7] $__m"
        "health_$__m" || true
      done
      ;;
    nodes) health_nodes || true ;;
    pods) health_pods || true ;;
    pvc) health_pvc || true ;;
    certs) health_certs || true ;;
    events) health_events || true ;;
    quota) health_quota || true ;;
    api) health_api || true ;;
    *)
      # 兜底：cmd_health 已经先校验过作用域，正常走不到这里（⇒ 不会重复打印
      # 「未知动作」）。留它是为了 dispatch 被直接调用时也不静默放过。
      _k8s_health_scope_ok "$__scope" || true
      return "$SK_USAGE"
      ;;
  esac
  return 0
}

# health_nodes —— 节点 Ready / 压力 / 版本偏差
health_nodes() {
  local __l="" __name="" __status="" __roles="" __ver="" __n=0
  local __cpu_warn="" __mem_warn=""
  __cpu_warn=$(k8s_conf HEALTH_CPU_THRESHOLD "85")
  __mem_warn=$(k8s_conf HEALTH_MEM_THRESHOLD "85")

  if ! k8s_cluster_reachable; then
    k8s_check_fail "集群不可达"
    return "$SK_ERR"
  fi

  while IFS= read -r __l || [ -n "$__l" ]; do
    [ -z "$__l" ] && continue
    __n=$((__n + 1))
    __name=$(printf '%s\n' "$__l" | awk '{print $1}')
    __status=$(printf '%s\n' "$__l" | awk '{print $2}')
    __ver=$(printf '%s\n' "$__l" | awk '{print $5}')
    if [ "$__status" = "Ready" ]; then
      k8s_check_ok "节点 $__name Ready ($__ver)"
    else
      k8s_check_fail "节点 $__name 状态=$__status"
    fi
  done < <(k8s_kubectl get nodes --no-headers 2>/dev/null)

  if [ "$__n" -eq 0 ]; then
    k8s_check_fail "没有节点"
    return "$SK_ERR"
  fi

  # 资源压力（有 metrics 就查）
  if k8s_kubectl top nodes >/dev/null 2>&1; then
    while IFS= read -r __l || [ -n "$__l" ]; do
      [ -z "$__l" ] && continue
      __name=$(printf '%s\n' "$__l" | awk '{print $1}')
      local __cpu __mem
      __cpu=$(printf '%s\n' "$__l" | awk '{gsub(/%/,"",$3); print $3}')
      __mem=$(printf '%s\n' "$__l" | awk '{gsub(/%/,"",$5); print $5}')
      if k8s_is_number "$__cpu" && [ "$__cpu" -ge "$__cpu_warn" ]; then
        k8s_check_warn "节点 $__name CPU ${__cpu}%（阈值 ${__cpu_warn}%）"
      fi
      if k8s_is_number "$__mem" && [ "$__mem" -ge "$__mem_warn" ]; then
        k8s_check_warn "节点 $__name 内存 ${__mem}%（阈值 ${__mem_warn}%）"
      fi
    done < <(k8s_kubectl top nodes --no-headers 2>/dev/null)
  else
    k8s_check_skip "节点资源使用率: metrics-server 不可用"
  fi

  # 压力条件：只认 XxxPressure=True，不能拿行里任意的 True（Ready=True 就是）
  while IFS= read -r __l || [ -n "$__l" ]; do
    [ -z "$__l" ] && continue
    case "$__l" in
      *MemoryPressure=True* | *DiskPressure=True* | *PIDPressure=True*)
        k8s_check_fail "节点压力: ${__l}"
        ;;
      *MemoryPressure=Unknown* | *DiskPressure=Unknown* | *PIDPressure=Unknown*)
        k8s_check_warn "节点压力未知: ${__l}"
        ;;
    esac
  done < <(k8s_kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{range .status.conditions[*]}{.type}={.status}{" "}{end}{"\n"}{end}' 2>/dev/null)

  return 0
}

# health_pods —— 非 Running/Completed 的 Pod 与重启次数
health_pods() {
  local __ns="" __l="" __bad=0 __restart=0 __restart_warn=""
  local __pods_out=""
  __ns=$(k8s_conf K8S_NAMESPACE "")
  __restart_warn=$(k8s_conf HEALTH_RESTART_THRESHOLD "5")

  if ! k8s_cluster_reachable; then
    k8s_check_fail "集群不可达"
    return "$SK_ERR"
  fi

  # jsonpath 取 ns/name/phase/restartCount，不依赖 kubectl 表格列宽
  if [ -n "$__ns" ]; then
    __pods_out=$(k8s_kubectl get pods -n "$__ns" \
      -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.phase}{" "}{.status.containerStatuses[*].restartCount}{"\n"}{end}' 2>/dev/null)
  else
    __pods_out=$(k8s_kubectl get pods --all-namespaces \
      -o jsonpath='{range .items[*]}{.metadata.namespace}{"/"}{.metadata.name}{" "}{.status.phase}{" "}{.status.containerStatuses[*].restartCount}{"\n"}{end}' 2>/dev/null)
  fi

  while IFS= read -r __l || [ -n "$__l" ]; do
    [ -z "$__l" ] && continue
    local __pname="" __phase="" __rcs=""
    __pname=$(printf '%s\n' "$__l" | awk '{print $1}')
    __phase=$(printf '%s\n' "$__l" | awk '{print $2}')
    __rcs=$(printf '%s\n' "$__l" | awk '{for (i=3;i<=NF;i++) s+=$i} END {print s+0}')
    case "$__phase" in
      Running | Succeeded | Completed) ;;
      *)
        __bad=$((__bad + 1))
        k8s_check_fail "Pod 异常: $__pname phase=$__phase"
        ;;
    esac
    if k8s_is_number "$__rcs" && [ "$__rcs" -ge "$__restart_warn" ]; then
      k8s_check_warn "频繁重启: $__pname restarts=$__rcs"
    fi
  done <<<"$__pods_out"

  if [ "$__bad" -eq 0 ]; then
    k8s_check_ok "无异常 Pod"
  fi
  return 0
}

# health_pvc —— PVC / PV 状态（jsonpath 取 phase，避开表格列宽差异）
health_pvc() {
  local __l="" __bad=0 __dump=""
  if ! k8s_cluster_reachable; then
    k8s_check_fail "集群不可达"
    return "$SK_ERR"
  fi

  __dump=$(k8s_kubectl get pvc --all-namespaces \
    -o jsonpath='{range .items[*]}{.metadata.namespace}{"/"}{.metadata.name}{" "}{.status.phase}{"\n"}{end}' 2>/dev/null)
  while IFS= read -r __l || [ -n "$__l" ]; do
    [ -z "$__l" ] && continue
    case "$__l" in
      *' Bound') ;;
      *)
        __bad=$((__bad + 1))
        k8s_check_fail "PVC 未绑定: $__l"
        ;;
    esac
  done <<<"$__dump"

  if [ "$__bad" -eq 0 ]; then
    k8s_check_ok "PVC 全部 Bound"
  fi

  __dump=$(k8s_kubectl get pv \
    -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.phase}{"\n"}{end}' 2>/dev/null)
  while IFS= read -r __l || [ -n "$__l" ]; do
    [ -z "$__l" ] && continue
    case "$__l" in
      *' Bound' | *' Available') ;;
      *)
        k8s_check_warn "PV 异常: $__l"
        ;;
    esac
  done <<<"$__dump"

  return 0
}

# health_certs —— 证书有效期
health_certs() {
  local __pki="" __f="" __warn_days="" __ok=0
  __pki=$(k8s_conf_dd KUBEADM_PKI_DIR "/var/lib/rancher/k3s/server/tls" "/etc/kubernetes/pki")
  __warn_days=$(k8s_conf HEALTH_CERT_WARN_DAYS "30")

  if [ ! -d "$__pki" ]; then
    k8s_check_skip "证书检查: 本机无 PKI 目录（非控制面）"
    return 0
  fi
  if ! os_has_cmd openssl; then
    k8s_check_skip "证书检查: 无 openssl"
    return 0
  fi

  for __f in "$__pki"/*.crt "$__pki"/*/*.crt; do
    [ -f "$__f" ] || continue
    __ok=$((__ok + 1))
    if openssl x509 -in "$__f" -noout -checkend "$((__warn_days * 86400))" >/dev/null 2>&1; then
      k8s_check_ok "证书有效(>${__warn_days}d): $(basename "$__f")"
    else
      k8s_check_warn "证书将过期(<${__warn_days}d): $__f"
    fi
  done

  if [ "$__ok" -eq 0 ]; then
    k8s_check_skip "证书检查: 目录里没有 .crt"
  fi
  return 0
}

# health_events —— 最近的 Warning 事件
health_events() {
  local __warn_count=""
  __warn_count=$(k8s_conf HEALTH_EVENT_LIMIT "20")

  if ! k8s_cluster_reachable; then
    k8s_check_fail "集群不可达"
    return "$SK_ERR"
  fi

  local __n=0 __l=""
  while IFS= read -r __l || [ -n "$__l" ]; do
    [ -z "$__l" ] && continue
    __n=$((__n + 1))
    if [ "$__n" -le "$__warn_count" ]; then
      k8s_check_warn "事件: $__l"
    fi
  done < <(k8s_kubectl get events --all-namespaces --field-selector type=Warning --sort-by=.lastTimestamp --no-headers 2>/dev/null | tail -n "$__warn_count")

  if [ "$__n" -eq 0 ]; then
    k8s_check_ok "无 Warning 事件"
  else
    log_info "Warning 事件共 $__n 条（最多显示 ${__warn_count}）"
  fi
  return 0
}

# health_quota —— 命名空间配额（取 pods 硬顶与已用量）
health_quota() {
  local __l="" __name="" __hard="" __used="" __pct="" __warn="" __bad=0
  __warn=$(k8s_conf HEALTH_QUOTA_THRESHOLD "90")

  if ! k8s_cluster_reachable; then
    k8s_check_fail "集群不可达"
    return "$SK_ERR"
  fi

  while IFS= read -r __l || [ -n "$__l" ]; do
    [ -z "$__l" ] && continue
    __name=$(printf '%s\n' "$__l" | awk '{print $1}')
    __hard=$(printf '%s\n' "$__l" | awk '{print $2}')
    __used=$(printf '%s\n' "$__l" | awk '{print $3}')
    if ! k8s_is_number "$__hard" || ! k8s_is_number "$__used" || [ "$__hard" -le 0 ]; then
      continue
    fi
    __pct=$((100 * __used / __hard))
    if [ "$__pct" -ge "$__warn" ]; then
      __bad=$((__bad + 1))
      k8s_check_warn "配额接近上限: $__name pods $__used/$__hard (${__pct}%)"
    fi
  done < <(k8s_kubectl get resourcequota --all-namespaces \
    -o jsonpath='{range .items[*]}{.metadata.namespace}{"/"}{.metadata.name}{" "}{.status.hard.pods}{" "}{.status.used.pods}{"\n"}{end}' 2>/dev/null)

  if [ "$__bad" -eq 0 ]; then
    k8s_check_ok "资源配额使用率正常"
  fi
  return 0
}

# health_api —— apiserver / 核心组件健康
health_api() {
  if ! k8s_cluster_reachable; then
    k8s_check_fail "apiserver 不可达"
    return "$SK_ERR"
  fi
  k8s_check_ok "apiserver 可达"

  local __comp="" __n=0
  while IFS= read -r __comp || [ -n "$__comp" ]; do
    [ -z "$__comp" ] && continue
    __n=$((__n + 1))
    k8s_check_ok "组件: $__comp"
  done < <(k8s_kubectl get componentstatuses --no-headers 2>/dev/null | awk '$2 == "Healthy" {print $1}' )

  if [ "$__n" -eq 0 ]; then
    # 新版本 k8s 已弃用 componentstatuses，退化为看 kube-system 关键 Pod
    local __sys_bad=0 __l=""
    while IFS= read -r __l || [ -n "$__l" ]; do
      [ -z "$__l" ] && continue
      __sys_bad=$((__sys_bad + 1))
      k8s_check_fail "系统组件异常: $__l"
    done < <(k8s_kubectl get pods -n kube-system --no-headers 2>/dev/null \
      | awk '$4 != "Running" && $4 != "Completed" {printf "%s %s\n", $2, $4}')
    if [ "$__sys_bad" -eq 0 ]; then
      k8s_check_ok "kube-system 系统 Pod 全部正常"
    fi
  fi

  # 每节点 kubelet ready
  local __nl="" __kb=0
  while IFS= read -r __nl || [ -n "$__nl" ]; do
    [ -z "$__nl" ] && continue
    __kb=$((__kb + 1))
    k8s_check_fail "kubelet 未就绪: $__nl"
  done < <(k8s_kubectl get nodes --no-headers 2>/dev/null | awk '$2 != "Ready" {print $1}')
  if [ "$__kb" -eq 0 ]; then
    k8s_check_ok "所有节点 kubelet Ready"
  fi
  return 0
}

k8tb_cmd health "集群健康巡检（只读）" "health [all|nodes|pods|pvc|certs|events|quota|api] [-n NS] [--json]" \
  --group "健康与排障" --requires "kubectl" --risk low

help_health() {
  cat <<'EOF'
k8stoolbox health — 集群健康巡检（只读）

用法:
  k8stoolbox health [范围] [选项]

范围:
  all         全量巡检（默认）
  nodes       节点状态与压力
  pods        异常 Pod 与重启次数
  pvc         PVC/PV 绑定状态
  certs       证书有效期
  events      Warning 事件
  quota       资源配额使用率
  api         apiserver 与控制面组件

选项:
  -n, --namespace NS     只巡检该命名空间
  -j, --json             机器可读输出（stdout 只有一行 JSON）

示例:
  k8stoolbox health all                    # 全量
  k8stoolbox health all --json             # JSON 汇总
  k8stoolbox health nodes                  # 只看节点
  k8stoolbox health pods -n prod           # 只看某命名空间

退出码: 0=无故障（可有告警）  1=有 FAIL  3=前置不满足
EOF
}
