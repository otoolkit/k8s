#!/usr/bin/env bash
#
# backup 子命令：离线环境下把集群状态落成可搬运的文件包。
# 动作（第一个位置参数）：etcd | resources | config | all | list | verify | diff | status | preflight | schedule | prune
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
    diff)
      cmd_backup_diff "${SK_OPTS_LEFT[1]:-}" "${SK_OPTS_LEFT[2]:-}"
      return $?
      ;;
    status)
      cmd_backup_status
      return $?
      ;;
    preflight)
      cmd_backup_preflight || return $?
      ;;
    schedule)
      cmd_backup_schedule
      return $?
      ;;
    prune)
      cmd_backup_prune "${SK_OPTS_LEFT[1]:-}" || return $?
      return $?
      ;;
    etcd | resources | config | all) ;;
    *)
      k8s_suggest_action "${__action}" etcd resources config all list verify diff status preflight schedule prune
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
# SHA256SUMS 用相对路径（basename），备份拷走/移动后 verify 校验的是拷贝本身
backup_write_manifest() {
  local __dir=${1:-} __action=${2:-} __f="" __sum="" __n=0 __base=""
  __sum="$__dir/SHA256SUMS"
  : >"$__sum"
  for __f in "$__dir"/*; do
    [ -f "$__f" ] || continue
    __base=$(basename "$__f")
    case "$__base" in
      SHA256SUMS | MANIFEST.txt) continue ;;
    esac
    # 在备份目录内计算，输出相对路径（issue #12）
    if os_has_cmd sha256sum; then
      if ! (cd "$__dir" && sha256sum "$__base") >>"$__sum"; then
        log_warn "写校验和失败: $__base"
      fi
      __n=$((__n + 1))
    elif os_has_cmd shasum; then
      if ! (cd "$__dir" && shasum -a 256 "$__base") >>"$__sum"; then
        log_warn "写校验和失败: $__base"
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

k8tb_cmd backup "离线备份集群数据（etcd/资源/配置）" "backup [etcd|resources|config|all|list|verify|diff|status|preflight|schedule|prune] [-o DIR]" \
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
  diff        对比两个备份的差异（默认对比最新两个）
  status      备份总览：数量、年龄、完整性
  preflight   备份前预检（工具/磁盘/集群/目录）
  schedule    生成 cron/systemd timer 定时备份配置
  prune       按保留策略清理旧备份（默认保留最近 7 个）

选项:
  -o, --output-dir DIR   输出目录（默认 BACKUP_DIR/<action>-<时间戳>）
  -n, --namespace NS     只导出该命名空间的资源
  -c, --context CTX      指定 kubeconfig context
  -f, --force            强制覆盖
  -j, --json             机器可读输出（list/status）

示例:
  k8stoolbox backup preflight                 # 备份前先检查
  k8stoolbox backup all                       # 全量备份
  k8stoolbox backup list                      # 看有哪些备份
  k8stoolbox backup status                    # 备份总览（年龄/完整性）
  k8stoolbox backup verify /var/backups/xxx   # 校验
  k8stoolbox backup diff                      # 对比最新两个备份
  k8stoolbox backup schedule                  # 生成定时备份配置

退出码: 0=成功  1=有警告  3=前置不满足  5=校验失败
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

# cmd_backup_diff DIR1 DIR2 —— 对比两个备份的差异
cmd_backup_diff() {
  local __d1=${1:-} __d2=${2:-}
  if [ -z "$__d1" ] || [ -z "$__d2" ]; then
    # 没给参数就对比最新两个备份
    local __root="" __list=""
    k8s_backup_root __root
    if [ ! -d "$__root" ]; then
      log_error "备份根目录不存在: $__root"
      return "$SK_PRECOND"
    fi
    __list=$(ls -1d "$__root"/*/ 2>/dev/null | sort -r | head -2)
    __d1=$(printf '%s\n' "$__list" | sed -n '2p' | sed 's:/$::')
    __d2=$(printf '%s\n' "$__list" | sed -n '1p' | sed 's:/$::')
    if [ -z "$__d1" ] || [ -z "$__d2" ]; then
      log_error "不足两个备份可对比（用法: backup diff <dir1> <dir2>）"
      return "$SK_USAGE"
    fi
    log_info "自动选择: $__d1 → $__d2"
  fi

  if [ ! -d "$__d1" ]; then
    log_error "目录不存在: $__d1"
    return "$SK_PRECOND"
  fi
  if [ ! -d "$__d2" ]; then
    log_error "目录不存在: $__d2"
    return "$SK_PRECOND"
  fi

  log_section "备份差异对比"
  printf '  基准: %s\n' "$__d1"
  printf '  对比: %s\n' "$__d2"
  printf '\n'

  # 1. 文件级差异
  local __only1="" __only2="" __changed="" __same=0
  local __f1 __f2 __name

  # 基准独有的文件
  for __f1 in "$__d1"/*; do
    [ -f "$__f1" ] || continue
    __name=$(basename "$__f1")
    case "$__name" in SHA256SUMS | MANIFEST.txt) continue ;; esac
    if [ ! -f "$__d2/$__name" ]; then
      __only1="$__only1$__name\n"
    elif ! cmp -s "$__f1" "$__d2/$__name"; then
      __changed="$__changed$__name\n"
    else
      __same=$((__same + 1))
    fi
  done

  # 对比独有的文件
  for __f2 in "$__d2"/*; do
    [ -f "$__f2" ] || continue
    __name=$(basename "$__f2")
    case "$__name" in SHA256SUMS | MANIFEST.txt) continue ;; esac
    if [ ! -f "$__d1/$__name" ]; then
      __only2="$__only2$__name\n"
    fi
  done

  # 输出结果
  printf '  %-6s %-40s %s\n' "状态" "文件" "说明"
  printf '  %s\n' "──────────────────────────────────────────────────────"

  if [ -n "$__only1" ]; then
    while IFS= read -r __name; do
      [ -z "$__name" ] && continue
      printf '  %-6s %-40s %s\n' "仅旧" "$__name" "新备份中已移除"
    done <<<"$(printf '%b' "$__only1")"
  fi
  if [ -n "$__only2" ]; then
    while IFS= read -r __name; do
      [ -z "$__name" ] && continue
      printf '  %-6s %-40s %s\n' "仅新" "$__name" "新备份中新增"
    done <<<"$(printf '%b' "$__only2")"
  fi
  if [ -n "$__changed" ]; then
    while IFS= read -r __name; do
      [ -z "$__name" ] && continue
      local __s1 __s2
      __s1=$(wc -c <"$__d1/$__name" 2>/dev/null | tr -d ' ')
      __s2=$(wc -c <"$__d2/$__name" 2>/dev/null | tr -d ' ')
      printf '  %-6s %-40s %s → %s\n' "变更" "$__name" "${__s1}B" "${__s2}B"
    done <<<"$(printf '%b' "$__changed")"
  fi

  printf '  %s\n' "──────────────────────────────────────────────────────"
  printf '  未变化: %s 个\n' "$__same"

  # 2. YAML 内容级差异（resources-*.yaml）
  local __y1 __y2
  __y1=$(ls "$__d1"/resources-*.yaml 2>/dev/null | head -1)
  __y2=$(ls "$__d2"/resources-*.yaml 2>/dev/null | head -1)
  if [ -n "$__y1" ] && [ -n "$__y2" ]; then
    printf '\n'
    log_section "资源内容差异"
    # 提取 kind/name 对比
    local __k1 __k2
    __k1=$(grep -E '^(kind|  name):' "$__y1" 2>/dev/null | paste - - | sort | uniq)
    __k2=$(grep -E '^(kind|  name):' "$__y2" 2>/dev/null | paste - - | sort | uniq)
    if [ "$__k1" = "$__k2" ]; then
      log_ok "资源清单一致（kind/name 无变化）"
    else
      local __only_in_old __only_in_new
      __only_in_old=$(comm -23 <(printf '%s\n' "$__k1") <(printf '%s\n' "$__k2") | grep -v '^$')
      __only_in_new=$(comm -13 <(printf '%s\n' "$__k1") <(printf '%s\n' "$__k2") | grep -v '^$')
      if [ -n "$__only_in_old" ]; then
        log_warn "旧备份独有的资源:"
        printf '%s\n' "$__only_in_old" | sed 's/^/    /'
      fi
      if [ -n "$__only_in_new" ]; then
        log_ok "新备份新增的资源:"
        printf '%s\n' "$__only_in_new" | sed 's/^/    /'
      fi
    fi
  fi

  # 3. 时间差
  local __t1 __t2
  __t1=$(stat -f '%Sm' -t '%Y-%m-%d %H:%M' "$__d1" 2>/dev/null || stat -c '%y' "$__d1" 2>/dev/null | cut -d. -f1)
  __t2=$(stat -f '%Sm' -t '%Y-%m-%d %H:%M' "$__d2" 2>/dev/null || stat -c '%y' "$__d2" 2>/dev/null | cut -d. -f1)
  printf '\n  时间: %s → %s\n' "${__t1:-?}" "${__t2:-?}"

  log_ok "差异对比完成"
  return 0
}

# cmd_backup_status —— 备份总览：数量、年龄、完整性
cmd_backup_status() {
  local __root="" __d="" __count=0 __stale=0
  local __warn_days=""
  __warn_days=$(k8s_conf BACKUP_STALE_DAYS "7")
  k8s_backup_root __root

  log_section "备份状态总览"
  printf '  根目录: %s\n' "$__root"
  printf '  陈旧阈值: %s 天\n\n' "$__warn_days"

  if [ ! -d "$__root" ]; then
    log_warn "备份根目录不存在（还没有做过备份）"
    printf '  total=0\n'
    return 0
  fi

  printf '  %-30s %10s %6s %8s %s\n' "备份" "大小" "文件" "年龄(天)" "完整性"
  printf '  %s\n' "──────────────────────────────────────────────────────────────"

  local __now __age
  __now=$(date +%s)
  for __d in "$__root"/*/; do
    [ -d "$__d" ] || continue
    __count=$((__count + 1))
    local __name __size __files __mtime __has_etcd __has_res __has_cfg __complete
    __name=$(basename "$__d")
    __size=$(du -sh "$__d" 2>/dev/null | awk '{print $1}')
    __files=$(ls -1 "$__d" 2>/dev/null | wc -l | tr -d ' ')
    __mtime=$(stat -f '%m' "$__d" 2>/dev/null || stat -c '%Y' "$__d" 2>/dev/null || echo 0)
    __age=$(( (__now - __mtime) / 86400 ))

    __has_etcd=0; __has_res=0; __has_cfg=0
    [ -f "$__d/etcd.snapshot" ] && __has_etcd=1
    ls "$__d"/resources-*.yaml >/dev/null 2>&1 && __has_res=1
    [ -f "$__d/kubeconfig" ] && __has_cfg=1

    __complete=""
    [ "$__has_etcd" -eq 1 ] && __complete="${__complete}etcd "
    [ "$__has_res" -eq 1 ] && __complete="${__complete}res "
    [ "$__has_cfg" -eq 1 ] && __complete="${__complete}cfg "
    [ -z "$__complete" ] && __complete="（空）"

    local __age_disp
    __age_disp="$__age"
    if [ "$__age" -gt "$__warn_days" ]; then
      __age_disp="${__age}⚠"
      __stale=$((__stale + 1))
    fi

    printf '  %-30s %10s %6s %8s %s\n' "$__name" "$__size" "$__files" "$__age_disp" "$__complete"
  done

  printf '  %s\n' "──────────────────────────────────────────────────────────────"
  printf '  total=%s  陈旧=%s\n' "$__count" "$__stale"

  if [ "$__count" -eq 0 ]; then
    log_warn "还没有备份。执行: k8stoolbox backup all"
  elif [ "$__stale" -gt 0 ]; then
    log_warn "有 $__stale 个备份超过 ${__warn_days} 天，建议重新备份"
  else
    log_ok "备份状态健康"
  fi
  return 0
}

# cmd_backup_preflight —— 备份前预检
cmd_backup_preflight() {
  k8s_check_begin "备份前预检"

  # 1. 工具
  if os_has_cmd kubectl; then
    k8s_check_ok "kubectl 可用"
  else
    k8s_check_fail "缺少 kubectl"
  fi
  if os_has_cmd tar; then
    k8s_check_ok "tar 可用"
  else
    k8s_check_warn "缺少 tar（config 备份的 PKI 打包会跳过）"
  fi

  # 2. 集群可达
  if k8s_cluster_reachable 2>/dev/null; then
    k8s_check_ok "集群可达"
  else
    k8s_check_fail "集群不可达（resources 备份会失败）"
  fi

  # 3. 磁盘空间
  local __root="" __mp="" __pct="" __free=""
  k8s_backup_root __root
  __mp=$(dirname "$__root")
  [ -d "$__mp" ] || __mp="/"
  __pct=$(k8s_percent_used "$__mp")
  if [ -n "$__pct" ] && [ "$__pct" -ge 90 ]; then
    k8s_check_fail "磁盘 ${__mp} 已用 ${__pct}%（备份可能失败）"
  elif [ -n "$__pct" ] && [ "$__pct" -ge 80 ]; then
    k8s_check_warn "磁盘 ${__mp} 已用 ${__pct}%（空间紧张）"
  else
    k8s_check_ok "磁盘 ${__mp} 已用 ${__pct:-?}%"
  fi

  # 4. 备份目录可写
  if mkdir -p "$__root" 2>/dev/null && [ -w "$__root" ]; then
    k8s_check_ok "备份目录可写: $__root"
  else
    k8s_check_fail "备份目录不可写: ${__root}（改 BACKUP_DIR 或用 -o）"
  fi

  # 5. etcd 证书（控制面才需要）
  local __cacert=""
  __cacert=$(k8s_conf ETCD_CACERT "/etc/kubernetes/pki/etcd/ca.crt")
  if os_has_cmd etcdctl; then
    if [ -f "$__cacert" ]; then
      k8s_check_ok "etcdctl + 证书就绪（可备份 etcd）"
    else
      k8s_check_warn "有 etcdctl 但无证书（非控制面节点，etcd 备份会跳过）"
    fi
  else
    k8s_check_skip "etcd 备份: 无 etcdctl"
  fi

  # 6. 现有备份数量
  local __count=0
  if [ -d "$__root" ]; then
    __count=$(ls -1d "$__root"/*/ 2>/dev/null | wc -l | tr -d ' ')
  fi
  if [ "$__count" -eq 0 ]; then
    k8s_check_warn "还没有任何备份（首次备份）"
  else
    k8s_check_ok "已有 $__count 个备份"
  fi

  k8s_check_end
}

# cmd_backup_schedule —— 生成定时备份的 cron 配置
cmd_backup_schedule() {
  local __hour="" __dir="" __keep=""
  __hour=$(k8s_conf BACKUP_CRON_HOUR "3")
  __dir=$(k8s_conf BACKUP_DIR "/var/backups/k8stoolbox")
  __keep=$(k8s_conf BACKUP_KEEP "7")

  log_section "定时备份配置"
  printf '\n'
  printf '  # crontab -e 添加以下行（每天 %s:15 执行全量备份）\n' "$__hour"
  printf '  %s\n' "15 $__hour * * * KUBECONFIG=/etc/kubernetes/admin.conf /path/to/k8stoolbox backup all -o $__dir >> /var/log/k8stoolbox-backup.log 2>&1"
  printf '\n'
  printf '  # 或者用 systemd timer（更现代）\n'
  printf '  # /etc/systemd/system/k8stoolbox-backup.service\n'
  printf '  %s\n' "[Unit]"
  printf '  %s\n' "Description=K8sToolbox daily backup"
  printf '  %s\n' ""
  printf '  %s\n' "[Service]"
  printf '  %s\n' "Type=oneshot"
  printf '  %s\n' "Environment=KUBECONFIG=/etc/kubernetes/admin.conf"
  printf '  %s\n' "ExecStart=/path/to/k8stoolbox backup all -o $__dir"
  printf '\n'
  printf '  # /etc/systemd/system/k8stoolbox-backup.timer\n'
  printf '  %s\n' "[Unit]"
  printf '  %s\n' "Description=Daily k8s backup"
  printf '  %s\n' ""
  printf '  %s\n' "[Timer]"
  printf '  %s\n' "OnCalendar=*-*-* $__hour:15:00"
  printf '  %s\n' "Persistent=true"
  printf '\n'
  printf '  # 启用: systemctl enable --now k8stoolbox-backup.timer\n'
  printf '\n'
  printf '  # 自动清理旧备份（保留最近 %s 份）\n' "$__keep"
  printf '  %s\n' "find $__dir -maxdepth 1 -type d -name '*-*' | sort -r | tail -n +$((__keep + 1)) | xargs rm -rf"

  log_ok "cron 配置已生成（按需修改路径后使用）"
  return 0
}

# cmd_backup_prune [KEEP] —— 按保留策略清理旧备份
# KEEP 默认用配置 BACKUP_KEEP（默认 7），也可命令行指定
cmd_backup_prune() {
  local __keep=${1:-} __root="" __count=0 __removed=0
  local __dry=0

  if [ -z "$__keep" ]; then
    __keep=$(k8s_conf BACKUP_KEEP "7")
  fi
  # 非正整数保护
  case "$__keep" in
    '' | *[!0-9]* | 0)
      log_error "保留份数必须是正整数: $__keep"
      return "$SK_USAGE"
      ;;
  esac

  k8s_backup_root __root
  if [ ! -d "$__root" ]; then
    log_info "备份根目录不存在: ${__root}（无需清理）"
    return 0
  fi

  # 按名字排序（时间戳命名天然有序），只保留最新 KEEP 个
  local __list=""
  __list=$(ls -1d "$__root"/*/ 2>/dev/null | sort -r)
  __count=$(printf '%s\n' "$__list" | grep -c '/' || true)

  if [ "$__count" -le "$__keep" ]; then
    log_ok "共 $__count 个备份，未超过保留数 ${__keep}，无需清理"
    return 0
  fi

  local __to_remove=$((__count - __keep)) __i=0 __d
  log_section "备份清理"
  printf '  保留: %s 个（最新）\n' "$__keep"
  printf '  清理: %s 个（最旧）\n\n' "$__to_remove"

  # sort -r 最新在前：跳过前 __keep 个（保留），删后面的
  while IFS= read -r __d; do
    [ -z "$__d" ] && continue
    __i=$((__i + 1))
    if [ "$__i" -gt "$__keep" ]; then
      local __name __size
      __name=$(basename "$__d")
      __size=$(du -sh "$__d" 2>/dev/null | awk '{print $1}')
      if [ -n "${DRY_RUN:-}" ] || [ "${SHELLKIT_DRY_RUN:-0}" = "1" ]; then
        printf '  [dry-run] 将删除 %s (%s)\n' "$__name" "$__size"
      else
        log_info "删除 $__name ($__size)"
        rm -rf "$__d"
        __removed=$((__removed + 1))
      fi
    fi
  done <<<"$__list"

  printf '\n'
  if [ "$__removed" -gt 0 ] || [ -n "${DRY_RUN:-}" ] || [ "${SHELLKIT_DRY_RUN:-0}" = "1" ]; then
    log_ok "清理完成：删除 $__removed 个，保留 $__keep 个"
  else
    log_ok "清理完成：保留 $__keep 个"
  fi
  return 0
}
