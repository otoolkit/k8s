#!/usr/bin/env bash
#
# interactive.sh —— 交互式前端。
#
# 原则：
#   1. 不重复实现业务。菜单只是「选命令 + 收参数」，最后派发给 cmd_* 函数。
#   2. 元数据驱动。分组、依赖、风险全部来自 registry，菜单自动跟着命令走。
#   3. 非交互环境明确拒绝（退出码 3），不假装能跑、不挂住等输入。
#   4. 高危动作（risk=high）必须显式确认，默认拒绝。
#
# 结构：
#   k8tb_interactive      主循环
#   _k8tb_menu_main       主菜单（分组）
#   _k8tb_menu_group      组内命令
#   _k8tb_run_interactive 命令页：元数据 → 参数 → 确认 → 派发

# ---------- 入口 ----------

# _k8tb_on_int —— SIGINT（Ctrl-C）处理（issue#15）
# bash 3.2 的 read 在带 trap 时会被重启（信号后继续阻塞），提示符处「取消后继续」
# 做不到——静默吞掉反而像卡死。因此：
#   - 提示符等待中输入：立即回显 + 干净退出（rc=130，不再无声掉回 shell）；
#   - 命令执行期间（_K8TB_IN_CMD=1）：只中止当前命令、回菜单。
_k8tb_on_int() {
  if [ "${_K8TB_IN_CMD:-0}" = "1" ]; then
    printf '\n'
    log_warn "已取消当前命令（Ctrl-C）"
    _K8TB_INT=1
    return 0
  fi
  printf '\n'
  log_warn "已取消（Ctrl-C），退出"
  exit 130
}

# k8tb_interactive —— 启动交互模式
# @exitcode 0 用户退出
# @exitcode 3 非交互环境（stdin 不是终端）
# @exitcode 130 用户按下 Ctrl-C（明确的取消退出，带提示）
# @stability stable
k8tb_interactive() {
  if [ ! -t 0 ]; then
    log_error "交互模式需要终端。直接执行请指定子命令，例如：k8stoolbox health all"
    return "$SK_PRECOND"
  fi

  app_conf_load || true

  _K8TB_IN_CMD=0
  _K8TB_INT=0
  trap '_k8tb_on_int' INT

  local __choice="" __rc=0
  while :; do
    _k8tb_banner
    _k8tb_menu_main
    # EOF/输入流关闭要透传非 0（issue#4）：shellkit 已打了 [ERROR]，
    # 退出码就不能是 0——脚本要能分辨「用户按 q」和「输入流断了」。
    __rc=0
    ask_choice __choice "请选择" "$(_k8tb_main_choices)" "q" "" || __rc=$?
    if [ "$__rc" -ne 0 ]; then
      printf '\n'
      trap - INT
      return "$__rc"
    fi
    case "$__choice" in
      q | Q)
        trap - INT
        log_info "再见"
        return 0
        ;;
      c | C)
        # 交互循环里子命令失败不能带走整个会话，接住返回码
        __rc=0
        _k8tb_prompt_run_line || __rc=$?
        ;;
      *)
        __rc=0
        _k8tb_menu_group "$(_k8tb_group_at "$__choice")" || __rc=$?
        if [ "$__rc" -eq 10 ]; then
          log_info "再见"
          return 0
        fi
        ;;
    esac
  done
}

# ---------- 画面 ----------

_k8tb_banner() {
  local __ctx="" __off=""
  __ctx=$(k8s_conf K8S_CONTEXT "<current>")
  if ! k8s_cluster_reachable 2>/dev/null; then
    __off="  [离线/不可达]"
  fi
  printf '\n'
  printf '════════════════════════════════════════════════════\n'
  printf '  K8sToolbox  %s   集群: %s%s\n' \
    "$(tr -d '[:space:]' <"$K8TB_HOME/VERSION" 2>/dev/null || echo dev)" "$__ctx" "$__off"
  printf '  API v%s   命令 %s 个（含扩展 %s 个）\n' \
    "$K8TB_API_VERSION" \
    "${#K8TB_REG_NAME[@]}" \
    "$(_k8tb_ext_count)"
  printf '════════════════════════════════════════════════════\n'
  return 0
}

_k8tb_ext_count() {
  local __i=0 __n=0
  while [ "$__i" -lt "${#K8TB_REG_NAME[@]}" ]; do
    case "${K8TB_REG_ORIGIN[$__i]}" in
      ext:*) __n=$((__n + 1)) ;;
    esac
    __i=$((__i + 1))
  done
  printf '%s' "$__n"
}

# _k8tb_main_choices —— 主菜单可选项串（给 ask_choice）
_k8tb_main_choices() {
  local __g="" __n=0 __out=""
  while IFS= read -r __g; do
    [ -z "$__g" ] && continue
    if k8tb_group_has "$__g"; then
      __n=$((__n + 1))
      __out="$__out|$__n"
    fi
  done < <(k8tb_group_list)
  __out="$__out|c|q"
  printf '%s' "${__out#|}"
}

# _k8tb_group_at N —— 第 N 个「有命令的」分组名
_k8tb_group_at() {
  local __want=${1:-} __g="" __n=0
  while IFS= read -r __g; do
    [ -z "$__g" ] && continue
    if k8tb_group_has "$__g"; then
      __n=$((__n + 1))
      if [ "$__n" = "$__want" ]; then
        printf '%s\n' "$__g"
        return 0
      fi
    fi
  done < <(k8tb_group_list)
  return 1
}

# ---------- 主菜单 ----------

_k8tb_menu_main() {
  local __g="" __n=0
  printf '\n'
  while IFS= read -r __g; do
    [ -z "$__g" ] && continue
    if k8tb_group_has "$__g"; then
      __n=$((__n + 1))
      printf '  %s) %-12s %s 个\n' "$__n" "$__g" "$(k8tb_cmd_list "$__g" | k8s_count_lines)"
    fi
  done < <(k8tb_group_list)
  printf '  %s\n' "c) 直接输入命令行"
  printf '  %s\n' "q) 退出"
  return 0
}

# ---------- 分组菜单 ----------

# _k8tb_menu_group GROUP —— 显示组内命令并处理选择
_k8tb_menu_group() {
  local __group=${1:-} __choice="" __names="" __name="" __n=0
  [ -z "$__group" ] && return 0

  # 这里主菜单的输出要在 ask_choice 之前打印，所以先画菜单
  while :; do
    printf '\n  【%s】\n' "$__group"
    __names=""
    __n=0
    while IFS= read -r __name; do
      [ -z "$__name" ] && continue
      __n=$((__n + 1))
      __names="$__names|$__n"
      printf '  %s) %-12s %s\n' "$__n" "$__name" "$(k8tb_cmd_get "$__name" desc)"
    done < <(k8tb_cmd_list "$__group")
    printf '  %s\n' "b) 返回"

    # 子菜单 EOF 同样透传（回到主菜单，由主菜单的 EOF 收场，rc=1）
    __rc=0
    ask_choice __choice "请选择" "${__names#|}|b|q" "b" "" || __rc=$?
    if [ "$__rc" -ne 0 ]; then
      return "$__rc"
    fi
    case "$__choice" in
      b | B) return 0 ;;
      q | Q) return 10 ;;
      *)
        # 只接受数字序号；ask_choice 之外再兜一道，避免脏输入进 sed
        if ! k8s_is_number "$__choice"; then
          log_warn "无效选择: ${__choice}"
          continue
        fi
        __name=$(k8tb_cmd_list "$__group" | sed -n "${__choice}p")
        if [ -n "$__name" ]; then
          __rc=0
          _k8tb_run_interactive "$__name" || __rc=$?
        fi
        ;;
    esac
  done
}

# ---------- 命令页 ----------

# _k8tb_run_interactive NAME —— 展示元数据、收参数、确认、派发
_k8tb_run_interactive() {
  local __name=${1:-} __usage="" __desc="" __risk="" __req="" __args=""
  local __yes=""

  [ -z "$__name" ] && return "$SK_USAGE"

  __desc=$(k8tb_cmd_get "$__name" desc) || return $?
  __usage=$(k8tb_cmd_get "$__name" usage) || return $?
  __risk=$(k8tb_cmd_get "$__name" risk) || return $?
  __req=$(k8tb_cmd_get "$__name" requires) || return $?

  printf '\n'
  printf '  ── %s ─────────────────────────────────\n' "$__name"
  printf '  %s\n' "$__desc"
  [ -n "$__usage" ] && printf '  用法: %s\n' "$__usage"
  [ -n "$__req" ] && printf '  依赖: %s\n' "$__req"
  # 风险等级彩色显示
  local __risk_disp=""
  case "$__risk" in
    high) __risk_disp=$'\033[1;31m'"high（高危）"$'\033[0m' ;;
    medium) __risk_disp=$'\033[1;33m'"medium（中等）"$'\033[0m' ;;
    *) __risk_disp=$'\033[1;32m'"low（安全）"$'\033[0m' ;;
  esac
  printf '  风险: %b\n' "$__risk_disp"
  printf '  ──────────────────────────────────────\n'

  # 依赖检查：缺工具直接说清楚，别跑到一半死
  if ! k8tb_cmd_ready "$__name"; then
    log_warn "依赖不满足，仍可继续，但相关步骤会被跳过"
  fi

  # EOF 透传非 0（issue#4）——不能把「输入流断了」当成正常返回
  ask __args "参数（回车=默认，如: all -o /tmp/x）" "" "" || return $?

  # 风险确认：high 要输入命令名；medium 明确 y；low 回车跳过
  case "$__risk" in
    high)
      if ! k8s_confirm_danger "$__name" high; then
        return 0
      fi
      ;;
    medium)
      printf '  %b\n' $'\033[1;33m⚠ 将改动集群或文件系统\033[0m'
      if ! confirm "确认执行 ${__name}？" n; then
        log_warn "已取消"
        return 0
      fi
      ;;
    *)
      if ! confirm "执行 ${__name}？" y; then
        return 0
      fi
      ;;
  esac

  local __drc=0
  # 命令执行期间收到 Ctrl-C：handler 只置标志、不退出（issue#15）
  _K8TB_IN_CMD=1
  _k8tb_dispatch "$__name" $__args || __drc=$?
  _K8TB_IN_CMD=0
  if [ "$__drc" -eq 0 ]; then
    log_ok "$__name 完成"
  else
    log_warn "$__name 结束，退出码 $__drc"
  fi
  return "$__drc"
}

# _k8tb_prompt_run_line —— 「直接输入命令行」入口
_k8tb_prompt_run_line() {
  local __line=""
  # EOF 透传非 0（issue#4）
  ask __line "输入命令行（不带程序名，如: health all）" "" "" || return $?
  [ -z "$__line" ] && return 0
  # shellcheck disable=SC2086
  set -- $__line
  local __name=${1:-}
  shift 2>/dev/null || true
  if [ -z "$__name" ]; then
    return "$SK_USAGE"
  fi
  if ! k8tb_cmd_get "$__name" desc >/dev/null 2>&1; then
    log_error "未知命令: $__name"
    return "$SK_USAGE"
  fi
  local __drc=0
  _K8TB_IN_CMD=1
  _k8tb_dispatch "$__name" "$@" || __drc=$?
  _K8TB_IN_CMD=0
  return "$__drc"
}

# _k8tb_dispatch NAME ARGS... —— 按注册表找到 handler 并调用
_k8tb_dispatch() {
  local __name=${1:-} __fn=""
  shift
  __fn=$(k8tb_cmd_get "$__name" handler) || return "$?"
  if ! declare -F "$__fn" >/dev/null 2>&1; then
    log_error "命令 $__name 的处理函数不存在: $__fn"
    return "$SK_ERR"
  fi
  "$__fn" "$@"
  return $?
}
