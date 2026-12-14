#!/usr/bin/env bash
#
# app.sh —— 应用装配层。
#
# 职责边界：
#   bootstrap.sh   基础能力（被别的工程引用时只到那一层）
#   app.sh         把能力装配成「应用」：配置路径 + 内置命令 + 扩展发现
#   interactive.sh 交互式前端（只在需要时加载）
#   bin/           入口：决定走直接执行还是交互
#
# 扩展发现顺序（后加载的可覆盖不了先注册的，重名一律报错）：
#   1. $K8TB_ROOT/ext/*.sh          工程自带扩展
#   2. $K8TB_EXT_DIR/*.sh           环境变量指定的扩展目录
#   3. $HOME/.k8stoolbox/ext/*.sh   用户级扩展

APP_CONF="${APP_CONF:-$K8TB_HOME/config}"
export APP_CONF

# 保存入口处的 stderr 到 fd9，专供 --verbose 的 debug 日志（issue#2）：
# 调用点常把 stderr 重定向（diag 的 >file 2>&1、探测的 >/dev/null 2>&1），
# log_debug 跟着 fd2 走会被吞进产物文件或直接丢掉；fd9 只认入口的 stderr，
# 调用点怎么重定向都影响不到它。fd9 已被占用时不抢（嵌入别的工程时由对方决定）。
if [ -z "${K8TB_DEBUG_FD:-}" ] && ! { true >&9; } 2>/dev/null; then
  exec 9>&2
  K8TB_DEBUG_FD=9
fi

# app_conf_load —— 让后续 conf_get / conf_set 都落到 APP_CONF
app_conf_load() {
  conf_init "$APP_CONF" || return $?
}

# app_pager —— 长输出分页：仅 stdout 是终端时生效
# 覆盖：PAGER（默认 less，自动加 -R）；关闭：NO_PAGER=1（或脚本/管道场景自动绕过）
# 测试钩子：APP_PAGER_FORCE_TTY=1 视为终端 —— CI 里没有 pty 也能确定性地
# 验证分页路径（GitHub runner 的 pty 行为跨平台不一致，pty 断言会飘）。
app_pager() {
  local __pager="${PAGER:-less}" __pc="" __tty=0
  if [ -t 1 ] || [ "${APP_PAGER_FORCE_TTY:-0}" = "1" ]; then
    __tty=1
  fi
  if [ "$__tty" -eq 1 ] && [ -z "${NO_PAGER:-}" ]; then
    case " $__pager " in
      *" -"*) : ;; # PAGER 自带参数，原样使用
      *) __pager="$__pager -R" ;;
    esac
    __pc=${__pager%% *}
    if command -v "$__pc" >/dev/null 2>&1; then
      # shellcheck disable=SC2086
      $__pager
      return 0
    fi
    log_debug "pager 不可用: ${__pc}（直通输出）"
  fi
  cat
}

# app_help_cmd NAME —— 子命令级帮助兜底（有 help_<cmd> 时入口会优先用它）：
# 打印注册表里的用法行 + 描述 + 退出码约定。扩展命令没有 help_<cmd> 也够用。
app_help_cmd() {
  local __name=${1:-} __i=0 __found=0 __prog="${SK_PROG:-k8stoolbox}"
  while [ "$__i" -lt "${#SK_CLI_NAMES[@]}" ]; do
    if [ "${SK_CLI_NAMES[$__i]}" = "$__name" ]; then
      printf 'Usage: %s %s\n\n' "$__prog" "${SK_CLI_USAGES[$__i]:-$__name}"
      printf '%s\n' "${SK_CLI_DESCS[$__i]:-}"
      __found=1
      break
    fi
    __i=$((__i + 1))
  done
  if [ "$__found" -eq 0 ]; then
    log_error "no such command: $__name"
    return "$SK_USAGE"
  fi
  printf '\n%s\n' "Exit codes: 0=ok 1=fail 2=usage 3=precondition 4=network 5=verify"
  printf '%s\n' "Notes: stdout=data / logs=stderr; dangerous ops are dry-run (--apply to execute)"
  printf '%s\n' "More: $__prog llms (AI reference) · $__prog --help (all commands)"
  return 0
}

# ---------- 加载器 ----------

# app_load_dir DIR KIND —— 逐个 source 目录下的 *.sh
# KIND 只影响日志与扩展来源标记；失败的扩展跳过并告警，不拖垮主程序。
app_load_dir() {
  local __dir=${1:-} __kind=${2:-ext} __f="" __name=""
  [ -d "$__dir" ] || return 0
  for __f in "$__dir"/*.sh; do
    [ -r "$__f" ] || continue
    __name=$(basename "$__f" .sh)
    log_debug "load $__kind: $__f"
    if [ "$__kind" = "ext" ]; then
      K8TB_LOADING_EXT="$__name"
      export K8TB_LOADING_EXT
    fi
    # shellcheck disable=SC1090
    if ! . "$__f"; then
      log_warn "扩展加载失败（已跳过）: $__f"
    fi
    if [ "$__kind" = "ext" ]; then
      unset K8TB_LOADING_EXT
    fi
  done
  return 0
}

# app_load_extensions —— 按约定顺序发现扩展
app_load_extensions() {
  app_load_dir "$K8TB_HOME/ext" ext
  if [ -n "${K8TB_EXT_DIR:-}" ]; then
    app_load_dir "$K8TB_EXT_DIR" ext
  fi
  app_load_dir "${HOME}/.k8stoolbox/ext" ext
  return 0
}

# ---------- 装配 ----------

# 基础层（k8s.sh / registry.sh）由 bin 或调用方先 source bootstrap.sh。
# 这里只补应用层的两件事：内置命令 + 扩展。

app_load_dir "$K8TB_HOME/commands" core
app_load_extensions
