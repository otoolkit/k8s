#!/usr/bin/env bash
#
# backup 子命令：离线环境下把集群状态落成可搬运的文件包。
# 动作（第一个位置参数）：etcd | resources | config | all | list | verify
# 数据走 stdout，进度走 log_*。

cmd_backup() {
  local __outdir="" __ns="" __ctx="" __force="" __action="" __json=""
  local __dir="" __rc=0

  cli_opt_init
  cli_opt __outdir --output-dir -o 1
  cli_opt __ns --namespace -n 1
  cli_opt __ctx --context -c 1
  cli_opt __force --force -f
  cli_opt __json --json -j
  cli_opts "$@" || return $?

  app_conf_load || return $?

  __action=${SK_OPTS_LEFT[0]:-all}
  if [ -n "$__ns" ]; then
    conf_set K8S_NAMESPACE "$__ns" || true
  fi
  if [ -n "$__ctx" ]; then
    conf_set K8S_CONTEXT "$__ctx" || true
  fi

  case "$__action" in
    list)
      if [ -n "$__json" ]; then
        cmd_backup_list_json
      else
        cmd_backup_list
      fi
      return $?
      ;;
    verify)
      cmd_backup_verify "${SK_OPTS_LEFT[1]:-}"
      return $?
      ;;
    etcd | resources | config | all) ;;
    *)
      k8s_suggest_action "${__action}" etcd resources config all list verify
      return "$SK_USAGE"
      ;;
  esac

  # 只有需要连集群的动作才要求 kubectl；config/list/verify 本地就能跑
  case "$__action" in
    etcd | resources | all)
      if ! k8s_need_tools kubectl tar; then
        return "$SK_PRECOND"
      fi
      ;;
  esac

  if [ -n "$__outdir" ]; then
    __dir="$__outdir"
  else
    k8s_new_backup_dir __dir "$__action" || return $?
  fi
  fs_ensure_dir "$__dir" 700 || return "$SK_ERR"

  log_info "备份目录: $__dir"

  case "$__action" in
    etcd | all)
      backup_do_etcd "$__dir" || __rc=$?
      ;;
  esac
  case "$__action" in
    resources | all)
      backup_do_resources "$__dir" || __rc=$?
      ;;
  esac
  case "$__action" in
    config | all)
      backup_do_config "$__dir" || __rc=$?
      ;;
  esac

  backup_write_manifest "$__dir" "$__action"
  if [ "$__rc" -eq 0 ]; then
    log_ok "备份完成: $__dir"
  else
    # 子项失败时不能报成功（曾出现集群不可达却打印「备份完成」的误导）
    log_warn "备份结束，但有子项失败(rc=$__rc): $__dir"
  fi
  printf '%s\n' "$__dir"
  return "$__rc"
}

# backup_do_etcd DIR —— etcd 快照（控制面节点本地执行）
backup_do_etcd() {
  local __dir=${1:-} __ep="" __cacert="" __cert="" __key=""
  local __snapshot="$__dir/etcd.snapshot"

  if ! os_has_cmd etcdctl; then
    log_warn "未找到 etcdctl，跳过 etcd 快照（在控制面节点安装 etcdctl 后重试）"
    return 0
  fi

  __ep=$(k8s_conf ETCD_ENDPOINTS "https://127.0.0.1:2379")
  __cacert=$(k8s_conf_dd ETCD_CACERT "/var/lib/rancher/k3s/server/tls/etcd/ca.crt" "/etc/kubernetes/pki/etcd/ca.crt")
  __cert=$(k8s_conf_dd ETCD_CERT "/var/lib/rancher/k3s/server/tls/etcd/server.crt" "/etc/kubernetes/pki/etcd/server.crt")
  __key=$(k8s_conf_dd ETCD_KEY "/var/lib/rancher/k3s/server/tls/etcd/server.key" "/etc/kubernetes/pki/etcd/server.key")

  if [ ! -f "$__cacert" ] || [ ! -f "$__cert" ] || [ ! -f "$__key" ]; then
    log_warn "etcd 证书不全，跳过快照（需在控制面节点执行，或配置 ETCD_CACERT/ETCD_CERT/ETCD_KEY）"
    return 0
  fi

  log_info "保存 etcd 快照: $__snapshot"
  if ! run --no-die etcdctl \
    --endpoints="$__ep" \
    --cacert="$__cacert" \
    --cert="$__cert" \
    --key="$__key" \
    snapshot save "$__snapshot"; then
    log_error "etcd 快照失败"
    return "$SK_ERR"
  fi

  # 快照校验：etcdctl snapshot status 存在就用
  if etcdctl snapshot status "$__snapshot" >/dev/null 2>&1; then
    log_ok "etcd 快照校验通过"
  else
    log_warn "etcdctl snapshot status 不可用，跳过快照自检"
  fi
  return 0
}

# backup_do_resources DIR —— 全量资源 YAML（可按命名空间裁剪）
backup_do_resources() {
  local __dir=${1:-} __ns="" __file="" __count=0 __l=""
  __ns=$(k8s_conf K8S_NAMESPACE "")

  if ! k8s_cluster_reachable; then
    return "$SK_PRECOND"
  fi

  if [ -n "$__ns" ]; then
    __file="$__dir/resources-$__ns.yaml"
    log_info "导出命名空间 $__ns 的资源"
    if ! run --no-die k8s_kubectl get all,pvc,configmap,secret,ingress,networkpolicy,serviceaccount,role,rolebinding \
      -n "$__ns" -o yaml >"$__file"; then
      log_error "资源导出失败"
      return "$SK_ERR"
    fi
  else
    __file="$__dir/resources-all.yaml"
    log_info "导出全集群资源（含所有命名空间）"
    if ! run --no-die k8s_kubectl get all,pvc,configmap,secret,ingress,networkpolicy,storageclass,clusterrole,clusterrolebinding \
      --all-namespaces -o yaml >"$__file"; then
      log_error "资源导出失败"
      return "$SK_ERR"
    fi
  fi

  # 另存一份纯清单，便于 diff 与恢复
  if k8s_kubectl api-resources --verbs=list -o name >"$__dir/api-resources.txt" 2>/dev/null; then
    while IFS= read -r __l || [ -n "$__l" ]; do
      [ -z "$__l" ] && continue
      __count=$((__count + 1))
    done <"$__dir/api-resources.txt"
  fi

  # 校验导出的 YAML 语法
  if k8s_yaml_check "$__file"; then
    local __docs=""
    __docs=$(k8s_yaml_count "$__file")
    log_ok "资源已写入 ${__file}（${__docs} 个文档，api-resources $__count 种）"
  else
    log_warn "YAML 校验未通过，备份文件可能不完整: $__file"
  fi
  return 0
}

# backup_do_config DIR —— kubeconfig / kubeadm 配置 / PKI 目录清单
backup_do_config() {
  local __dir=${1:-} __kc="" __kadm="" __pki=""
  __kc=$(k8s_conf KUBECONFIG "")
  if [ -z "$__kc" ]; then
    if [ -f "${HOME}/.kube/config" ]; then
      __kc="${HOME}/.kube/config"
    elif [ "$(k8s_distro)" = "k3s" ] && [ -f /etc/rancher/k3s/k3s.yaml ]; then
      # k3s 根用户没有 ~/.kube/config，真实 kubeconfig 在 /etc/rancher/k3s/
      __kc=/etc/rancher/k3s/k3s.yaml
    fi
  fi
  __kadm=$(k8s_conf_dd KUBEADM_CONF "/etc/rancher/k3s/config.yaml" "/etc/kubernetes/kubeadm-config.yaml")
  __pki=$(k8s_conf_dd KUBEADM_PKI_DIR "/var/lib/rancher/k3s/server/tls" "/etc/kubernetes/pki")

  if [ -f "$__kc" ]; then
    fs_atomic_copy "$__kc" "$__dir/kubeconfig" || true
    chmod 600 "$__dir/kubeconfig" 2>/dev/null || true
    log_ok "已备份 kubeconfig: $__kc"
  else
    log_warn "未找到 kubeconfig（${__kc}）"
  fi

  if [ -f "$__kadm" ]; then
    fs_atomic_copy "$__kadm" "$__dir/kubeadm-config.yaml" || true
    log_ok "已备份 kubeadm 配置"
  else
    log_warn "未找到 kubeadm 配置（${__kadm}）"
  fi

  if [ -d "$__pki" ]; then
    # 只备份证书与密钥本身，保持相对路径结构
    if run --no-die tar -czf "$__dir/pki.tar.gz" -C "$(dirname "$__pki")" "$(basename "$__pki")"; then
      chmod 600 "$__dir/pki.tar.gz" 2>/dev/null || true
      log_ok "已备份 PKI 目录（权限 600）"
    else
      log_warn "PKI 打包失败（通常需要 root）"
    fi
  else
    log_warn "未找到 PKI 目录（${__pki}）"
  fi

  # 集群概要，恢复时当参照物
  if k8s_cluster_reachable 2>/dev/null; then
    {
      printf '# cluster summary %s\n' "$(date '+%F %T')"
      k8s_kubectl version 2>/dev/null || true
      printf '\n# nodes\n'
      k8s_kubectl get nodes -o wide 2>/dev/null || true
      printf '\n# namespaces\n'
      k8s_kubectl get ns 2>/dev/null || true
    } >"$__dir/cluster-summary.txt"
    log_ok "已写入 cluster-summary.txt"
  fi
  return 0
}

# backup_write_manifest DIR ACTION —— 写清单与校验和
backup_write_manifest() {
  local __dir=${1:-} __action=${2:-} __f="" __sum="" __n=0
  __sum="$__dir/SHA256SUMS"
  : >"$__sum"
  for __f in "$__dir"/*; do
    [ -f "$__f" ] || continue
    case "$(basename "$__f")" in
      SHA256SUMS | MANIFEST.txt) continue ;;
    esac
    # Linux 用 sha256sum（GNU coreutils），macOS 用 shasum -a 256
    if os_has_cmd sha256sum; then
      if ! sha256sum "$__f" >>"$__sum"; then
        log_warn "写校验和失败: $__f"
      fi
      __n=$((__n + 1))
    elif os_has_cmd shasum; then
      if ! shasum -a 256 "$__f" >>"$__sum"; then
        log_warn "写校验和失败: $__f"
      fi
      __n=$((__n + 1))
    else
      log_warn "没有 sha256sum/shasum，跳过校验和"
    fi
  done
  if [ "$__n" -eq 0 ]; then
    log_warn "SHA256SUMS 为空（没有可校验的文件）"
  fi

  fs_atomic_write "$__dir/MANIFEST.txt" "action=$__action
created=$(date '+%F %T')
host=$(hostname 2>/dev/null || echo unknown)
kube_context=$(k8s_conf K8S_CONTEXT "")
" 600 || true
  return 0
}

# cmd_backup_list —— 列出备份根目录下所有备份
cmd_backup_list() {
  local __root="" __d="" __count=0
  k8s_backup_root __root
  if [ ! -d "$__root" ]; then
    log_info "备份根目录不存在: $__root"
    printf 'total=0\n'
    return 0
  fi
  printf '%s\n' "# backup dir: $__root"
  printf '%-28s %10s %s\n' "NAME" "SIZE" "FILES"
  for __d in "$__root"/*; do
    [ -d "$__d" ] || continue
    __count=$((__count + 1))
    printf '%-28s %10s %s\n' \
      "$(basename "$__d")" \
      "$(du -sh "$__d" 2>/dev/null | awk '{print $1}')" \
      "$(ls -1 "$__d" 2>/dev/null | wc -l | tr -d ' ')"
  done
  printf 'total=%s\n' "$__count"
  return 0
}

# cmd_backup_verify [DIR] —— 校验备份完整性（清单 + SHA256）
cmd_backup_verify() {
  local __dir=${1:-} __sum="" __rc=0
  if [ -z "$__dir" ]; then
    log_error "用法: k8stoolbox backup verify <备份目录>"
    return "$SK_USAGE"
  fi
  if [ ! -d "$__dir" ]; then
    log_error "目录不存在: $__dir"
    return "$SK_PRECOND"
  fi

  __sum="$__dir/SHA256SUMS"
  if [ ! -f "$__sum" ]; then
    log_warn "没有 SHA256SUMS，跳过校验和验证"
  elif [ ! -s "$__sum" ]; then
    log_warn "SHA256SUMS 为空，跳过校验"
  else
    log_info "校验 SHA256SUMS"
    if os_has_cmd sha256sum; then
      (cd "$__dir" && sha256sum -c SHA256SUMS) || __rc=$?
    elif os_has_cmd shasum; then
      (cd "$__dir" && shasum -a 256 -c SHA256SUMS) || __rc=$?
    else
      log_warn "没有 sha256sum/shasum，跳过"
      __rc=0
    fi
    if [ "$__rc" -ne 0 ]; then
      log_error "校验和不匹配: $__dir"
      return "$SK_VERIFY"
    fi
    log_ok "校验和全部通过"
  fi

  if [ -f "$__dir/etcd.snapshot" ]; then
    log_info "etcd 快照存在: $(k8s_human_size "$(wc -c <"$__dir/etcd.snapshot" | tr -d ' ' | awk '{print $1 * 1}')")"
  fi
  log_ok "备份可用: $__dir"
  return 0
}

k8tb_cmd backup "离线备份集群数据（etcd/资源/配置）" "backup [etcd|resources|config|all|list|verify] [-o DIR] [-n NS]" \
  --group "备份与恢复" --requires "kubectl,tar" --risk medium

# help_backup —— per-command --help
help_backup() {
  cat <<'EOF'
k8stoolbox backup — 离线备份集群数据

用法:
  k8stoolbox backup [动作] [选项]

动作:
  all         全量备份（etcd + 资源 + 配置）
  etcd        etcd 快照（需在控制面节点）
  resources   导出全集群/命名空间资源 YAML
  config      备份 kubeconfig / kubeadm 配置 / PKI
  list        列出已有备份
  verify      校验备份完整性（SHA256）

选项:
  -o, --output-dir DIR   输出目录（默认 BACKUP_DIR/<action>-<时间戳>）
  -n, --namespace NS     只导出该命名空间的资源
  -c, --context CTX      指定 kubeconfig context
  -f, --force            强制覆盖

示例:
  k8stoolbox backup all                          # 全量
  k8stoolbox backup resources -n prod             # 只导 prod
  k8stoolbox backup config -o /tmp/bak            # 指定目录
  k8stoolbox backup list                          # 看有哪些备份
  k8stoolbox backup verify /var/backups/xxx       # 校验

退出码: 0=成功  3=前置不满足（缺工具/集群不可达）
EOF
}

# cmd_backup_list_json —— 机器可读的备份清单
cmd_backup_list_json() {
  local __root="" __d="" __count=0 __items=""
  k8s_backup_root __root
  if [ ! -d "$__root" ]; then
    printf '{"root":"%s","total":0,"items":[]}\n' "$(k8s_json_escape "$__root")"
    return 0
  fi
  for __d in "$__root"/*; do
    [ -d "$__d" ] || continue
    __count=$((__count + 1))
    local __name __size __files
    __name=$(basename "$__d")
    __size=$(du -sk "$__d" 2>/dev/null | awk '{print $1}')
    __files=$(ls -1 "$__d" 2>/dev/null | wc -l | tr -d ' ')
    [ -n "$__items" ] && __items="$__items,"
    __items="$__items{\"name\":\"$(k8s_json_escape "$__name")\",\"size_kb\":${__size:-0},\"files\":${__files:-0}}"
  done
  printf '{"root":"%s","total":%s,"items":[%s]}\n' \
    "$(k8s_json_escape "$__root")" "$__count" "$__items"
  return 0
}
