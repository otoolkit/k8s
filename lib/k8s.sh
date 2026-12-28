#!/usr/bin/env bash
#
# K8sToolbox 共享层：配置解析、kubectl 包装、检查项记账、目录约定。
# 约定（与 shellkit 一致）：
#   - stdout 只给数据；进度与结论说明走 log_*（stderr）
#   - 出参用 printf -v，不直接改调用方变量
#   - Bash 3.2 兼容：禁 declare -A / local -n / mapfile / ${v^^} / [[ -v ]]
#   - 空数组遍历写成 ${arr[@]+"${arr[@]}"}

# ---------- 常量 ----------

# 检查项状态词（人类模式下打印的前缀）
K8S_ST_OK=" OK "
K8S_ST_WARN="WARN"
K8S_ST_FAIL="FAIL"
K8S_ST_SKIP="SKIP"

# ---------- 配置取值（显式参数 > 环境变量 > 配置文件 > 默认值）----------

# k8s_conf KEY DEFAULT —— 取值并去掉首尾空白
k8s_conf() {
  local __key=${1:-} __default=${2:-} __raw=""
  __raw=$(conf_get_any "$__key" "$__default")
  str_trim __raw
  printf '%s\n' "$__raw"
}

# k8s_distro —— 本机 Kubernetes 发行版：k3s | kubeadm | unknown。
# 判定顺序：环境变量 K8S_DISTRO 显式覆盖 > 本机痕迹（结果缓存一次）。
# k3s 与 kubeadm 的证书/etcd/kubeconfig 路径完全不同，发行版相关的
# 默认值必须走 k8s_conf_dd，不能各自硬编码。
k8s_distro() {
  if [ -n "${K8S_DISTRO:-}" ]; then
    printf '%s\n' "$K8S_DISTRO"
    return 0
  fi
  if [ -n "${_k8tb_distro+x}" ]; then
    printf '%s\n' "$_k8tb_distro"
    return 0
  fi
  local __d=unknown
  if [ -d /var/lib/rancher/k3s ] || [ -x /usr/local/bin/k3s ] || [ -x /usr/bin/k3s ]; then
    __d=k3s
  elif [ -d /etc/kubernetes ]; then
    __d=kubeadm
  fi
  _k8tb_distro=$__d
  printf '%s\n' "$__d"
}

# k8s_conf_dd KEY K3S_DEFAULT KUBEADM_DEFAULT —— 按发行版选默认值的配置读取。
# 取值优先级不变（显式参数 > 环境变量 > 配置文件），只有“默认值”随发行版变。
# unknown 保持 kubeadm 默认值，行为向后兼容。
k8s_conf_dd() {
  local __key=${1:-} __k3s=${2:-} __km=${3:-}
  if [ "$(k8s_distro)" = "k3s" ]; then
    k8s_conf "$__key" "$__k3s"
  else
    k8s_conf "$__key" "$__km"
  fi
}

# k8s_context_args OUTVAR —— kubectl 需要的全局参数（--context / --kubeconfig）
# 出参是一个按空格分隔的参数串；为空表示什么都不加。
k8s_context_args() {
  local __tgt=${1:-} __ctx="" __cfg="" __res=""
  if [ -z "$__tgt" ]; then
    return "$SK_USAGE"
  fi
  __ctx=$(k8s_conf K8S_CONTEXT "")
  __cfg=$(k8s_conf KUBECONFIG "")
  # k3s 主机根用户的 kubeconfig 固定在 /etc/rancher/k3s/k3s.yaml，
  # 不会出现在 ~/.kube/config 里；未显式配置时自动发现，否则
  # 在 k3s 节点上裸跑会误报“集群不可达”。
  if [ -z "$__cfg" ] && [ "$(k8s_distro)" = "k3s" ] && [ -f /etc/rancher/k3s/k3s.yaml ]; then
    __cfg=/etc/rancher/k3s/k3s.yaml
  fi
  if [ -n "$__cfg" ]; then
    __res="--kubeconfig $__cfg"
  fi
  if [ -n "$__ctx" ]; then
    __res="$__res --context $__ctx"
  fi
  str_trim __res
  printf -v "$__tgt" '%s' "$__res"
  return 0
}

# k8s_kubectl [KUBECTL_ARGS...] —— 带上 context/kubeconfig 跑 kubectl
k8s_kubectl() {
  local __g="" __g_args=() __a="" __has_rt=0
  k8s_context_args __g
  if [ -n "$__g" ]; then
    # shellcheck disable=SC2206
    __g_args=($__g)
  fi
  # 统一超时（issue#14）：宿主机 kubeconfig 指向打不通的 context（隧道黑洞）时，
  # 每个 kubectl 调用都可能干等 TCP 超时几分钟；调用点没显式给
  # --request-timeout 就注入默认值（K8S_CMD_TIMEOUT，默认 10s）
  for __a in "$@"; do
    case "$__a" in
      --request-timeout*) __has_rt=1 ;;
    esac
  done
  if [ "$__has_rt" -eq 0 ]; then
    set -- --request-timeout="${K8S_CMD_TIMEOUT:-10s}" "$@"
  fi
  # --verbose 时把每次 kubectl 调用打到**入口 stderr**（fd9，见 lib/app.sh）：
  # 调用点的 2>/dev/null、>file 2>&1 只影响 fd2，既不会吞掉 debug、
  # 也不会把 [DEBUG] 行写进 diag 的产物文件（issue#2）
  if [ -n "${K8TB_DEBUG_FD:-}" ]; then
    log_debug "kubectl${__g:+ $__g} $*" 2>&"$K8TB_DEBUG_FD"
  else
    log_debug "kubectl${__g:+ $__g} $*"
  fi
  kubectl ${__g_args[@]+"${__g_args[@]}"} "$@"
}

# k8s_ns_flag OUTVAR —— 命名空间参数串（-n NS）；未配置则为空
k8s_ns_flag() {
  local __tgt=${1:-} __ns=""
  if [ -z "$__tgt" ]; then
    return "$SK_USAGE"
  fi
  __ns=$(k8s_conf K8S_NAMESPACE "")
  if [ -n "$__ns" ]; then
    printf -v "$__tgt" '%s' "-n $__ns"
  else
    printf -v "$__tgt" '%s' ""
  fi
  return 0
}

# ---------- 前置检查 ----------

# k8s_need_tools TOOL... —— 缺任何一个返回 SK_PRECOND，列出缺哪些
k8s_need_tools() {
  local __missing="" __t=""
  for __t in "$@"; do
    if ! os_has_cmd "$__t"; then
      __missing="$__missing $__t"
    fi
  done
  if [ -n "$__missing" ]; then
    log_error "缺少工具:${__missing}（离线环境请先安装后重试）"
    return "$SK_PRECOND"
  fi
  return 0
}

# k8s_need_kubectl —— 常用组合
k8s_need_kubectl() {
  k8s_need_tools kubectl
}

# ---------- etcd 工具箱委托 ----------

# k8s_etcd_toolbox_load —— 按需加载同族 etcd 工具箱基础层。
# 只在真正需要 etcd 能力的函数里调用，不放进 bootstrap 强加载。
# 解析链（use_toolbox）：<K8TB_ROOT>/../etcd → vendor/etcd → ~/.local/share/etcd
# → /usr/local/share/etcd。未安装返回 SK_PRECOND。
k8s_etcd_toolbox_load() {
  if declare -F etcd_snapshot_save >/dev/null 2>&1; then
    return 0
  fi
  if ! use_toolbox etcd "${K8TB_ROOT:-$PWD}" >/dev/null 2>&1; then
    return "$SK_PRECOND"
  fi
  return 0
}

# k8s_etcd_settings —— 读取 k8s 的 ETCD_* 配置并解析发行版默认证书路径。
# 出参全局：K8S_ETCD_ENDPOINTS / K8S_ETCD_CACERT / K8S_ETCD_CERT / K8S_ETCD_KEY。
# Kubernetes 现场约定留在 k8s；解析结果显式传给 etcd 工具箱 API。
k8s_etcd_settings() {
  # 这些全局出参供 commands/*.sh 使用，shellcheck 单文件扫描看不到调用方。
  # shellcheck disable=SC2034
  K8S_ETCD_ENDPOINTS=$(k8s_conf ETCD_ENDPOINTS "https://127.0.0.1:2379")
  # shellcheck disable=SC2034
  K8S_ETCD_CACERT=$(k8s_conf_dd ETCD_CACERT "/var/lib/rancher/k3s/server/tls/etcd/ca.crt" "/etc/kubernetes/pki/etcd/ca.crt")
  # shellcheck disable=SC2034
  K8S_ETCD_CERT=$(k8s_conf_dd ETCD_CERT "/var/lib/rancher/k3s/server/tls/etcd/server.crt" "/etc/kubernetes/pki/etcd/server.crt")
  # shellcheck disable=SC2034
  K8S_ETCD_KEY=$(k8s_conf_dd ETCD_KEY "/var/lib/rancher/k3s/server/tls/etcd/server.key" "/etc/kubernetes/pki/etcd/server.key")
  return 0
}

# k8s_cluster_reachable —— apiserver 可达性；不可达返回 SK_PRECOND
# 进程内缓存（issue#14）：health all 的每个检查、菜单 banner 的每轮重绘都会探测，
# 黑洞 context 下每次 10s+；同一进程只探一次，结果存 _K8TB_REACHABLE（1/0）
k8s_cluster_reachable() {
  case "${_K8TB_REACHABLE:-}" in
    1) return 0 ;;
    0) return "$SK_PRECOND" ;;
  esac
  if ! k8s_need_kubectl; then
    _K8TB_REACHABLE=0
    return "$SK_PRECOND"
  fi
  if ! run --no-die k8s_kubectl version >/dev/null 2>&1; then
    log_error "无法连接集群（检查 KUBECONFIG / K8S_CONTEXT / 网络）"
    _K8TB_REACHABLE=0
    return "$SK_PRECOND"
  fi
  _K8TB_REACHABLE=1
  return 0
}

# ---------- 路径与时间 ----------

# k8s_ts —— 时间戳（备份目录名用）
k8s_ts() {
  date +%Y%m%d%H%M%S
}

# k8s_file_mtime FILE —— 文件/目录的 Unix 修改时间（秒）。
# GNU stat -c 与 BSD/macOS stat -f 分开尝试：GNU 的 stat -f 是 --file-system，
# 会把 `File: "..."` 打到 stdout（即使退出码非 0），混进 $(... || ...) 的结果。
k8s_file_mtime() {
  local __f=${1:-} __m=""
  [ -n "$__f" ] || return 1
  __m=$(stat -c '%Y' "$__f" 2>/dev/null) || __m=$(stat -f '%m' "$__f" 2>/dev/null) || return 1
  case "$__m" in
    '' | *[!0-9]*) return 1 ;;
  esac
  printf '%s\n' "$__m"
}

# k8s_file_mtime_human FILE —— "YYYY-MM-DD HH:MM[:SS]"（备份 diff 展示用）
k8s_file_mtime_human() {
  local __f=${1:-} __t=""
  [ -n "$__f" ] || return 1
  __t=$(stat -c '%y' "$__f" 2>/dev/null) || __t=$(stat -f '%Sm' -t '%Y-%m-%d %H:%M' "$__f" 2>/dev/null) || return 1
  __t=${__t%%.*}
  __t=${__t% +*}
  printf '%s\n' "$__t"
}

# k8s_backup_root OUTVAR —— 备份根目录（默认 /var/backups/k8stoolbox）
k8s_backup_root() {
  local __tgt=${1:-} __d=""
  if [ -z "$__tgt" ]; then
    return "$SK_USAGE"
  fi
  __d=$(k8s_conf BACKUP_DIR "/var/backups/k8stoolbox")
  printf -v "$__tgt" '%s' "$__d"
  return 0
}

# k8s_collect_root OUTVAR —— 收集产物根目录（默认 /var/tmp/k8stoolbox）
k8s_collect_root() {
  local __tgt=${1:-} __d=""
  if [ -z "$__tgt" ]; then
    return "$SK_USAGE"
  fi
  __d=$(k8s_conf COLLECT_DIR "/var/tmp/k8stoolbox")
  printf -v "$__tgt" '%s' "$__d"
  return 0
}

# k8s_new_backup_dir OUTVAR [TAG] —— 建一个 <root>/<TAG>-<ts> 并把路径写进 OUTVAR
k8s_new_backup_dir() {
  local __tgt=${1:-} __tag=${2:-backup} __root="" __dir=""
  if [ -z "$__tgt" ]; then
    return "$SK_USAGE"
  fi
  k8s_backup_root __root
  __dir="$__root/$__tag-$(k8s_ts)"
  fs_ensure_dir "$__dir" 700 || return "$SK_ERR"
  printf -v "$__tgt" '%s' "$__dir"
  return 0
}

# ---------- 检查项记账 ----------
# 内部计数器以 K8S_CHK_ 前缀暴露，仅供 k8s_check_* 自身读写；
# 调用方只用 k8s_check_begin / _ok / _warn / _fail / _skip / _end 这一组。

k8s_check_begin() {
  local __title=${1:-检查}
  K8S_CHK_OK=0
  K8S_CHK_WARN=0
  K8S_CHK_FAIL=0
  K8S_CHK_SKIP=0
  K8S_CHK_TITLE="$__title"
  log_section "$__title"
  return 0
}

# k8s_check_note STATE TEXT —— 记一条并打印到 stdout（报告本身就是数据）
# 彩色：尊重 shellkit 的 SHELLKIT_COLOR（auto/on/off），NO_COLOR 环境变量也认
k8s_check_note() {
  local __state=${1:-} __text=${2:-} __label="" __color="" __reset=""
  if [ "${SK_COLOR_ON:-0}" = "1" ]; then
    __reset=$'\033[0m'
  fi
  case "$__state" in
    ok)
      K8S_CHK_OK=$((${K8S_CHK_OK:-0} + 1))
      __label="$K8S_ST_OK"
      [ "${SK_COLOR_ON:-0}" = "1" ] && __label=$'\033[1;32m'"$__label"$__reset
      ;;
    warn)
      K8S_CHK_WARN=$((${K8S_CHK_WARN:-0} + 1))
      __label="$K8S_ST_WARN"
      [ "${SK_COLOR_ON:-0}" = "1" ] && __label=$'\033[1;33m'"$__label"$__reset
      ;;
    fail)
      K8S_CHK_FAIL=$((${K8S_CHK_FAIL:-0} + 1))
      __label="$K8S_ST_FAIL"
      [ "${SK_COLOR_ON:-0}" = "1" ] && __label=$'\033[1;31m'"$__label"$__reset
      ;;
    skip)
      K8S_CHK_SKIP=$((${K8S_CHK_SKIP:-0} + 1))
      __label="$K8S_ST_SKIP"
      [ "${SK_COLOR_ON:-0}" = "1" ] && __label=$'\033[1;36m'"$__label"$__reset
      ;;
    *)
      __label="[????]"
      ;;
  esac
  printf '[%s] %s\n' "$__label" "$__text"
  return 0
}

k8s_check_ok() { k8s_check_note ok "${1:-}"; }
k8s_check_warn() { k8s_check_note warn "${1:-}"; }
k8s_check_fail() { k8s_check_note fail "${1:-}"; }
k8s_check_skip() { k8s_check_note skip "${1:-}"; }

# k8s_check_end —— 打印汇总行；有 FAIL 返回 SK_ERR，只有 WARN 返回 SK_OK
# （告警不阻断巡检脚本的退出码语义：0=可接受，1=有故障需要处理）
k8s_check_end() {
  local __ok_c="" __warn_c="" __fail_c="" __reset=""
  if [ "${SK_COLOR_ON:-0}" = "1" ]; then
    __reset=$'\033[0m'
    __ok_c=$'\033[1;32m'
    __warn_c=$'\033[1;33m'
    __fail_c=$'\033[1;31m'
  fi
  printf '%s\n' "----- ${K8S_CHK_TITLE:-检查} 汇总: ${__ok_c}ok=${K8S_CHK_OK:-0}${__reset} ${__warn_c}warn=${K8S_CHK_WARN:-0}${__reset} ${__fail_c}fail=${K8S_CHK_FAIL:-0}${__reset} skip=${K8S_CHK_SKIP:-0} -----"
  if [ "${K8S_CHK_FAIL:-0}" -gt 0 ]; then
    return "$SK_ERR"
  fi
  return 0
}

# k8s_check_summary_json —— 把本轮检查结果以单行 JSON 输出（stdout）
k8s_check_summary_json() {
  printf '{"title":"%s","ok":%s,"warn":%s,"fail":%s,"skip":%s}\n' \
    "$(k8s_json_escape "${K8S_CHK_TITLE:-}")" \
    "${K8S_CHK_OK:-0}" "${K8S_CHK_WARN:-0}" \
    "${K8S_CHK_FAIL:-0}" "${K8S_CHK_SKIP:-0}"
  return 0
}

# ---------- 小工具 ----------

# k8s_json_escape STR —— JSON 字符串转义（只处理控制字符、反斜杠与引号）
k8s_json_escape() {
  local __s=${1:-}
  __s=$(printf '%s' "$__s" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\n\t' '  ')
  printf '%s' "$__s"
}

# k8s_count_lines —— 从 stdin 数行数，空输入算 0
k8s_count_lines() {
  local __n=0 __l=""
  while IFS= read -r __l || [ -n "$__l" ]; do
    __n=$((__n + 1))
  done
  printf '%s\n' "$__n"
  return 0
}

# k8s_have_line TEXT —— stdin 里有没有完全匹配 TEXT 的行（0=有）
k8s_have_line() {
  local __want=${1:-} __l=""
  while IFS= read -r __l || [ -n "$__l" ]; do
    if [ "$__l" = "$__want" ]; then
      return 0
    fi
  done
  return 1
}

# k8s_is_number V —— 是十进制数字返回 0
k8s_is_number() {
  case "${1:-}" in
    '' | *[!0-9]*) return 1 ;;
    *) return 0 ;;
  esac
}

# k8s_tool_version CMD —— 工具版本号（kubectl/kubeadm 等各家参数不一致，逐个试）
k8s_tool_version() {
  local __c=${1:-} __line=""
  if [ -z "$__c" ] || ! os_has_cmd "$__c"; then
    printf '\n'
    return 1
  fi
  __line=$("$__c" --version 2>/dev/null | head -1)
  if [ -z "$__line" ]; then
    __line=$("$__c" version --client 2>/dev/null | head -1)
  fi
  if [ -z "$__line" ]; then
    __line=$("$__c" -v 2>/dev/null | head -1)
  fi
  printf '%s\n' "${__line:-?}"
  return 0
}

# k8s_percent_used MOUNTPOINT —— 磁盘已用百分比（整数）；取不到输出空
k8s_percent_used() {
  local __mp=${1:-} __p=""
  __p=$(df -P "$__mp" 2>/dev/null | awk 'NR==2 {gsub(/%/,"",$5); print $5}')
  if k8s_is_number "$__p"; then
    printf '%s\n' "$__p"
    return 0
  fi
  printf '\n'
  return 1
}

# k8s_human_size BYTES —— 人类可读大小
k8s_human_size() {
  local __b=${1:-0} __u=0
  k8s_is_number "$__b" || __b=0
  while [ "$__b" -ge 1024 ] && [ "$__u" -lt 4 ]; do
    __b=$((__b / 1024))
    __u=$((__u + 1))
  done
  case "$__u" in
    0) printf '%sB\n' "$__b" ;;
    1) printf '%sK\n' "$__b" ;;
    2) printf '%sM\n' "$__b" ;;
    3) printf '%sG\n' "$__b" ;;
    *) printf '%sT\n' "$__b" ;;
  esac
  return 0
}

# k8s_suggest_action BAD ACTION1 ACTION2... —— 未知动作时给出最接近的建议
k8s_suggest_action() {
  local __bad=${1:-} __best=""
  shift
  if [ "$#" -eq 0 ]; then
    return 0
  fi
  __best=$(str_suggest "$__bad" "$@" 2>/dev/null) || return 0
  if [ -n "$__best" ] && [ "$__best" != "$__bad" ]; then
    log_error "未知动作: ${__bad}（可用: $*）"
    log_info "你是想输入 ${__best} 吗？"
  else
    log_error "未知动作: ${__bad}（可用: $*）"
  fi
  return 0
}

# k8s_yaml_check FILE —— 校验 YAML 语法
# 优先 yq，其次 python3，最后用 kubectl 自带的 dry-run
# @exitcode 0 合法
# @exitcode 1 语法错误
# @exitcode 3 没有可用的校验工具
# @stability stable
k8s_yaml_check() {
  local __file=${1:-} __rc=0
  if [ -z "$__file" ] || [ ! -f "$__file" ]; then
    log_error "YAML 文件不存在: ${__file:-（未提供）}"
    return "$SK_USAGE"
  fi

  # 空文件也算合法（无内容）
  if [ ! -s "$__file" ]; then
    return 0
  fi

  # yq 最可靠
  if os_has_cmd yq; then
    if yq eval '.' "$__file" >/dev/null 2>&1; then
      return 0
    else
      log_error "YAML 语法错误: $__file"
      yq eval '.' "$__file" 2>&1 | head -3 >&2
      return 1
    fi
  fi

  # python3 + PyYAML
  if os_has_cmd python3; then
    if python3 -c "import yaml,sys; yaml.safe_load(open(sys.argv[1]))" "$__file" 2>/dev/null; then
      return 0
    else
      # 区分「没装 PyYAML」和「语法错」
      if python3 -c "import yaml" 2>/dev/null; then
        log_error "YAML 语法错误: $__file"
        python3 -c "import yaml,sys; yaml.safe_load(open(sys.argv[1]))" "$__file" 2>&1 | head -3 >&2
        return 1
      fi
      # 没有 PyYAML，退化到 kubectl
    fi
  fi

  # kubectl dry-run 兜底（只对 K8s 清单有效）
  if os_has_cmd kubectl; then
    if kubectl apply --dry-run=client -f "$__file" >/dev/null 2>&1; then
      return 0
    else
      log_error "YAML 校验失败（kubectl dry-run）: $__file"
      kubectl apply --dry-run=client -f "$__file" 2>&1 | head -3 >&2
      return 1
    fi
  fi

  log_warn "没有 yq/python3/kubectl，跳过 YAML 校验"
  return 0
}

# k8s_yaml_count FILE —— 统计 YAML 里的文档数（--- 分隔）
k8s_yaml_count() {
  local __file=${1:-} __n=0
  if [ ! -f "$__file" ]; then
    printf '0\n'
    return 1
  fi
  # 统计 --- 分隔符数量；文件非空则至少 1 个文档
  __n=$(grep -c '^---' "$__file" 2>/dev/null || true)
  __n=${__n:-0}
  case "$__n" in '' | *[!0-9]*) __n=0 ;; esac
  if [ -s "$__file" ]; then
    __n=$((__n + 1))
  fi
  printf '%s\n' "$__n"
  return 0
}

# k8s_confirm_danger ACTION [LEVEL] —— 危险操作确认
# LEVEL: high（默认）→ 必须输入 ACTION 原文；medium → 明确输入 y；low → 直接过
# @exitcode 0 确认通过
# @exitcode 1 用户拒绝
# @exitcode 3 非交互且未传 --yes（由调用方保证传了 --yes 时跳过本函数）
# @stability stable
k8s_confirm_danger() {
  local __action=${1:-} __level=${2:-high} __answer="" __prompt=""

  # 已经显式传了 --yes / SHELLKIT_NONINTERACTIVE=1 时，由调用方决定是否跳过
  if [ "${SHELLKIT_NONINTERACTIVE:-0}" = "1" ]; then
    log_warn "非交互模式：跳过确认直接执行（危险操作）"
    return 0
  fi

  # 非 TTY 且没传 --yes → 拒绝
  if [ ! -t 0 ]; then
    log_error "危险操作需要交互确认。脚本里请显式传 --yes"
    return "$SK_PRECOND"
  fi

  case "$__level" in
    high)
      printf '%b\n' $'\033[1;31m╔══════════════════════════════════════════╗\033[0m'
      printf '%b\n' $'\033[1;31m║  ⚠  危险操作：'"$__action"$'\033[0m'
      printf '%b\n' $'\033[1;31m║  这会改动集群状态 / 删除资源 / 影响业务\033[0m'
      printf '%b\n' $'\033[1;31m╚══════════════════════════════════════════╝\033[0m'
      printf '  输入 %b%s%b 确认，其他任意内容取消: ' $'\033[1;33m' "$__action" $'\033[0m'
      if ! IFS= read -r __answer; then
        return 1
      fi
      if [ "$__answer" = "$__action" ]; then
        log_ok "已确认执行 $__action"
        return 0
      fi
      log_warn "已取消"
      return 1
      ;;
    medium)
      printf '%b\n' $'\033[1;33m⚠ 中等风险：'"$__action"$' — 将改动集群或文件\033[0m'
      printf '  确认执行？[y/N]: '
      if ! IFS= read -r __answer; then
        return 1
      fi
      case "$__answer" in
        y | Y | yes | YES)
          log_ok "已确认执行 $__action"
          return 0
          ;;
        *)
          log_warn "已取消"
          return 1
          ;;
      esac
      ;;
    *)
      return 0
      ;;
  esac
}
