#!/usr/bin/env bash
#
# deploy 子命令：离线环境的集群搭建与应用落地。
# 动作：preflight | init | join | addon | app
# 真正执行 kubeadm 的动作默认演练，--apply 才动手。

cmd_deploy() {
  local __action="" __apply="" __yaml="" __token="" __role="" __rc=0

  cli_opt_init
  cli_opt __apply --apply -a
  cli_opt __yaml --file -f 1
  cli_opt __token --token "" 1
  cli_opt __role --role "" 1
  cli_opts "$@" || return $?

  app_conf_load || return $?

  __action=${SK_OPTS_LEFT[0]:-preflight}

  case "$__action" in
    preflight | init | join | addon | app | from-backup) ;;
    *)
      k8s_suggest_action "" preflight init join addon app from-backup
      return "$SK_USAGE"
      ;;
  esac

  # init/join 是高危：--apply 时必须过危险确认
  if [ -n "$__apply" ]; then
    case "$__action" in
      init | join)
        if ! k8s_confirm_danger "deploy $__action --apply" high; then
          log_warn "已取消"
          return 0
        fi
        ;;
    esac
  fi

  case "$__action" in
    preflight)
      deploy_preflight || __rc=$?
      ;;
    init)
      deploy_init "$__apply" || __rc=$?
      ;;
    join)
      deploy_join "$__token" "$__apply" || __rc=$?
      ;;
    addon)
      deploy_addon "$__yaml" "$__apply" || __rc=$?
      ;;
    app)
      deploy_app "$__yaml" "$__apply" || __rc=$?
      ;;
    from-backup)
      deploy_from_backup "${SK_OPTS_LEFT[1]:-}" "$__apply" || __rc=$?
      ;;
  esac
  return "$__rc"
}

# deploy_preflight —— 部署前环境体检（本机视角）
deploy_preflight() {
  local __mp="" __pct="" __warn="" __swp=""
  k8s_check_begin "部署前检查"

  # 操作系统与内核
  if os_has_cmd uname; then
    k8s_check_ok "内核: $(uname -sr)"
  fi

  # 必备工具（k3s 自带 kubelet/kubectl，没有 kubeadm，按发行版检查）
  local __t=""
  local __need="kubectl kubeadm kubelet"
  if [ "$(k8s_distro)" = "k3s" ]; then
    __need="kubectl k3s"
  fi
  for __t in $__need; do
    if os_has_cmd "$__t"; then
      k8s_check_ok "已安装: $__t ($(k8s_tool_version "$__t"))"
    else
      k8s_check_fail "缺少: $__t"
    fi
  done

  # 容器运行时
  if os_has_cmd crictl || os_has_cmd docker || os_has_cmd containerd; then
    k8s_check_ok "容器运行时可用"
  else
    k8s_check_fail "未检测到容器运行时（containerd/docker/crictl）"
  fi

  # swap 必须关（kubeadm 与 k3s 都建议关闭）
  __swp=$(awk '/SwapTotal/ {print $2}' /proc/meminfo 2>/dev/null || echo "")
  if [ -z "$__swp" ]; then
    k8s_check_skip "swap 检查: 读不到 /proc/meminfo（非 Linux？）"
  elif [ "${__swp:-0}" -gt 0 ]; then
    k8s_check_warn "swap 未关闭（建议 swapoff -a 并注释 fstab）"
  else
    k8s_check_ok "swap 已关闭"
  fi

  # 磁盘空间
  __warn=$(k8s_conf HEALTH_DISK_THRESHOLD "85")
  for __mp in / /var /var/lib /var/lib/containerd /var/lib/etcd; do
    [ -d "$__mp" ] || continue
    __pct=$(k8s_percent_used "$__mp")
    if [ -z "$__pct" ]; then
      continue
    fi
    if [ "$__pct" -ge "$__warn" ]; then
      k8s_check_fail "磁盘 ${__mp} 已用 ${__pct}%（阈值 ${__warn}%）"
    else
      k8s_check_ok "磁盘 ${__mp} 已用 ${__pct}%"
    fi
  done

  # 端口占用：6443 / 2379 / 10250
  local __port=""
  for __port in 6443 2379 10250; do
    if net_wait_port localhost "$__port" 1 2>/dev/null; then
      k8s_check_warn "端口 $__port 已被占用"
    else
      k8s_check_ok "端口 $__port 空闲"
    fi
  done

  # 时间同步
  if os_has_cmd timedatectl; then
    if timedatectl show -p NTPSynchronized --value 2>/dev/null | grep -qx yes; then
      k8s_check_ok "时间已同步"
    else
      k8s_check_warn "时间未同步（证书校验会出问题）"
    fi
  else
    k8s_check_skip "时间同步: 无 timedatectl"
  fi

  k8s_check_end
}

# deploy_init APPLY —— kubeadm init（离线镜像已就位）
deploy_init() {
  local __apply=${1:-} __conf="" __pod_cidr=""
  __conf=$(k8s_conf KUBEADM_CONF "/etc/kubernetes/kubeadm-config.yaml")
  __pod_cidr=$(k8s_conf POD_CIDR "10.244.0.0/16")

  if [ "$(k8s_distro)" = "k3s" ]; then
    # k3s 没有 kubeadm init，初始化 = 装二进制 + 起 server；环境差异大，只给步骤
    printf '%s\n' \
      "# k3s 初始化（离线）" \
      "install -m755 k3s /usr/local/bin/k3s" \
      "k3s server --token <节点加入token> &   # 或用配套 install.sh 创建 systemd 单元" \
      "kubectl get nodes                     # Ready 后在工作节点执行 deploy join"
    if [ -z "$__apply" ]; then
      log_warn "演练模式（加 --apply 执行）"
      return 0
    fi
    log_error "k3s 环境不自动执行初始化（各节点安装方式差异大），请按上述步骤手动执行"
    return "$SK_PRECOND"
  fi

  if [ -f "$__conf" ]; then
    log_info "使用配置文件: $__conf"
    if [ -z "$__apply" ]; then
      printf 'kubeadm init --config %s --upload-certs\n' "$__conf"
      log_warn "演练模式（加 --apply 执行）"
      return 0
    fi
  else
    log_info "未找到 ${__conf}，用默认参数（pod CIDR=${__pod_cidr}）"
    if [ -z "$__apply" ]; then
      printf 'kubeadm init --pod-network-cidr %s --upload-certs\n' "$__pod_cidr"
      log_warn "演练模式（加 --apply 执行）"
      return 0
    fi
  fi

  if ! os_has_cmd kubeadm; then
    log_error "本机没有 kubeadm"
    return "$SK_PRECOND"
  fi

  if [ -f "$__conf" ]; then
    run --no-die kubeadm init --config "$__conf" --upload-certs || return "$SK_ERR"
  else
    run --no-die kubeadm init --pod-network-cidr "$__pod_cidr" --upload-certs || return "$SK_ERR"
  fi

  log_ok "kubeadm init 完成"
  printf '%s\n' \
    "# 让普通用户能用 kubectl" \
    "mkdir -p \$HOME/.kube && cp /etc/kubernetes/admin.conf \$HOME/.kube/config && chown \$(id -u):\$(id -g) \$HOME/.kube/config" \
    "# 部署 CNI（离线 yaml）:" \
    "k8stoolbox deploy addon --file /path/to/cni.yaml --apply"
  return 0
}

# deploy_join TOKEN APPLY —— 工作节点加入
deploy_join() {
  local __token=${1:-} __apply=${2:-} __cmd="" __api="" __hash=""
  if [ "$(k8s_distro)" = "k3s" ]; then
    __token=${__token:-$(k8s_conf KUBEADM_TOKEN "")}
    __api=$(k8s_conf KUBEADM_API_SERVER "127.0.0.1:6443")
    printf '%s\n' "# k3s 工作节点加入（离线）" \
      "install -m755 k3s /usr/local/bin/k3s" \
      "k3s agent --server https://${__api} --token ${__token:-<token>}"
    if [ -z "$__apply" ]; then
      log_warn "演练模式（加 --apply 执行）"
      return 0
    fi
    log_error "k3s 环境不自动执行 join，请按上述步骤手动执行"
    return "$SK_PRECOND"
  fi
  if ! os_has_cmd kubeadm; then
    log_error "本机没有 kubeadm"
    return "$SK_PRECOND"
  fi

  if [ -z "$__token" ]; then
    __token=$(k8s_conf KUBEADM_TOKEN "")
  fi
  if [ -z "$__token" ]; then
    log_error "缺少 join token（--token 或配置 KUBEADM_TOKEN）。在控制面执行 kubeadm token create --print-join-command 获取"
    return "$SK_USAGE"
  fi

  __api=$(k8s_conf KUBEADM_API_SERVER "127.0.0.1:6443")
  __hash=$(k8s_conf KUBEADM_CA_HASH "sha256:...")
  __cmd="kubeadm join $__api --token $__token --discovery-token-ca-cert-hash $__hash"

  if [ -z "$__apply" ]; then
    printf '%s\n' "$__cmd"
    log_warn "演练模式（加 --apply 执行）"
    return 0
  fi
  run --no-die kubeadm join "$__api" \
    --token "$__token" \
    --discovery-token-ca-cert-hash "$__hash" || return "$SK_ERR"
  log_ok "节点已加入"
  return 0
}

# deploy_addon FILE APPLY —— 用离线 yaml 装 CNI / metrics 等附加组件
deploy_addon() {
  local __file=${1:-} __apply=${2:-}
  if [ -z "$__file" ]; then
    log_error "用法: k8stoolbox deploy addon --file <yaml> [--apply]"
    return "$SK_USAGE"
  fi
  if [ ! -f "$__file" ]; then
    log_error "文件不存在: $__file"
    return "$SK_PRECOND"
  fi

  # 演练模式：先校验 YAML（不需要集群），再给命令
  if [ -z "$__apply" ]; then
    if ! k8s_yaml_check "$__file"; then
      log_error "YAML 校验失败，拒绝演练"
      return "$SK_VERIFY"
    fi
    local __docs=""
    __docs=$(k8s_yaml_count "$__file")
    printf 'kubectl apply -f %s  # %s 个文档\n' "$__file" "$__docs"
    log_warn "演练模式（加 --apply 执行）"
    return 0
  fi

  # 真执行：校验 YAML + 集群可达
  if ! k8s_yaml_check "$__file"; then
    log_error "YAML 校验失败，拒绝执行"
    return "$SK_VERIFY"
  fi
  if ! k8s_cluster_reachable; then
    return "$SK_PRECOND"
  fi
  if ! run --no-die k8s_kubectl apply -f "$__file"; then
    log_error "apply 失败"
    return "$SK_ERR"
  fi
  log_ok "附加组件已 apply: $__file"
  return 0
}

# deploy_app FILE APPLY —— 部署业务清单并等待就绪
deploy_app() {
  local __file=${1:-} __apply=${2:-} __ns="" __timeout=""
  __ns=$(k8s_conf K8S_NAMESPACE "default")
  __timeout=$(k8s_conf DEPLOY_WAIT_TIMEOUT "180")

  if [ -z "$__file" ]; then
    log_error "用法: k8stoolbox deploy app --file <yaml> [--apply]"
    return "$SK_USAGE"
  fi
  if [ ! -f "$__file" ]; then
    log_error "文件不存在: $__file"
    return "$SK_PRECOND"
  fi

  # 演练模式：先校验 YAML（不需要集群）
  if [ -z "$__apply" ]; then
    if ! k8s_yaml_check "$__file"; then
      log_error "YAML 校验失败，拒绝演练"
      return "$SK_VERIFY"
    fi
    local __docs=""
    __docs=$(k8s_yaml_count "$__file")
    printf 'kubectl apply -n %s -f %s  # %s 个文档\n' "$__ns" "$__file" "$__docs"
    printf 'kubectl wait --for=condition=available --timeout=%ss -n %s deploy --all\n' "$__timeout" "$__ns"
    log_warn "演练模式（加 --apply 执行）"
    return 0
  fi

  # 真执行：校验 YAML + 集群可达
  if ! k8s_yaml_check "$__file"; then
    log_error "YAML 校验失败，拒绝执行"
    return "$SK_VERIFY"
  fi
  if ! k8s_cluster_reachable; then
    return "$SK_PRECOND"
  fi
  if ! run --no-die k8s_kubectl apply -n "$__ns" -f "$__file"; then
    log_error "apply 失败"
    return "$SK_ERR"
  fi

  log_info "等待 Deployment 就绪（最多 ${__timeout}s）"
  if ! run --no-die k8s_kubectl wait --for=condition=available \
    --timeout="${__timeout}s" -n "$__ns" deploy --all; then
    log_warn "等待超时或有 Deployment 未就绪，用 health pods 查看"
    return "$SK_ERR"
  fi
  log_ok "应用已就绪: $__file"
  return 0
}

k8tb_cmd deploy "离线部署（preflight/init/join/addon/app/from-backup）" "deploy [preflight|init|join|addon|app|from-backup] [--file YAML] [--apply]" \
  --group "升级与部署" --requires "kubectl" --risk high

help_deploy() {
  cat <<'EOF'
k8stoolbox deploy — 离线部署

用法:
  k8stoolbox deploy <动作> [选项]

动作:
  preflight    部署前环境体检（工具/磁盘/端口/时间）
  init         kubeadm init（默认演练，--apply 执行）
  join         工作节点加入（需 --token）
  addon        用离线 yaml 装 CNI/metrics 等
  app          部署业务清单并等待就绪
  from-backup  从备份重新部署（预检→还原配置→apply→等就绪）

选项:
  -f, --file YAML        清单文件（addon/app 必填）
  --token TOKEN          join token
  -a, --apply            真正执行（默认演练）

示例:
  k8stoolbox deploy preflight                # 体检
  k8stoolbox deploy init --apply             # 初始化
  k8stoolbox deploy addon --file cni.yaml --apply
  k8stoolbox deploy app --file app.yaml --apply

退出码: 0=成功  3=缺 kubeadm/集群不可达
EOF
}

# deploy_from_backup DIR APPLY —— 从备份重新部署集群
# 流程：预检 → 还原配置 → apply 资源 → 等待就绪
deploy_from_backup() {
  local __dir=${1:-} __apply=${2:-} __rc=0

  if [ -z "$__dir" ] || [ ! -d "$__dir" ]; then
    log_error "备份目录无效: ${__dir:-（未提供）}"
    return "$SK_PRECOND"
  fi

  log_section "从备份重新部署"
  printf '  备份目录: %s\n\n' "$__dir"

  # 1. 预检（复用 restore 的）
  log_info "步骤 1/4: 预检"
  if ! restore_preflight "$__dir"; then
    log_error "预检未通过，拒绝部署"
    return "$SK_PRECOND"
  fi

  # 2. 还原配置
  log_info "步骤 2/4: 还原配置"
  restore_do_config "$__dir" || __rc=$?
  if [ "$__rc" -ne 0 ]; then
    log_error "配置还原失败"
    return "$__rc"
  fi

  # 3. apply 资源
  log_info "步骤 3/4: 应用资源清单"
  if [ -z "$__apply" ]; then
    # 演练：列出会做什么
    local __f="" __docs=0
    for __f in "$__dir"/resources-*.yaml; do
      [ -f "$__f" ] || continue
      __docs=$((__docs + $(k8s_yaml_count "$__f")))
      printf '  kubectl apply -f %s  # %s 个文档\n' "$(basename "$__f")" "$(k8s_yaml_count "$__f")"
    done
    printf '\n'
    log_warn "演练模式（加 --apply 真正执行）"
    return 0
  fi

  if ! restore_do_resources "$__dir" "$__apply"; then
    log_error "资源恢复失败"
    return "$SK_ERR"
  fi

  # 4. 等待就绪
  log_info "步骤 4/4: 等待资源就绪"
  if k8s_cluster_reachable 2>/dev/null; then
    # 等 Deployment 就绪（最多 5 分钟）
    local __timeout=""
    __timeout=$(k8s_conf DEPLOY_WAIT_TIMEOUT "300")
    if run --no-die k8s_kubectl wait --for=condition=available \
      --timeout="${__timeout}s" deploy --all --all-namespaces 2>/dev/null; then
      log_ok "所有 Deployment 就绪"
    else
      log_warn "部分 Deployment 未就绪（用 health pods 查看）"
    fi
  fi

  log_ok "从备份重新部署完成"
  return 0
}
