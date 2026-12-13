#!/bin/sh
#
# shellcheck disable=SC2034
#
# SC2034（变量在本文件里只写不读）在这里是**合法**的：SK_ERRMSG 与
# SK_VALIDATE_ERR 是**公开变量** —— 调用方在退出前读它们（与主库同名同义）。
# 这个 disable 放在文件开头 ⇒ 对整个文件生效；放在中间只对下一条命令生效。
#
# shellkit 的 POSIX 子集：设备侧（busybox ash / dash / POSIX sh）能用的一小撮。
#
# 为什么单独一份：主库的基线是 Bash 3.2+，内部用了数组等 bash 专有语法
# （mapfile / printf -v / 大写展开 / local -n ...），在 busybox ash 上**根本解析不了**
# —— 不是「运行报错」，是「脚本起不来」。
#
# 设备侧脚本（NAS 的 start/stop、OpenWrt 的 init 脚本）是「装机即执行」的：
# 改坏的现场装不了 shellkit 补救 ⇒ 那边的脚本必须是**最保守**的那一份。
# 这一份就是那份保守实现：宁可少给能力，也不给一个在 ash 上会炸的函数。
#
# 这一份的规矩（tools/check_posix.sh 逐条查）：
#   - 只用 POSIX sh 语法：没有数组、没有 [[ ]]、没有 local、没有 printf -v、
#     没有大写展开、没有 mapfile、没有 += ；
#   - 没有 source（POSIX 用 .）；
#   - 函数里的自变量用**专属变量名**（没有 local，名字会串到别的函数里）。
#
# 入口统一：设备侧脚本是 #!/bin/sh，用 . 引这份库：
#
#     . /opt/pioneer/lib/shellkit-posix.sh
#     log_info "starting"
#     retry 3 my_command --flag
#
# 能用哪些函数：看同目录的 capabilities.tsv；运行时也能问：
#
#     if posix_capable net_download; then ... fi

# 最近一次 log_error 的内容，供调用方在退出前读取（与主库同名同义）
SK_ERRMSG=""

# ---- 校验层 ----

# 调用方读取最近一次校验失败原因（与主库同名同义）
# shellcheck disable=SC2034
SK_VALIDATE_ERR=""

# ---- 日志（stdout 只给数据，日志一律 stderr）----

# _sk_posix_log_rank LEVEL —— 级别序号（数字大 = 更严重）
_sk_posix_log_rank() {
  case "${1:-info}" in
    debug) printf '10' ;;
    info) printf '20' ;;
    ok) printf '20' ;;
    warn) printf '30' ;;
    error) printf '40' ;;
    *) printf '20' ;;
  esac
}

# _sk_posix_should_log LEVEL —— 这个级别要不要打印
_sk_posix_should_log() {
  _sp_want=$(_sk_posix_log_rank "${1:-info}")
  _sp_have=$(_sk_posix_log_rank "${SHELLKIT_LOG_LEVEL:-info}")
  [ "$_sp_want" -ge "$_sp_have" ]
}

# _sk_posix_log LEVEL MESSAGE —— 打一行日志
_sk_posix_log() {
  printf '[%s] %s\n' "${1:-INFO}" "${2:-}" >&2
}

# log_info MESSAGE —— 普通信息
log_info() {
  _sk_posix_should_log info || return 0
  _sk_posix_log INFO "$*"
}

# log_ok MESSAGE —— 成功
log_ok() {
  _sk_posix_should_log info || return 0
  _sk_posix_log " OK " "$*"
}

# log_warn MESSAGE —— 警告
log_warn() {
  _sk_posix_should_log warn || return 0
  _sk_posix_log WARN "$*"
}

# log_error MESSAGE... —— 错误
#
# 与主库同一口径：收**全部**参数（主库是 "$*"），并把最后一条错误记进
# SK_ERRMSG（供调用方在退出前读取）。
log_error() {
  # 公开变量：供调用方在退出前读取最后一条错误（与主库同名同义）
  # shellcheck disable=SC2034
  SK_ERRMSG="$*"
  _sk_posix_should_log error || return 0
  _sk_posix_log ERROR "$*"
}

# log_debug MESSAGE —— 调试信息（默认级别 info ⇒ 不打印）
log_debug() {
  _sk_posix_should_log debug || return 0
  _sk_posix_log DEBUG "$*"
}

# log_section TITLE —— 小节标题
#
# 与主库同一形态：空行 + "==> 标题"（主库是 "==> %s"，这里曾写成 "== %s =="）
# ⇒ 同一份脚本在两边跑，日志长得不一样。
log_section() {
  _sk_posix_should_log info || return 0
  printf '\n==> %s\n' "${1:-}" >&2
}

# ---- 失败与前置条件 ----

# fail CODE MESSAGE... —— 报错并返回（不退出）
#
# 与主库**同一口径**：先退出码、后消息（主库是 `fail 3 "boom"`）。
# 曾经写成 `fail MESSAGE [CODE]` ⇒ 同一份调用在设备侧把 "3" 当消息、
# 把 "boom" 当退出码 ⇒ `return boom` 报 "numeric argument required"，
# 退出码变成 255（不是 3）—— 静默的退出码漂移。
fail() {
  _sp_fail_code=${1:-}
  if [ "$#" -gt 0 ]; then
    shift
  fi
  case "$_sp_fail_code" in
    '' | *[!0-9]*)
      log_error "invalid exit code: ${_sp_fail_code:-<empty>}"
      return 2
      ;;
  esac
  if [ "$_sp_fail_code" -gt 255 ]; then
    log_error "invalid exit code: $_sp_fail_code"
    return 2
  fi
  log_error "$*"
  return "$_sp_fail_code"
}

# die CODE MESSAGE... —— 报错并退出
#
# 与主库同一口径：先退出码、后消息（主库是 `die 3 "boom"`）。
die() {
  _sp_die_code=${1:-}
  if [ "$#" -gt 0 ]; then
    shift
  fi
  case "$_sp_die_code" in
    '' | *[!0-9]*)
      log_error "invalid exit code: ${_sp_die_code:-<empty>}"
      exit 2
      ;;
  esac
  if [ "$_sp_die_code" -gt 255 ]; then
    log_error "invalid exit code: $_sp_die_code"
    exit 2
  fi
  log_error "$*"
  exit "$_sp_die_code"
}

# ---- 清理栈 ----

_SK_POSIX_TRAP_CMDS=""
_SK_POSIX_TRAP_N=0

# trap_push COMMAND [ARG...] —— 登记一条退出时要执行的命令（后进先出）
#
# 与主库同一口径：存**整条命令**（主库存 "$*"）；栈顶是**最近登记**的那条。
trap_push() {
  if [ "$#" -lt 1 ]; then
    log_error "trap_push requires a command"
    return 2
  fi
  if [ "$_SK_POSIX_TRAP_N" -eq 0 ]; then
    _SK_POSIX_TRAP_CMDS="$*"
  else
    _SK_POSIX_TRAP_CMDS="$*
$_SK_POSIX_TRAP_CMDS"
  fi
  _SK_POSIX_TRAP_N=$((_SK_POSIX_TRAP_N + 1))
  return 0
}

# trap_pop —— 丢弃最近注册的一个动作（不执行）
trap_pop() {
  if [ "$_SK_POSIX_TRAP_N" -gt 0 ]; then
    _SK_POSIX_TRAP_N=$((_SK_POSIX_TRAP_N - 1))
    if [ "$_SK_POSIX_TRAP_N" -eq 0 ]; then
      _SK_POSIX_TRAP_CMDS=""
    else
      _SK_POSIX_TRAP_CMDS=$(printf '%s\n' "$_SK_POSIX_TRAP_CMDS" | sed -n '2,$p')
    fi
  fi
  return 0
}

# trap_list —— 逐行输出已注册的动作（调试用；0 是最早登记的那条，与主库一致）
trap_list() {
  if [ "$_SK_POSIX_TRAP_N" -gt 0 ]; then
    printf '%s\n' "$_SK_POSIX_TRAP_CMDS" |
      awk '{ lines[NR] = $0 } END { for (i = NR; i >= 1; i--) printf "%d %s\n", NR - i, lines[i] }'
  fi
  return 0
}

# trap_cleanup —— 逆序（最近登记的先跑）执行全部清理动作；幂等；单个失败不中断其余
trap_cleanup() {
  if [ "${_SK_POSIX_TRAP_RUNNING:-0}" = "1" ]; then
    return 0
  fi
  _SK_POSIX_TRAP_RUNNING=1
  while [ "$_SK_POSIX_TRAP_N" -gt 0 ]; do
    _sp_tc_cmd=$(printf '%s\n' "$_SK_POSIX_TRAP_CMDS" | sed -n '1p')
    _SK_POSIX_TRAP_N=$((_SK_POSIX_TRAP_N - 1))
    if [ "$_SK_POSIX_TRAP_N" -eq 0 ]; then
      _SK_POSIX_TRAP_CMDS=""
    else
      _SK_POSIX_TRAP_CMDS=$(printf '%s\n' "$_SK_POSIX_TRAP_CMDS" | sed -n '2,$p')
    fi
    if [ -n "$_sp_tc_cmd" ]; then
      if ! eval "$_sp_tc_cmd"; then
        log_warn "cleanup step failed: $_sp_tc_cmd"
      fi
    fi
  done
  _SK_POSIX_TRAP_RUNNING=0
  return 0
}

# _sk_posix_trap_forget COMMAND —— 从清理栈里摘掉一条命令（只摘整行完全相同的第一条）
_sk_posix_trap_forget() {
  if [ "$#" -lt 1 ] || [ -z "$1" ]; then
    return 2
  fi
  _sp_tf_target=$1
  _sp_tf_kept=""
  _sp_tf_kn=0
  _sp_tf_removed=0
  _sp_tf_rest=$_SK_POSIX_TRAP_CMDS
  while [ "$_sp_tf_kn" -lt "$_SK_POSIX_TRAP_N" ]; do
    _sp_tf_line=$(printf '%s\n' "$_sp_tf_rest" | sed -n '1p')
    _sp_tf_rest=$(printf '%s\n' "$_sp_tf_rest" | sed -n '2,$p')
    if [ "$_sp_tf_removed" -eq 0 ] && [ "$_sp_tf_line" = "$_sp_tf_target" ]; then
      _sp_tf_removed=1
      continue
    fi
    if [ "$_sp_tf_kn" -eq 0 ]; then
      _sp_tf_kept=$_sp_tf_line
    else
      _sp_tf_kept="$_sp_tf_kept
$_sp_tf_line"
    fi
    _sp_tf_kn=$((_sp_tf_kn + 1))
  done
  _SK_POSIX_TRAP_CMDS=$_sp_tf_kept
  _SK_POSIX_TRAP_N=$_sp_tf_kn
  return 0
}

# _sk_posix_trap_run —— 退出时的清理（保留原退出码）
_sk_posix_trap_run() {
  _sp_trap_status=$?
  trap - 0 1 2 15
  trap_cleanup
  exit "$_sp_trap_status"
}

# trap_install —— 装上退出/信号清理
trap_install() {
  trap '_sk_posix_trap_run' 0 1 2 15
  return 0
}

# ---- 重试 ----

# retry ATTEMPTS COMMAND... —— 失败重试
#
# 用法错（退出码 2）不重试 —— 重试一个用法错只是把同一个错误重复几遍。
# _sk_posix_uint —— 取一个非负整数（非法时用默认值）
_sk_posix_uint() {
  case "${1:-}" in
    '' | *[!0-9]*)
      printf '%s' "${2:-0}"
      return 0
      ;;
  esac
  printf '%s' "$1"
  return 0
}

# _sk_posix_retry_class —— 把退出码分类（success / timeout / failure）
#
# 与 bash core 的 _sk_retry_class 同一口径（#174）：
# 退出码 2 在 bash core 里是「用法错」⇒ 不是可重试的失败。
_sk_posix_retry_class() {
  _sp_rc_code=${1:-}
  case "$_sp_rc_code" in
    0)
      printf "success"
      return 0
      ;;
  esac
  if [ "$_sp_rc_code" = "${SHELLKIT_RETRY_TIMEOUT_CODE:-124}" ]; then
    printf "timeout"
    return 0
  fi
  printf "failure"
  return 0
}

# _sk_posix_retry_allowed —— 这个退出码允许重试吗
#
# 与 bash core 的 _sk_retry_allowed 同一口径（#174）：
#   SHELLKIT_RETRY_ON 非空 ⇒ 只有名单里的退出码才重试；
#   为空 ⇒ 用法错（2）与校验错不重试（重试它们只是把同一个错误重复几遍）。
_sk_posix_retry_allowed() {
  _sp_ra_code=$1
  _sp_ra_list=${SHELLKIT_RETRY_ON:-}
  if [ -n "$_sp_ra_list" ]; then
    case " $_sp_ra_list " in
      *" $_sp_ra_code "*) return 0 ;;
    esac
    return 1
  fi
  case "$_sp_ra_code" in
    2 | 3) return 1 ;;
  esac
  return 0
}

retry() {
  if [ "$#" -lt 2 ]; then
    log_error "usage: retry ATTEMPTS COMMAND..."
    return 2
  fi
  _sp_retry_n=$1
  shift
  case "$_sp_retry_n" in
    '' | *[!0-9]*)
      log_error "invalid retry count: $_sp_retry_n"
      return 2
      ;;
  esac
  if [ "$_sp_retry_n" -lt 1 ]; then
    log_error "invalid retry count: $_sp_retry_n"
    return 2
  fi
  # 退避与延迟上限（#174）：原来只有固定延迟 ⇒ 重试风暴没有上限。
  _sp_retry_max=$(_sk_posix_uint "${SHELLKIT_RETRY_MAX_DELAY:-30}" 30)
  _sp_retry_delay=$(_sk_posix_uint "${SHELLKIT_RETRY_DELAY:-1}" 1)
  _sp_retry_backoff=$(_sk_posix_uint "${SHELLKIT_RETRY_BACKOFF:-2}" 2)
  if [ "$_sp_retry_backoff" -lt 1 ]; then
    _sp_retry_backoff=1
  fi
  # 首个延迟也要夹：DELAY=100 / MAX=5 时以前第一次就白等 100 秒，
  # 「上限」看着生效、实际第一步没生效。
  if [ "$_sp_retry_delay" -gt "$_sp_retry_max" ]; then
    _sp_retry_delay=$_sp_retry_max
  fi
  _sp_retry_i=1
  while :; do
    _sp_retry_rc=0
    "$@" || _sp_retry_rc=$?
    _sp_retry_class=$(_sk_posix_retry_class "$_sp_retry_rc")
    if [ "$_sp_retry_rc" -eq 0 ]; then
      return 0
    fi
    if [ "$_sp_retry_i" -ge "$_sp_retry_n" ]; then
      log_error "giving up after retries: $_sp_retry_n (exit $_sp_retry_rc)"
      return "$_sp_retry_rc"
    fi
    # 不该重试的退出码（用法错 / 校验错）⇒ 立刻返回（#174）
    if ! _sk_posix_retry_allowed "$_sp_retry_rc"; then
      return "$_sp_retry_rc"
    fi
    if [ "$_sp_retry_class" = "timeout" ]; then
      log_warn "attempt timed out, retrying: $_sp_retry_i/$_sp_retry_n (exit $_sp_retry_rc, next in ${_sp_retry_delay}s)"
    else
      log_warn "attempt failed, retrying: $_sp_retry_i/$_sp_retry_n (exit $_sp_retry_rc, next in ${_sp_retry_delay}s)"
    fi
    if [ "$_sp_retry_delay" -gt 0 ]; then
      sleep "$_sp_retry_delay"
    fi
    _sp_retry_next=$((_sp_retry_delay * _sp_retry_backoff))
    if [ "$_sp_retry_next" -gt "$_sp_retry_max" ]; then
      _sp_retry_next=$_sp_retry_max
    fi
    _sp_retry_delay=$_sp_retry_next
    _sp_retry_i=$((_sp_retry_i + 1))
  done
}

# ---- 文件与目录 ----

# fs_ensure_dir DIR [MODE] —— 建目录（已存在就算成功）
fs_ensure_dir() {
  # 与主库同一口径：缺参数时报用法错（主库退 2 并打印用法行）
  if [ "$#" -lt 1 ] || [ -z "$1" ]; then
    log_error "Usage: fs_ensure_dir DIR [MODE]"
    return 2
  fi
  if [ -d "$1" ]; then
    return 0
  fi
  mkdir -p "$1" || return 1
  if [ "$#" -ge 2 ] && [ -n "$2" ]; then
    chmod "$2" "$1" || return 1
  fi
  return 0
}

# fs_ensure_file FILE [CONTENT] —— 写文件（不存在才写）
fs_ensure_file() {
  if [ "$#" -lt 1 ] || [ -z "$1" ]; then
    return 2
  fi
  if [ -f "$1" ]; then
    return 0
  fi
  if [ "$#" -ge 2 ]; then
    printf '%s\n' "$2" >"$1" || return 1
  else
    : >"$1" || return 1
  fi
  return 0
}

# _sk_posix_fs_mode FILE —— 文件的权限位（八进制，如 644）；取不到就返回 1
#
# 与主库 _sk_fs_mode 同一口径：先试 BSD 的 stat -f，再试 GNU 的 stat -c；
# 输出不是八进制就当没取到（别把垃圾当权限用）。
_sk_posix_fs_mode() {
  _sp_fm_f=$1
  _sp_fm_m=""
  if [ -z "$_sp_fm_f" ]; then
    return 1
  fi
  if ! _sp_fm_m=$(stat -f '%Lp' "$_sp_fm_f" 2>/dev/null); then
    if ! _sp_fm_m=$(stat -c '%a' "$_sp_fm_f" 2>/dev/null); then
      return 1
    fi
  fi
  case "$_sp_fm_m" in
    '' | *[!0-7]*) return 1 ;;
  esac
  printf '%s' "$_sp_fm_m"
  return 0
}

# _sk_posix_fs_has_newline TEXT —— 文本里有没有换行（与主库 _sk_fs_has_newline 同口径）
_sk_posix_fs_has_newline() {
  if [ "$(printf '%s' "$1" | wc -l)" -ne 0 ]; then
    return 0
  fi
  return 1
}

# _sk_posix_fs_new_tmp FILE —— 在同目录建临时文件；FILE 存在时连权限一起复制过来
_sk_posix_fs_new_tmp() {
  _sp_nt_file=$1
  _sp_nt_tmp=$(mktemp "$_sp_nt_file.tmp.XXXXXX") || return 1
  if [ -f "$_sp_nt_file" ]; then
    if ! cp -p "$_sp_nt_file" "$_sp_nt_tmp"; then
      rm -f "$_sp_nt_tmp"
      return 1
    fi
  fi
  printf '%s\n' "$_sp_nt_tmp"
  return 0
}

# fs_atomic_write FILE CONTENT [MODE] —— 原子写文件
#
# 与主库同一口径：同目录落临时文件 → 写 → chmod → rename。
# 不用 cp -f：它先 truncate 目标再写，写到一半被打断（断电、磁盘满、进程被杀）
# 留下的是**半截文件**；rename 是原子的，失败要么什么都没发生、要么整体换新。
# 权限：MODE 给什么就是什么（默认 600），覆盖已有文件也照样改。
# 与主库的差别（有意为之，capabilities.tsv 里写明）：主库有 SHELLKIT_DRY_RUN
# 干跑这一层，POSIX 子集没有。
fs_atomic_write() {
  if [ "$#" -lt 2 ]; then
    log_error "Usage: fs_atomic_write FILE CONTENT [MODE]"
    return 2
  fi
  _sp_aw_file=$1
  _sp_aw_content=$2
  _sp_aw_mode=${3:-600}
  _sp_aw_dir=$(dirname "$_sp_aw_file") || return 1
  fs_ensure_dir "$_sp_aw_dir" "" || return 1
  _sp_aw_tmp=$(mktemp "$_sp_aw_file.tmp.XXXXXX") || return 1
  if ! printf '%s' "$_sp_aw_content" >"$_sp_aw_tmp"; then
    rm -f "$_sp_aw_tmp"
    return 1
  fi
  chmod "$_sp_aw_mode" "$_sp_aw_tmp" 2>/dev/null || true
  if ! mv -f "$_sp_aw_tmp" "$_sp_aw_file"; then
    rm -f "$_sp_aw_tmp"
    return 1
  fi
  return 0
}

# fs_atomic_copy SRC DST [MODE] —— 按字节把 SRC 复制到 DST；写法是原子的
#
# 与主库同一口径：源不存在报 "source file does not exist" 退 1；
# 权限给了 MODE 就用它，不给时目标是既有的普通文件就保留它的权限，
# 否则用源的权限（目标是符号链接时按源走 —— 这里替换的是链接本身）。
fs_atomic_copy() {
  if [ "$#" -lt 2 ]; then
    log_error "Usage: fs_atomic_copy SRC DST [MODE]"
    return 2
  fi
  _sp_ac_src=$1
  _sp_ac_dst=$2
  _sp_ac_mode=${3:-}
  if [ ! -f "$_sp_ac_src" ]; then
    log_error "source file does not exist: $_sp_ac_src"
    return 1
  fi
  _sp_ac_dir=$(dirname "$_sp_ac_dst") || return 1
  fs_ensure_dir "$_sp_ac_dir" "" || return 1
  if [ -n "$_sp_ac_mode" ]; then
    _sp_ac_perm=$_sp_ac_mode
  elif [ -e "$_sp_ac_dst" ] && [ ! -L "$_sp_ac_dst" ]; then
    _sp_ac_perm=$(_sk_posix_fs_mode "$_sp_ac_dst") || _sp_ac_perm=""
  else
    _sp_ac_perm=$(_sk_posix_fs_mode "$_sp_ac_src") || _sp_ac_perm=""
  fi
  _sp_ac_tmp=$(mktemp "$_sp_ac_dst.tmp.XXXXXX") || return 1
  if ! cp -f "$_sp_ac_src" "$_sp_ac_tmp"; then
    rm -f "$_sp_ac_tmp"
    return 1
  fi
  if [ -n "$_sp_ac_perm" ]; then
    chmod "$_sp_ac_perm" "$_sp_ac_tmp" 2>/dev/null || true
  fi
  if ! mv -f "$_sp_ac_tmp" "$_sp_ac_dst"; then
    rm -f "$_sp_ac_tmp"
    return 1
  fi
  return 0
}

# fs_ensure_line FILE LINE —— 整行精确匹配；不存在才追加。幂等。
fs_ensure_line() {
  if [ "$#" -lt 1 ]; then
    log_error "Usage: fs_ensure_line FILE LINE"
    return 2
  fi
  _sp_el_file=$1
  _sp_el_line=${2:-}
  if [ -z "$_sp_el_line" ]; then
    log_error "line must not be empty"
    return 2
  fi
  if _sk_posix_fs_has_newline "$_sp_el_line"; then
    log_error "line must not contain a newline"
    return 2
  fi
  if [ -f "$_sp_el_file" ]; then
    # 用 ENVIRON 传值：awk -v 会对赋值做转义（\t -> TAB），含反斜杠的行就再也匹配不上自己
    if WANT=$_sp_el_line awk '$0 == ENVIRON["WANT"] { found = 1 } END { exit found ? 0 : 1 }' "$_sp_el_file"; then
      return 0
    fi
  fi
  _sp_el_dir=$(dirname "$_sp_el_file") || return 1
  fs_ensure_dir "$_sp_el_dir" "" || return 1
  _sp_el_tmp=$(_sk_posix_fs_new_tmp "$_sp_el_file") || return 1
  if [ -f "$_sp_el_file" ] && [ -n "$(tail -c 1 "$_sp_el_file" 2>/dev/null)" ]; then
    printf '\n' >>"$_sp_el_tmp" || {
      rm -f "$_sp_el_tmp"
      return 1
    }
  fi
  printf '%s\n' "$_sp_el_line" >>"$_sp_el_tmp" || {
    rm -f "$_sp_el_tmp"
    return 1
  }
  if ! mv -f "$_sp_el_tmp" "$_sp_el_file"; then
    rm -f "$_sp_el_tmp"
    return 1
  fi
  return 0
}

# fs_ensure_block FILE BEGIN END CONTENT —— 标记块内内容整体替换；没有就追加。幂等。
fs_ensure_block() {
  if [ "$#" -lt 3 ]; then
    log_error "Usage: fs_ensure_block FILE BEGIN END [CONTENT]"
    return 2
  fi
  _sp_eb_file=$1
  _sp_eb_begin=$2
  _sp_eb_end=$3
  _sp_eb_content=${4:-}
  if [ -z "$_sp_eb_begin" ] || [ -z "$_sp_eb_end" ]; then
    log_error "block markers must not be empty"
    return 2
  fi
  if [ "$_sp_eb_begin" = "$_sp_eb_end" ]; then
    log_error "block markers must differ"
    return 2
  fi
  if _sk_posix_fs_has_newline "$_sp_eb_begin$_sp_eb_end"; then
    log_error "block markers must be single lines"
    return 2
  fi
  _sp_eb_dir=$(dirname "$_sp_eb_file") || return 1
  fs_ensure_dir "$_sp_eb_dir" "" || return 1
  _sp_eb_tmp=$(_sk_posix_fs_new_tmp "$_sp_eb_file") || return 1
  _sp_eb_cf=$(mktemp "$_sp_eb_file.content.XXXXXX") || {
    rm -f "$_sp_eb_tmp"
    return 1
  }
  if ! printf '%s' "$_sp_eb_content" >"$_sp_eb_cf"; then
    rm -f "$_sp_eb_tmp" "$_sp_eb_cf"
    return 1
  fi
  if [ -f "$_sp_eb_file" ]; then
    _sp_eb_src=$_sp_eb_file
  else
    _sp_eb_src=/dev/null
  fi

  # 标记同样走 ENVIRON：awk -v 会把 \t 之类转义掉，标记就再也匹配不上文件里的原样文本
  if ! B=$_sp_eb_begin E=$_sp_eb_end awk -v cf="$_sp_eb_cf" '
    function emit(   line) {
      if (!emitted && cf != "") {
        while ((getline line < cf) > 0) print line
        close(cf)
        emitted = 1
      }
    }
    BEGIN { inblk = 0; seen = 0; emitted = 0; b = ENVIRON["B"]; e = ENVIRON["E"] }
    !inblk && !seen && $0 == b { inblk = 1; seen = 1; print; next }
    inblk {
      if ($0 == e) { emit(); print e; inblk = 0 }
      next
    }
    { print }
    END {
      if (inblk) { emit(); print e }
      if (!seen) { print b; emit(); print e }
    }
  ' "$_sp_eb_src" >"$_sp_eb_tmp"; then
    rm -f "$_sp_eb_tmp" "$_sp_eb_cf"
    return 1
  fi
  rm -f "$_sp_eb_cf"

  if [ -f "$_sp_eb_file" ] && cmp -s "$_sp_eb_tmp" "$_sp_eb_file"; then
    rm -f "$_sp_eb_tmp"
    return 0
  fi
  if ! mv -f "$_sp_eb_tmp" "$_sp_eb_file"; then
    rm -f "$_sp_eb_tmp"
    return 1
  fi
  return 0
}

# fs_ensure_symlink TARGET LINK —— 已是正确链接则不动；否者替换（绝不覆盖普通文件）
fs_ensure_symlink() {
  if [ "$#" -lt 2 ]; then
    log_error "Usage: fs_ensure_symlink TARGET LINK"
    return 2
  fi
  _sp_es_target=$1
  _sp_es_link=$2
  if [ -z "$_sp_es_target" ] || [ -z "$_sp_es_link" ]; then
    log_error "fs_ensure_symlink requires TARGET and LINK"
    return 2
  fi
  _sp_es_dir=$(dirname "$_sp_es_link") || return 1
  fs_ensure_dir "$_sp_es_dir" "" || return 1
  if [ -L "$_sp_es_link" ]; then
    _sp_es_cur=$(readlink "$_sp_es_link" 2>/dev/null || true)
    if [ "$_sp_es_cur" = "$_sp_es_target" ]; then
      return 0
    fi
    rm -f "$_sp_es_link" || return 1
  elif [ -e "$_sp_es_link" ]; then
    log_error "refusing to replace a non-symlink: $_sp_es_link"
    return 1
  fi
  if ! ln -s "$_sp_es_target" "$_sp_es_link"; then
    return 1
  fi
  return 0
}

# fs_tmpdir —— 确保临时目录存在并输出路径
#
# 与主库同一口径：目录名按 UID+进程号确定（同一进程内的 $(...) 子 shell 拿到
# 的是同一个目录）；它不注册 trap，外部有 EXIT 需求请用 trap_push/trap_install。
# 差别：POSIX 没有 $UID（那是 bash 的只读变量）⇒ 用 id -u 取同一个值。
fs_tmpdir() {
  if [ -n "${SK_TMPDIR:-}" ] && [ -d "${SK_TMPDIR}" ]; then
    printf '%s\n' "$SK_TMPDIR"
    return 0
  fi
  _sp_td_base=${TMPDIR:-/tmp}
  _sp_td_base=${_sp_td_base%/}
  _sp_td_uid=$(id -u 2>/dev/null) || _sp_td_uid=0
  _sp_td_dir="$_sp_td_base/shellkit-$_sp_td_uid-$$"
  if [ -L "$_sp_td_dir" ]; then
    log_error "refusing to use a symlinked temporary directory: $_sp_td_dir"
    return 1
  fi
  if [ ! -d "$_sp_td_dir" ]; then
    (umask 077 && mkdir -p "$_sp_td_dir") || return 1
  fi
  SK_TMPDIR=$_sp_td_dir
  export SK_TMPDIR
  printf '%s\n' "$SK_TMPDIR"
  return 0
}

# _sp_tmp_cleanup —— 清理 fs_tmp_init 建出来的临时目录（与主库 _sk_tmp_cleanup 同口径）
_sp_tmp_cleanup() {
  if [ -n "${SK_TMPDIR:-}" ] && [ -d "$SK_TMPDIR" ] && [ "${SHELLKIT_TMP_KEEP:-0}" != "1" ]; then
    rm -rf "$SK_TMPDIR"
  fi
  return 0
}

# fs_tmp_init —— 在当前 shell 初始化临时目录，并把清理动作推进清理栈
#
# 与主库同一口径：SHELLKIT_TMP_KEEP=1 时保留现场（排查用）。
# 清理栈本身的差异见 capabilities.tsv 的 trap_push / trap_install（POSIX sh 没有
# 可靠的子 shell 判定 ⇒ 父进程登记的清理条目在子 shell 退出时仍会被执行）。
fs_tmp_init() {
  if ! fs_tmpdir >/dev/null; then
    return 1
  fi
  trap_push '_sp_tmp_cleanup'
  trap_install
  return 0
}

# fs_backup FILE [KEEP] —— 产出 FILE.bak.YYYYmmddHHMMSS，按名升序保留最新 KEEP 份
#
# 与主库同一口径：同一秒里备份两次加 pid 与序号后缀防覆盖；落盘用「同目录
# 临时文件 + rename」（不留半截备份去顶掉完好的旧备份）；cp -p 保留权限与
# 时间戳；轮转时排除 *.tmp.??????（原子写的临时文件不是备份）。
fs_backup() {
  if [ "$#" -lt 1 ]; then
    log_error "Usage: fs_backup FILE [KEEP]"
    return 2
  fi
  _sp_fb_file=$1
  _sp_fb_keep=${2:-3}
  case "$_sp_fb_keep" in
    '' | *[!0-9]*)
      log_error "invalid keep count: $_sp_fb_keep"
      return 2
      ;;
  esac
  if [ ! -f "$_sp_fb_file" ]; then
    return 0
  fi
  _sp_fb_stamp=$(date +%Y%m%d%H%M%S) || return 1
  _sp_fb_bak="$_sp_fb_file.bak.$_sp_fb_stamp.$$"
  _sp_fb_seq=0
  while [ -e "$_sp_fb_bak" ]; do
    _sp_fb_seq=$((_sp_fb_seq + 1))
    _sp_fb_bak="$_sp_fb_file.bak.$_sp_fb_stamp.$$-$_sp_fb_seq"
  done
  _sp_fb_tmp=$(mktemp "$_sp_fb_bak.tmp.XXXXXX") || return 1
  if ! cp -p "$_sp_fb_file" "$_sp_fb_tmp"; then
    rm -f "$_sp_fb_tmp"
    return 1
  fi
  if ! mv -f "$_sp_fb_tmp" "$_sp_fb_bak"; then
    rm -f "$_sp_fb_tmp"
    return 1
  fi

  _sp_fb_list=""
  _sp_fb_total=0
  for _sp_fb_x in "$_sp_fb_file".bak.*; do
    case "$_sp_fb_x" in
      *.tmp.??????) continue ;;
    esac
    if [ -e "$_sp_fb_x" ]; then
      _sp_fb_list="$_sp_fb_list$_sp_fb_x
"
      _sp_fb_total=$((_sp_fb_total + 1))
    fi
  done
  if [ "$_sp_fb_total" -gt "$_sp_fb_keep" ]; then
    _sp_fb_n=$((_sp_fb_total - _sp_fb_keep))
    # 按名升序（与主库 glob 展开同一 locale 排序口径），删掉最旧的 N 份。
    # 不用 sort | while read：循环提前退会让 sort 吃到 SIGPIPE（pipefail 下误判）。
    _sp_fb_sorted=$(printf '%s' "$_sp_fb_list" | LC_ALL=C sort) || return 1
    _sp_fb_i=0
    while [ "$_sp_fb_i" -lt "$_sp_fb_n" ]; do
      _sp_fb_x=$(printf '%s\n' "$_sp_fb_sorted" | sed -n "$((_sp_fb_i + 1))p")
      [ -n "$_sp_fb_x" ] && rm -f "$_sp_fb_x"
      _sp_fb_i=$((_sp_fb_i + 1))
    done
  fi
  return 0
}

# ---- 字符串 ----

# _sp_is_name NAME —— 是否为合法 shell 变量名（与主库 _sk_is_name 同一口径）
_sp_is_name() {
  case "${1:-}" in
    '' | [0-9]* | *[!A-Za-z0-9_]*) return 1 ;;
  esac
  return 0
}

# _sp_check_out_name NAME —— 撞上库的保留名返回 2（与主库同一份名单）
#
# 为什么设备侧也要这份名单：主库的 str_* 用 printf -v 写回变量，而 printf -v
# 写的是「最近一层声明了该名字的作用域」⇒ 目标变量名一旦撞上出参链路上某个
# 局部变量名，内容就静默写丢（不报错、不崩）。POSIX 没有作用域，但**同名同义**
# 要求调用方在两侧看到同样的拒绝 ⇒ 这份名单逐字镜像。
_sp_check_out_name() {
  case "${1:-}" in
    __ans | __answer | __arg | __buf | __choices | __confirm_ans | __count | \
      __default | __hint | __i | __idx | __long | __msg | __n | __opt | \
      __opt_var | __out | __parsed | __prompt | __rc | __s | __short | __start | \
      __timeout | __tries | __v | __val | __var)
      log_error "reserved variable name: ${1:-}"
      return 2
      ;;
  esac
  return 0
}

# _sp_ref_get NAME —— 读变量值（名字已校验，不会注入）
_sp_ref_get() {
  eval "printf '%s' \"\${$1-}\""
}

# _sp_set_var NAME VALUE —— 把 VALUE 写进 NAME（POSIX 的 printf -v 等价物）
#
# 为什么要 eval：POSIX sh 没有 printf -v。eval 里的 \$2 在**解析时**才展开
# ⇒ 值是字面量，不会被二次解析（值里的 $、反引号、空格都安全）；
# 引号包住右边 ⇒ 不受分词与通配展开影响。
_sp_set_var() {
  eval "$1=\"\$2\""
}

# _sp_tr_has_class —— 这个系统的 tr 认不认 POSIX 字符类（探一次，记住结果）
#
# 为什么要有这个探针：有些系统的 tr（**某些 busybox 构建**）不认 POSIX 字符类 ——
# tr '[:upper:]' '[:lower:]' 会把方括号里的内容当成 8 个字面字符去映射，
# 字母**原样不动** ⇒ 「转了但没转」，**静默失效**。
# 设备侧更隐蔽：busybox ash 以 standalone 模式跑时用的是 **busybox 自带的 tr**
# （不走 PATH）⇒ 同一份脚本在 Linux 上转得好好的，在设备上不动。
_sp_tr_class=""

# _sp_tr_has_class —— tr 认不认 POSIX 字符类（认返回 0）
_sp_tr_has_class() {
  if [ -z "$_sp_tr_class" ]; then
    if [ "$(printf 'A' | tr '[:upper:]' '[:lower:]')" = "a" ]; then
      _sp_tr_class=1
    else
      _sp_tr_class=0
    fi
  fi
  [ "$_sp_tr_class" = "1" ]
}

# _sp_str_lower TEXT —— 转小写（与主库 _sk_str_lower 同一口径）
_sp_str_lower() {
  if _sp_tr_has_class; then
    printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]'
  else
    # 故意用显式范围而不是字符类：这条分支存在的意义就是「这个 tr 不认字符类」
    # shellcheck disable=SC2018,SC2019
    printf '%s' "${1:-}" | tr 'A-Z' 'a-z'
  fi
}

# _sp_str_upper TEXT —— 转大写（与主库 _sk_str_upper 同一口径）
_sp_str_upper() {
  if _sp_tr_has_class; then
    printf '%s' "${1:-}" | tr '[:lower:]' '[:upper:]'
  else
    # 同上：这条分支就是给「不认字符类的 tr」用的
    # shellcheck disable=SC2018,SC2019
    printf '%s' "${1:-}" | tr 'a-z' 'A-Z'
  fi
}

# str_trim VAR —— 去掉首尾空白，原地改写该变量
str_trim() {
  if [ "$#" -lt 1 ]; then
    log_error "Usage: str_trim VAR"
    return 2
  fi
  _sp_st_n=$1
  _sp_is_name "$_sp_st_n" || return 2
  _sp_check_out_name "$_sp_st_n" || return $?
  _sp_st_v=$(_sp_ref_get "$_sp_st_n") || return $?
  # 模式要整体加引号（与主库同一写法）：不引号的话内层展开会当模式去匹配。
  # shellcheck disable=SC2295
  _sp_st_v="${_sp_st_v#"${_sp_st_v%%[![:space:]]*}"}"
  # shellcheck disable=SC2295
  _sp_st_v="${_sp_st_v%"${_sp_st_v##*[![:space:]]}"}"
  _sp_set_var "$_sp_st_n" "$_sp_st_v"
}

# str_lower VAR —— 转小写，原地改写该变量
#
# 与主库同一条管道（printf | tr）：命令替换会吃掉值尾部的换行 ——
# 主库就是这样（**同义优先于修正**：修它要改主库的既有语义，另提一版）。
str_lower() {
  if [ "$#" -lt 1 ]; then
    log_error "Usage: str_lower VAR"
    return 2
  fi
  _sp_sl_n=$1
  _sp_is_name "$_sp_sl_n" || return 2
  _sp_check_out_name "$_sp_sl_n" || return $?
  _sp_sl_v=$(_sp_ref_get "$_sp_sl_n") || return $?
  _sp_set_var "$_sp_sl_n" "$(_sp_str_lower "$_sp_sl_v")"
}

# str_upper VAR —— 转大写，原地改写该变量
str_upper() {
  if [ "$#" -lt 1 ]; then
    log_error "Usage: str_upper VAR"
    return 2
  fi
  _sp_su_n=$1
  _sp_is_name "$_sp_su_n" || return 2
  _sp_check_out_name "$_sp_su_n" || return $?
  _sp_su_v=$(_sp_ref_get "$_sp_su_n") || return $?
  _sp_set_var "$_sp_su_n" "$(_sp_str_upper "$_sp_su_v")"
}

# str_contains HAYSTACK NEEDLE —— 返回码；空 needle 恒返回 1
str_contains() {
  if [ -z "${2:-}" ]; then
    return 1
  fi
  case "${1:-}" in
    *"$2"*) return 0 ;;
  esac
  return 1
}

# str_starts_with STR PREFIX —— 前缀匹配；用返回码而不是布尔值
str_starts_with() {
  if [ -z "${2:-}" ]; then
    return 1
  fi
  case "${1:-}" in
    "$2"*) return 0 ;;
  esac
  return 1
}

# str_ends_with STR SUFFIX —— 后缀匹配；用返回码而不是布尔值
str_ends_with() {
  if [ -z "${2:-}" ]; then
    return 1
  fi
  case "${1:-}" in
    *"$2") return 0 ;;
  esac
  return 1
}

# str_repeat VAR COUNT STRING —— 把字符串重复 N 次写进变量
str_repeat() {
  if [ "$#" -lt 3 ]; then
    log_error "Usage: str_repeat VAR COUNT STRING"
    return 2
  fi
  _sp_sr_n=$1
  _sp_sr_count=$2
  _sp_sr_s=$3
  _sp_is_name "$_sp_sr_n" || return 2
  _sp_check_out_name "$_sp_sr_n" || return $?
  case "$_sp_sr_count" in
    '' | *[!0-9]*) return 2 ;;
  esac
  _sp_sr_out=""
  _sp_sr_i=0
  while [ "$_sp_sr_i" -lt "$_sp_sr_count" ]; do
    _sp_sr_out="${_sp_sr_out}${_sp_sr_s}"
    _sp_sr_i=$((_sp_sr_i + 1))
  done
  _sp_set_var "$_sp_sr_n" "$_sp_sr_out"
}

# ---- 校验（失败返回 1，原因写进 SK_VALIDATE_ERR；与主库同名同义）----

# validate_not_empty VALUE —— 非空校验
validate_not_empty() {
  if [ -n "${1:-}" ]; then
    return 0
  fi
  SK_VALIDATE_ERR="value must not be empty"
  return 1
}

# validate_single_line VALUE —— 单行文本；值里不许带换行或回车
#
# 为什么用 tr 而不是字面字节常量：POSIX sh 没有 $'\r' 展开，判「值里带 CR」
# 只能靠字面字节 —— 而**字面 CR 字节在编辑链路里会被悄悄弄丢**（工具链重写
# 这一行时它就没了）⇒ 判据一旦依赖它，就变成「谁碰过这行谁负责补回来」。
# 改成 tr 去掉 LF/CR 再比对：实现稳，门禁也能改成**能力判据**（见
# tools/check_posix.sh 的 validate_single_line 自检）而不是字节计数。
validate_single_line() {
  _sp_vsl_v=${1:-}
  _sp_vsl_clean=$(printf '%s' "$_sp_vsl_v" | tr -d '\n\r')
  if [ "$_sp_vsl_clean" != "$_sp_vsl_v" ]; then
    SK_VALIDATE_ERR="value must be a single line"
    return 1
  fi
  return 0
}

# validate_key VALUE —— 合法配置键名
validate_key() {
  case "${1:-}" in
    [A-Za-z_]*) ;;
    *)
      SK_VALIDATE_ERR="invalid configuration key: ${1:-}"
      return 1
      ;;
  esac
  case "${1:-}" in
    *[!A-Za-z0-9_]*)
      SK_VALIDATE_ERR="invalid configuration key: ${1:-}"
      return 1
      ;;
  esac
  return 0
}

# validate_port VALUE —— 1-65535 的端口号
validate_port() {
  _sp_vp_v=${1:-}
  case "$_sp_vp_v" in
    '' | *[!0-9]*)
      SK_VALIDATE_ERR="port must be a number: $_sp_vp_v"
      return 1
      ;;
  esac
  if [ "$_sp_vp_v" -ge 1 ] && [ "$_sp_vp_v" -le 65535 ]; then
    return 0
  fi
  SK_VALIDATE_ERR="port out of range: $_sp_vp_v"
  return 1
}

# validate_ip VALUE —— 四段十进制，每段 0-255，且不接受前导零
#
# 用 POSIX case 的模式交替（主库用 ERE 正则）：两边的**范围语义一样**
# （都受 locale 的 collation 影响）⇒ 不会出现「主库接受、设备侧拒绝」的漂移。
# ⚠️ 已知共性缺陷（两侧都有，不是本版引入）：UTF-8 排序规则下 [0-9] 可能匹配
# 非 ASCII 数字。修它要动主库的 stable 函数 validate_ip ⇒ 另提一版。
validate_ip() {
  _sp_vi_v=${1:-}
  # 主库用一条 ERE 表达「四段十进制、每段 0-255、不接受前导零」。
  # POSIX 的 case 里 "|" 是**语法层**的分隔符，不是模式元字符 ⇒ 展开出来的
  # 交替不成立（实测 dash 直接不匹配）⇒ 改成**逐段判定**，每段用六个
  # 模式穷举：0 / 一位 / 两位 / 1xx / 2[0-4]x / 25[0-5]。
  # 与主库 ERE 的集合等价；范围类的 locale 敏感点两侧一致（同义优先于修正）。
  case "$_sp_vi_v" in
    .* | *.)
      SK_VALIDATE_ERR="invalid IPv4 address: $_sp_vi_v"
      return 1
      ;;
  esac
  _sp_vi_rest=$_sp_vi_v
  _sp_vi_n=0
  while [ -n "$_sp_vi_rest" ]; do
    _sp_vi_n=$((_sp_vi_n + 1))
    if [ "$_sp_vi_n" -gt 4 ]; then
      SK_VALIDATE_ERR="invalid IPv4 address: $_sp_vi_v"
      return 1
    fi
    case "$_sp_vi_rest" in
      *.*)
        _sp_vi_seg=${_sp_vi_rest%%.*}
        _sp_vi_rest=${_sp_vi_rest#*.}
        ;;
      *)
        _sp_vi_seg=$_sp_vi_rest
        _sp_vi_rest=""
        ;;
    esac
    if [ -z "$_sp_vi_seg" ]; then
      SK_VALIDATE_ERR="invalid IPv4 address: $_sp_vi_v"
      return 1
    fi
    case "$_sp_vi_seg" in
      0 | [1-9] | [1-9][0-9] | 1[0-9][0-9] | 2[0-4][0-9] | 25[0-5]) ;;
      *)
        SK_VALIDATE_ERR="invalid IPv4 address: $_sp_vi_v"
        return 1
        ;;
    esac
  done
  if [ "$_sp_vi_n" -ne 4 ]; then
    SK_VALIDATE_ERR="invalid IPv4 address: $_sp_vi_v"
    return 1
  fi
  return 0
}

# validate_abs_path VALUE —— 绝对路径
validate_abs_path() {
  case "${1:-}" in
    /*) return 0 ;;
  esac
  SK_VALIDATE_ERR="path must be absolute: ${1:-}"
  return 1
}

# validate_url VALUE —— http/https URL
#
# 与主库同一口径：协议前缀 + 后面至少一个非空白字符（主库用一条 ERE 表达，
# 这里拆成两步，判定结果等价）。
validate_url() {
  _sp_vu_v=${1:-}
  case "$_sp_vu_v" in
    http://* | https://*) ;;
    *)
      SK_VALIDATE_ERR="invalid URL: $_sp_vu_v"
      return 1
      ;;
  esac
  _sp_vu_rest=${_sp_vu_v#*://}
  if [ -z "$_sp_vu_rest" ]; then
    SK_VALIDATE_ERR="invalid URL: $_sp_vu_v"
    return 1
  fi
  case "$_sp_vu_rest" in
    *[[:space:]]*)
      SK_VALIDATE_ERR="invalid URL: $_sp_vu_v"
      return 1
      ;;
  esac
  return 0
}

# validate_enum VALUE "a|b|c" —— 取值必须在给定集合内
validate_enum() {
  _sp_ve_v=${1:-}
  _sp_ve_choices=${2:-}
  case "|$_sp_ve_choices|" in
    *"|$_sp_ve_v|"*) return 0 ;;
  esac
  SK_VALIDATE_ERR="value not in allowed set: $_sp_ve_v ($_sp_ve_choices)"
  return 1
}

# validate_version VALUE —— x.y.z 或 v1.2.3 形式的版本号
#
# 与主库 ERE ^v?[0-9]+(\.[0-9]+){0,2}([-.+][0-9A-Za-z.-]+)?$ 严格等价：
# 原正则的「0~2 个 .数字 + 一个可选 [-.+] 开头后缀」合起来，等价于
# 「前导数字串 + 空，或以 - / . / + 开头且后面全是 [0-9A-Za-z.-]」
# （[0-9A-Za-z.-] 末尾的 - 是字面量，所以 .2a 与 1.2.3- 在主库里也是合法值 ——
# 同义优先于修正，设备侧与主库保持同一判定集合）。
validate_version() {
  _sp_vvn_orig=${1:-}
  _sp_vvn_v=$_sp_vvn_orig
  case "$_sp_vvn_v" in
    v*) _sp_vvn_v=${_sp_vvn_v#v} ;;
  esac
  case "$_sp_vvn_v" in
    [0-9]*) ;;
    *)
      SK_VALIDATE_ERR="invalid version: $_sp_vvn_orig"
      return 1
      ;;
  esac
  _sp_vvn_rest=${_sp_vvn_v#"${_sp_vvn_v%%[!0-9]*}"}
  if [ -z "$_sp_vvn_rest" ]; then
    return 0
  fi
  case "$_sp_vvn_rest" in
    [-+.]?*)
      # 分隔符 - / . / + 只允许出现在后缀的**第一个字符**；
      # 其余字符必须与主库 [0-9A-Za-z.-] 一致（不含 +，所以 1.2.3-rc.1+build 非法）
      _sp_vvn_tail=${_sp_vvn_rest#?}
      case "$_sp_vvn_tail" in
        *[!0-9A-Za-z.-]*) ;;
        *) return 0 ;;
      esac
      ;;
  esac
  SK_VALIDATE_ERR="invalid version: $_sp_vvn_orig"
  return 1
}

# ---- 下载与校验 ----

# net_sha256 FILE —— 算 sha256（stdout 是摘要）
net_sha256() {
  if [ "$#" -lt 1 ]; then
    return 2
  fi
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d ' ' -f1
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | cut -d ' ' -f1
  else
    return 1
  fi
}

# net_verify FILE SHA256 —— 校验（5 = 不一致）
net_verify() {
  if [ "$#" -lt 2 ]; then
    return 2
  fi
  # 期望值为空要单独报（与主库同一口径）：否则「文件不存在 + 没配校验和」
  # 会因为「算出来的也是空」而被判成**校验通过**。
  if [ -z "$2" ]; then
    log_error "no checksum configured for: $1"
    return 5
  fi
  _sp_v_sum=$(net_sha256 "$1") || {
    log_error "cannot compute checksum for: $1"
    return 5
  }
  if [ "$_sp_v_sum" = "$2" ]; then
    return 0
  fi
  log_error "checksum mismatch for: $1"
  return 5
}

# _sp_download_raw URL DEST —— 下载到 DEST（curl 优先，其次 wget）
_sp_download_raw() {
  _sp_dr_url=$1
  _sp_dr_dest=$2
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --connect-timeout 15 --max-time 900 -o "$_sp_dr_dest" "$_sp_dr_url"
  elif command -v wget >/dev/null 2>&1; then
    wget -q -T 60 -t 2 -O "$_sp_dr_dest" "$_sp_dr_url"
  else
    log_error "curl or wget is required to download"
    return 3
  fi
}

# net_download URL DEST [SHA256] —— 下载并可选校验 sha256；已有本地缓存且校验通过就不重下
#
# 与主库**同名同义**（v1.10.0 时这一条是「声明过的差异」，本版收口）：
# 缓存复用（命中就不重下）、.part 临时文件（下载完才改名）、镜像回退、
# `downloading:` 日志、以及四个退出码（2 用法错 / 3 没有 curl 或 wget /
# 4 下载失败 / 5 校验和不匹配）都逐条对齐。
net_download() {
  if [ "$#" -lt 2 ]; then
    log_error "Usage: net_download URL DEST [SHA256]"
    return 2
  fi
  _sp_nd_url=$1
  _sp_nd_dest=$2
  _sp_nd_expect=${3:-}
  _sp_nd_dir=$(dirname "$_sp_nd_dest") || return 1
  fs_ensure_dir "$_sp_nd_dir" "" || return 1

  if [ -f "$_sp_nd_dest" ]; then
    if [ -z "$_sp_nd_expect" ]; then
      log_debug "using cached file: $_sp_nd_dest"
      return 0
    fi
    if net_verify "$_sp_nd_dest" "$_sp_nd_expect" >/dev/null 2>&1; then
      log_debug "using cached file: $_sp_nd_dest"
      return 0
    fi
    log_warn "cached file is invalid, re-downloading: $_sp_nd_dest"
    rm -f "$_sp_nd_dest"
  fi

  log_info "downloading: $_sp_nd_url"
  _sp_nd_tmp="$_sp_nd_dest.part.$$"
  rm -f "$_sp_nd_tmp"

  # 不用 `if ! _sp_download_raw ...`：那样拿不到它自己的退出码，
  # 「没有 curl/wget」（3）与「下载失败」（4）就分不开。
  _sp_download_raw "$_sp_nd_url" "$_sp_nd_tmp"
  _sp_nd_rc=$?
  if [ "$_sp_nd_rc" -ne 0 ]; then
    if [ "$_sp_nd_rc" -eq 3 ]; then
      rm -f "$_sp_nd_tmp"
      return 3
    fi
    if [ -n "${SHELLKIT_MIRROR_FROM:-}" ] && [ -n "${SHELLKIT_MIRROR_TO:-}" ]; then
      case "$_sp_nd_url" in
        "${SHELLKIT_MIRROR_FROM}"*)
          # 模式要整体加引号（与主库同一写法）
          # shellcheck disable=SC2295
          _sp_nd_alt="${SHELLKIT_MIRROR_TO}${_sp_nd_url#${SHELLKIT_MIRROR_FROM}}"
          log_warn "retrying via mirror: $_sp_nd_alt"
          if ! _sp_download_raw "$_sp_nd_alt" "$_sp_nd_tmp"; then
            rm -f "$_sp_nd_tmp"
            log_error "download failed: $_sp_nd_url"
            return 4
          fi
          ;;
        *)
          rm -f "$_sp_nd_tmp"
          log_error "download failed: $_sp_nd_url"
          return 4
          ;;
      esac
    else
      rm -f "$_sp_nd_tmp"
      log_error "download failed: $_sp_nd_url"
      return 4
    fi
  fi

  if [ -n "$_sp_nd_expect" ] && ! net_verify "$_sp_nd_tmp" "$_sp_nd_expect"; then
    rm -f "$_sp_nd_tmp"
    return 5
  fi
  if ! mv -f "$_sp_nd_tmp" "$_sp_nd_dest"; then
    rm -f "$_sp_nd_tmp"
    return 1
  fi
  return 0
}

# ---- 配置（环境变量 > 配置层 > 配置文件 > 默认值）----
SK_CONF_FILE=""
SK_CONF_FORMAT="auto"
SK_CONF_N=0
SK_CONF_KEYS=""
SK_CONF_VALUES=""

_sp_conf_env_shape() {
  case "${1:-}" in
    *=*) ;;
    *) return 1 ;;
  esac
  _sp_ces_k=${1%%=*}
  validate_key "$_sp_ces_k"
}

_sp_conf_dotenv_value() {
  _sp_cdv_v=${1:-}
  _sp_cdv_v="${_sp_cdv_v%"${_sp_cdv_v##*[![:space:]]}"}"
  case "$_sp_cdv_v" in
    '"'*'"')
      if [ ${#_sp_cdv_v} -ge 2 ]; then
        _sp_cdv_v=${_sp_cdv_v#?}
        _sp_cdv_v=${_sp_cdv_v%?}
      fi
      ;;
    "'"*"'")
      if [ ${#_sp_cdv_v} -ge 2 ]; then
        _sp_cdv_v=${_sp_cdv_v#?}
        _sp_cdv_v=${_sp_cdv_v%?}
      fi
      ;;
  esac
  _SP_CONF_DVAL=$_sp_cdv_v
  return 0
}

# 解析一行赋值：0=得到键值（_SP_CONF_PKEY/_SP_CONF_PVAL）；1=空行/注释；2=非法行
_sp_conf_assign() {
  _sp_ca_line=${1:-}
  _sp_ca_fmt=${2:-auto}
  _SP_CONF_PKEY=""
  _SP_CONF_PVAL=""
  case "$_sp_ca_line" in
    '' | '#'*) return 1 ;;
  esac
  case "$_sp_ca_fmt" in
    env | dotenv | auto) ;;
    *) _sp_ca_fmt="auto" ;;
  esac
  if [ "$_sp_ca_fmt" = "auto" ]; then
    if _sp_conf_env_shape "$_sp_ca_line"; then
      _SP_CONF_PKEY=${_sp_ca_line%%=*}
      _SP_CONF_PVAL=${_sp_ca_line#*=}
      return 0
    fi
    _sp_ca_fmt="dotenv"
  fi
  _sp_ca_body="$_sp_ca_line"
  case "$_sp_ca_fmt" in
    env)
      if ! _sp_conf_env_shape "$_sp_ca_body"; then
        return 2
      fi
      _SP_CONF_PKEY=${_sp_ca_body%%=*}
      _SP_CONF_PVAL=${_sp_ca_body#*=}
      return 0
      ;;
    dotenv)
      _sp_ca_body="${_sp_ca_body#"${_sp_ca_body%%[![:space:]]*}"}"
      case "$_sp_ca_body" in
        export[[:space:]]*)
          _sp_ca_body=${_sp_ca_body#export}
          _sp_ca_body="${_sp_ca_body#"${_sp_ca_body%%[![:space:]]*}"}"
          ;;
      esac
      case "$_sp_ca_body" in
        *=*) ;;
        *) return 2 ;;
      esac
      _sp_ca_key=${_sp_ca_body%%=*}
      if ! validate_key "$_sp_ca_key"; then
        return 2
      fi
      _sp_conf_dotenv_value "${_sp_ca_body#*=}"
      _SP_CONF_PKEY=$_sp_ca_key
      _SP_CONF_PVAL=$_SP_CONF_DVAL
      return 0
      ;;
  esac
  return 2
}

_sp_conf_dotenv_token() {
  _sp_cdt_v=${1:-}
  _sp_conf_dotenv_value "$_sp_cdt_v"
  if [ "$_SP_CONF_DVAL" = "$_sp_cdt_v" ]; then
    printf '%s' "$_sp_cdt_v"
    return 0
  fi
  _sp_cdt_cand="\"$_sp_cdt_v\""
  _sp_conf_dotenv_value "$_sp_cdt_cand"
  if [ "$_SP_CONF_DVAL" = "$_sp_cdt_v" ]; then
    printf '%s' "$_sp_cdt_cand"
    return 0
  fi
  _sp_cdt_cand="'$_sp_cdt_v'"
  _sp_conf_dotenv_value "$_sp_cdt_cand"
  if [ "$_SP_CONF_DVAL" = "$_sp_cdt_v" ]; then
    printf '%s' "$_sp_cdt_cand"
    return 0
  fi
  printf '%s' "$_sp_cdt_v"
  return 0
}

_sp_conf_line_style() {
  _sp_cln_line=${1:-}
  _sp_cln_fmt=${2:-auto}
  case "$_sp_cln_fmt" in
    env)
      printf 'env\n'
      return 0
      ;;
    dotenv)
      printf 'dotenv\n'
      return 0
      ;;
  esac
  if _sp_conf_env_shape "$_sp_cln_line"; then
    printf 'env\n'
  else
    printf 'dotenv\n'
  fi
  return 0
}

_sp_conf_render_line() {
  _sp_crl_line=${1:-}
  _sp_crl_key=${2:-}
  _sp_crl_value=${3:-}
  _sp_crl_fmt=${4:-auto}
  _sp_crl_style=$(_sp_conf_line_style "$_sp_crl_line" "$_sp_crl_fmt")
  if [ "$_sp_crl_style" = "env" ]; then
    printf '%s=%s\n' "$_sp_crl_key" "$_sp_crl_value"
    return
  fi
  _sp_crl_body="$_sp_crl_line"
  _sp_crl_body="${_sp_crl_body#"${_sp_crl_body%%[![:space:]]*}"}"
  _sp_crl_prefix=""
  _sp_crl_quote=""
  case "$_sp_crl_body" in
    export[[:space:]]*)
      _sp_crl_prefix="export "
      _sp_crl_body=${_sp_crl_body#export}
      _sp_crl_body="${_sp_crl_body#"${_sp_crl_body%%[![:space:]]*}"}"
      ;;
  esac
  _sp_crl_raw=${_sp_crl_body#*=}
  case "$_sp_crl_raw" in
    '"'*'"') _sp_crl_quote='"' ;;
    "'"*"'") _sp_crl_quote="'" ;;
  esac
  if [ -n "$_sp_crl_quote" ]; then
    case "$_sp_crl_value" in
      *"$_sp_crl_quote"*) _sp_crl_quote="" ;;
    esac
  fi
  if [ -n "$_sp_crl_quote" ]; then
    printf '%s%s=%s%s%s\n' "$_sp_crl_prefix" "$_sp_crl_key" "$_sp_crl_quote" "$_sp_crl_value" "$_sp_crl_quote"
  else
    printf '%s%s=%s\n' "$_sp_crl_prefix" "$_sp_crl_key" "$(_sp_conf_dotenv_token "$_sp_crl_value")"
  fi
}

_sp_conf_new_line() {
  _sp_cnl_key=${1:-}
  _sp_cnl_value=${2:-}
  _sp_cnl_fmt=${3:-auto}
  case "$_sp_cnl_fmt" in
    dotenv)
      printf '%s=%s\n' "$_sp_cnl_key" "$(_sp_conf_dotenv_token "$_sp_cnl_value")"
      ;;
    *)
      printf '%s=%s\n' "$_sp_cnl_key" "$_sp_cnl_value"
      ;;
  esac
}

_sp_conf_layer_set() {
  _sp_clset_k=${1:-}
  _sp_clset_v=${2:-}
  _sp_clset_cur=""
  _sp_clset_i=0
  while [ "$_sp_clset_i" -lt "$SK_CONF_N" ]; do
    eval "_sp_clset_cur=\${SK_CONF_KEY_${_sp_clset_i}-}"
    if [ "$_sp_clset_cur" = "$_sp_clset_k" ]; then
      _sp_set_var "SK_CONF_VAL_${_sp_clset_i}" "$_sp_clset_v"
      return 0
    fi
    _sp_clset_i=$((_sp_clset_i + 1))
  done
  _sp_set_var "SK_CONF_KEY_${_sp_clset_i}" "$_sp_clset_k"
  _sp_set_var "SK_CONF_VAL_${_sp_clset_i}" "$_sp_clset_v"
  SK_CONF_N=$((SK_CONF_N + 1))
  return 0
}

_sp_conf_layer_get() {
  _sp_clget_k=${1:-}
  _sp_clget_cur=""
  _sp_clget_val=""
  _sp_clget_i=0
  while [ "$_sp_clget_i" -lt "$SK_CONF_N" ]; do
    eval "_sp_clget_cur=\${SK_CONF_KEY_${_sp_clget_i}-}"
    if [ "$_sp_clget_cur" = "$_sp_clget_k" ]; then
      eval "_sp_clget_val=\${SK_CONF_VAL_${_sp_clget_i}-}"
      printf '%s\n' "$_sp_clget_val"
      return 0
    fi
    _sp_clget_i=$((_sp_clget_i + 1))
  done
  return 1
}

_sp_conf_layer_has() {
  _sp_clhas_k=${1:-}
  _sp_clhas_cur=""
  _sp_clhas_i=0
  while [ "$_sp_clhas_i" -lt "$SK_CONF_N" ]; do
    eval "_sp_clhas_cur=\${SK_CONF_KEY_${_sp_clhas_i}-}"
    if [ "$_sp_clhas_cur" = "$_sp_clhas_k" ]; then
      return 0
    fi
    _sp_clhas_i=$((_sp_clhas_i + 1))
  done
  return 1
}

_sp_conf_layer_del() {
  _sp_cldel_k=${1:-}
  _sp_cldel_cur=""
  _sp_cldel_next_k=""
  _sp_cldel_next_v=""
  _sp_cldel_i=0
  while [ "$_sp_cldel_i" -lt "$SK_CONF_N" ]; do
    eval "_sp_cldel_cur=\${SK_CONF_KEY_${_sp_cldel_i}-}"
    if [ "$_sp_cldel_cur" = "$_sp_cldel_k" ]; then
      _sp_cldel_j=$_sp_cldel_i
      while [ "$_sp_cldel_j" -lt $((SK_CONF_N - 1)) ]; do
        eval "_sp_cldel_next_k=\${SK_CONF_KEY_$((_sp_cldel_j + 1))-}"
        eval "_sp_cldel_next_v=\${SK_CONF_VAL_$((_sp_cldel_j + 1))-}"
        _sp_set_var "SK_CONF_KEY_${_sp_cldel_j}" "$_sp_cldel_next_k"
        _sp_set_var "SK_CONF_VAL_${_sp_cldel_j}" "$_sp_cldel_next_v"
        _sp_cldel_j=$((_sp_cldel_j + 1))
      done
      SK_CONF_N=$((SK_CONF_N - 1))
      unset "SK_CONF_KEY_${SK_CONF_N}" "SK_CONF_VAL_${SK_CONF_N}"
      return 0
    fi
    _sp_cldel_i=$((_sp_cldel_i + 1))
  done
  return 0
}

# conf_init FILE [--format env|dotenv]
conf_init() {
  _sp_ci_file=""
  _sp_ci_format=auto
  _sp_ci_seen=0
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --format)
        if [ "$#" -lt 2 ]; then
          log_error "Usage: conf_init FILE [--format env|dotenv]"
          return 2
        fi
        _sp_ci_format=$2
        shift 2
        ;;
      --format=*)
        _sp_ci_format=${1#--format=}
        shift
        ;;
      --)
        shift
        break
        ;;
      -*)
        log_error "Usage: conf_init FILE [--format env|dotenv]"
        return 2
        ;;
      *)
        if [ "$_sp_ci_seen" -eq 1 ]; then
          log_error "Usage: conf_init FILE [--format env|dotenv]"
          return 2
        fi
        _sp_ci_file=$1
        _sp_ci_seen=1
        shift
        ;;
    esac
  done
  if ! validate_not_empty "$_sp_ci_file"; then
    log_error "configuration file path is required"
    return 2
  fi
  case "$_sp_ci_format" in
    auto | env | dotenv) ;;
    *)
      log_error "invalid configuration format: $_sp_ci_format"
      return 2
      ;;
  esac
  SK_CONF_FILE=$_sp_ci_file
  SK_CONF_FORMAT=$_sp_ci_format
  export SK_CONF_FILE SK_CONF_FORMAT
  _SK_POSIX_CONF=$_sp_ci_file
  if [ "$_sp_ci_format" != "auto" ] && [ -f "$_sp_ci_file" ]; then
    _sp_ci_lineno=0
    while IFS= read -r _sp_ci_line || [ -n "$_sp_ci_line" ]; do
      _sp_ci_lineno=$((_sp_ci_lineno + 1))
      case "$_sp_ci_line" in
        '' | '#'*) continue ;;
      esac
      _sp_conf_assign "$_sp_ci_line" "$_sp_ci_format"
      _sp_ci_rc=$?
      if [ "$_sp_ci_rc" -eq 2 ]; then
        if [ "$_sp_ci_format" = "env" ]; then
          log_warn "skipping invalid configuration line: $_sp_ci_file:$_sp_ci_lineno"
        else
          log_warn "skipping invalid dotenv line: $_sp_ci_file:$_sp_ci_lineno"
        fi
      fi
    done <"$_sp_ci_file"
  fi
  return 0
}

conf_file() { printf '%s\n' "${SK_CONF_FILE:-}"; }
conf_format() { printf '%s\n' "${SK_CONF_FORMAT:-auto}"; }

conf_get() {
  _sp_cg_key=${1:-}
  _sp_cg_default=${2:-}
  _sp_cg_file=${SK_CONF_FILE:-}
  if ! validate_key "$_sp_cg_key"; then
    printf '%s\n' "$_sp_cg_default"
    return 2
  fi
  if _sp_cg_value=$(_sp_conf_layer_get "$_sp_cg_key"); then
    printf '%s\n' "$_sp_cg_value"
    return 0
  fi
  _sp_cg_found=0
  _sp_cg_value=""
  if [ -n "$_sp_cg_file" ] && [ -f "$_sp_cg_file" ]; then
    while IFS= read -r _sp_cg_line || [ -n "$_sp_cg_line" ]; do
      case "$_sp_cg_line" in
        '' | '#'*) continue ;;
      esac
      if _sp_conf_assign "$_sp_cg_line" "${SK_CONF_FORMAT:-auto}"; then
        if [ "$_SP_CONF_PKEY" = "$_sp_cg_key" ]; then
          _sp_cg_value=$_SP_CONF_PVAL
          _sp_cg_found=1
        fi
      fi
    done <"$_sp_cg_file"
  fi
  if [ "$_sp_cg_found" -eq 0 ]; then
    _sp_cg_value=$_sp_cg_default
  fi
  printf '%s\n' "$_sp_cg_value"
  return 0
}

conf_has() {
  _sp_ch_key=${1:-}
  _sp_ch_file=${SK_CONF_FILE:-}
  if ! validate_key "$_sp_ch_key"; then
    return 2
  fi
  if _sp_conf_layer_has "$_sp_ch_key"; then
    return 0
  fi
  if [ -z "$_sp_ch_file" ] || [ ! -f "$_sp_ch_file" ]; then
    return 1
  fi
  while IFS= read -r _sp_ch_line || [ -n "$_sp_ch_line" ]; do
    case "$_sp_ch_line" in
      '' | '#'*) continue ;;
    esac
    if _sp_conf_assign "$_sp_ch_line" "${SK_CONF_FORMAT:-auto}"; then
      if [ "$_SP_CONF_PKEY" = "$_sp_ch_key" ]; then
        return 0
      fi
    fi
  done <"$_sp_ch_file"
  return 1
}

# _sk_posix_valid_name NAME —— 合法的变量名吗（eval 之前必须查）
# 与主库 _sk_is_name 同一口径（拒绝数字开头 —— 否则 ${1ABC-} 会报 bad substitution）
_sk_posix_valid_name() {
  _sp_is_name "${1:-}"
}

conf_get_any() {
  if [ "$#" -lt 1 ]; then
    return 2
  fi
  _sp_cga_key=$1
  _sp_cga_default=${2:-}
  if ! _sk_posix_valid_name "$_sp_cga_key"; then
    printf '%s\n' "$_sp_cga_default"
    return 2
  fi
  # 与主库同一口径：读 shell 变量（不管有没有 export），名字已校验不会注入
  _sp_cga_env=$(_sp_ref_get "$_sp_cga_key")
  if [ -n "$_sp_cga_env" ]; then
    printf '%s\n' "$_sp_cga_env"
    return 0
  fi
  conf_get "$_sp_cga_key" "$_sp_cga_default"
}

conf_load_dotenv() {
  _sp_cld_file=${1:-}
  if ! validate_not_empty "$_sp_cld_file"; then
    log_error "configuration file path is required"
    return 2
  fi
  if [ ! -f "$_sp_cld_file" ] || [ ! -r "$_sp_cld_file" ]; then
    log_error "Required file not found: $_sp_cld_file"
    return 3
  fi
  _sp_cld_lineno=0
  while IFS= read -r _sp_cld_line || [ -n "$_sp_cld_line" ]; do
    _sp_cld_lineno=$((_sp_cld_lineno + 1))
    _sp_conf_assign "$_sp_cld_line" dotenv
    _sp_cld_rc=$?
    case "$_sp_cld_rc" in
      0) _sp_conf_layer_set "$_SP_CONF_PKEY" "$_SP_CONF_PVAL" ;;
      1) ;;
      2) log_warn "skipping invalid dotenv line: $_sp_cld_file:$_sp_cld_lineno" ;;
    esac
  done <"$_sp_cld_file"
  return 0
}

conf_source() {
  _sp_cs_file=${1:-}
  if ! validate_not_empty "$_sp_cs_file"; then
    log_error "configuration file path is required"
    return 2
  fi
  if [ ! -f "$_sp_cs_file" ] || [ ! -r "$_sp_cs_file" ]; then
    log_error "Required file not found: $_sp_cs_file"
    return 3
  fi
  _sp_cs_lineno=0
  while IFS= read -r _sp_cs_line || [ -n "$_sp_cs_line" ]; do
    _sp_cs_lineno=$((_sp_cs_lineno + 1))
    _sp_conf_assign "$_sp_cs_line" dotenv
    _sp_cs_rc=$?
    case "$_sp_cs_rc" in
      0) export "${_SP_CONF_PKEY}=${_SP_CONF_PVAL}" ;;
      1) ;;
      2) log_warn "skipping invalid dotenv line: $_sp_cs_file:$_sp_cs_lineno" ;;
    esac
  done <"$_sp_cs_file"
  return 0
}

conf_set() {
  _sp_cset_key=${1:-}
  _sp_cset_value=${2:-}
  _sp_cset_file=${SK_CONF_FILE:-}
  _sp_cset_fmt=${SK_CONF_FORMAT:-auto}
  if ! validate_key "$_sp_cset_key"; then
    log_error "invalid configuration key: $_sp_cset_key"
    return 2
  fi
  if ! validate_single_line "$_sp_cset_value"; then
    log_error "configuration value must be a single line: $_sp_cset_key"
    return 2
  fi
  if [ -z "$_sp_cset_file" ]; then
    log_error "configuration file is not initialized"
    return 3
  fi
  _sp_cset_origin=$(conf_get "$_sp_cset_key")
  if conf_has "$_sp_cset_key" && [ "$_sp_cset_value" = "$_sp_cset_origin" ]; then
    return 0
  fi
  _sp_cset_dir=$(dirname "$_sp_cset_file") || return 1
  fs_ensure_dir "$_sp_cset_dir" "" || return 1
  _sp_cset_tmp=$(mktemp "$_sp_cset_file.tmp.XXXXXX") || return 1
  _sp_cset_replaced=0
  _sp_cset_werr=0
  if [ -f "$_sp_cset_file" ]; then
    while IFS= read -r _sp_cset_line || [ -n "$_sp_cset_line" ]; do
      if _sp_conf_assign "$_sp_cset_line" "$_sp_cset_fmt" && [ "$_SP_CONF_PKEY" = "$_sp_cset_key" ]; then
        if [ "$_sp_cset_replaced" -eq 0 ]; then
          _sp_conf_render_line "$_sp_cset_line" "$_sp_cset_key" "$_sp_cset_value" "$_sp_cset_fmt" || _sp_cset_werr=1
          _sp_cset_replaced=1
        fi
        continue
      fi
      printf '%s\n' "$_sp_cset_line" || _sp_cset_werr=1
    done <"$_sp_cset_file" >"$_sp_cset_tmp"
  fi
  if [ "$_sp_cset_replaced" -eq 0 ]; then
    _sp_conf_new_line "$_sp_cset_key" "$_sp_cset_value" "$_sp_cset_fmt" >>"$_sp_cset_tmp" || _sp_cset_werr=1
  fi
  if [ "$_sp_cset_werr" -ne 0 ]; then
    rm -f "$_sp_cset_tmp"
    log_error "failed to write the file: $_sp_cset_file"
    return 1
  fi
  chmod 600 "$_sp_cset_tmp" 2>/dev/null || true
  if ! mv -f "$_sp_cset_tmp" "$_sp_cset_file"; then
    rm -f "$_sp_cset_tmp"
    return 1
  fi
  if _sp_conf_layer_has "$_sp_cset_key"; then
    _sp_conf_layer_set "$_sp_cset_key" "$_sp_cset_value"
  fi
  return 0
}

conf_unset() {
  _sp_cu_key=${1:-}
  _sp_cu_file=${SK_CONF_FILE:-}
  _sp_cu_fmt=${SK_CONF_FORMAT:-auto}
  if ! validate_key "$_sp_cu_key"; then
    return 2
  fi
  if ! conf_has "$_sp_cu_key"; then
    return 0
  fi
  if [ -z "$_sp_cu_file" ]; then
    _sp_conf_layer_del "$_sp_cu_key"
    return 0
  fi
  _sp_cu_tmp=$(mktemp "$_sp_cu_file.tmp.XXXXXX") || return 1
  _sp_cu_werr=0
  while IFS= read -r _sp_cu_line || [ -n "$_sp_cu_line" ]; do
    if _sp_conf_assign "$_sp_cu_line" "$_sp_cu_fmt" && [ "$_SP_CONF_PKEY" = "$_sp_cu_key" ]; then
      continue
    fi
    printf '%s\n' "$_sp_cu_line" || _sp_cu_werr=1
  done <"$_sp_cu_file" >"$_sp_cu_tmp"
  if [ "$_sp_cu_werr" -ne 0 ]; then
    rm -f "$_sp_cu_tmp"
    log_error "failed to write the file: $_sp_cu_file"
    return 1
  fi
  chmod 600 "$_sp_cu_tmp" 2>/dev/null || true
  if ! mv -f "$_sp_cu_tmp" "$_sp_cu_file"; then
    rm -f "$_sp_cu_tmp"
    return 1
  fi
  _sp_conf_layer_del "$_sp_cu_key"
  return 0
}

conf_disable() {
  _sp_cd_key=${1:-}
  _sp_cd_file=${SK_CONF_FILE:-}
  _sp_cd_fmt=${SK_CONF_FORMAT:-auto}
  if ! validate_key "$_sp_cd_key"; then
    return 2
  fi
  if ! conf_has "$_sp_cd_key"; then
    return 0
  fi
  if [ -z "$_sp_cd_file" ]; then
    _sp_conf_layer_del "$_sp_cd_key"
    return 0
  fi
  _sp_cd_tmp=$(mktemp "$_sp_cd_file.tmp.XXXXXX") || return 1
  _sp_cd_werr=0
  while IFS= read -r _sp_cd_line || [ -n "$_sp_cd_line" ]; do
    if _sp_conf_assign "$_sp_cd_line" "$_sp_cd_fmt" && [ "$_SP_CONF_PKEY" = "$_sp_cd_key" ]; then
      printf '# %s\n' "$_sp_cd_line" || _sp_cd_werr=1
      continue
    fi
    printf '%s\n' "$_sp_cd_line" || _sp_cd_werr=1
  done <"$_sp_cd_file" >"$_sp_cd_tmp"
  if [ "$_sp_cd_werr" -ne 0 ]; then
    rm -f "$_sp_cd_tmp"
    log_error "failed to write the file: $_sp_cd_file"
    return 1
  fi
  chmod 600 "$_sp_cd_tmp" 2>/dev/null || true
  if ! mv -f "$_sp_cd_tmp" "$_sp_cd_file"; then
    rm -f "$_sp_cd_tmp"
    return 1
  fi
  _sp_conf_layer_del "$_sp_cd_key"
  return 0
}

conf_keys() {
  _sp_ck_file=${SK_CONF_FILE:-}
  _sp_ck_layer_k=""
  _sp_ck_i=0
  while [ "$_sp_ck_i" -lt "$SK_CONF_N" ]; do
    eval "_sp_ck_layer_k=\${SK_CONF_KEY_${_sp_ck_i}-}"
    printf '%s\n' "$_sp_ck_layer_k"
    _sp_ck_i=$((_sp_ck_i + 1))
  done
  if [ -z "$_sp_ck_file" ] || [ ! -f "$_sp_ck_file" ]; then
    return 0
  fi
  while IFS= read -r _sp_ck_line || [ -n "$_sp_ck_line" ]; do
    case "$_sp_ck_line" in
      '' | '#'*) continue ;;
    esac
    if _sp_conf_assign "$_sp_ck_line" "${SK_CONF_FORMAT:-auto}"; then
      if [ -n "$_SP_CONF_PKEY" ] && ! _sp_conf_layer_has "$_SP_CONF_PKEY"; then
        printf '%s\n' "$_SP_CONF_PKEY"
      fi
    fi
  done <"$_sp_ck_file"
  return 0
}

_SK_POSIX_CONF=""

# ---- 版本比较（纯 POSIX 分段比较）----

# ver_cmp A B —— -1 / 0 / 1
# _sk_posix_ver_valid —— 版本号形状对不对
#
# 与 bash core 的 _sk_ver_valid 同一口径：核心必须以数字开头、
# 只含数字与点；后缀非空、无空标识符、无首尾点。
_sk_posix_ver_valid() {
  _sp_vv_v=$1
  _sp_vv_core=$_sp_vv_v
  case "$_sp_vv_v" in
    '' | *[!0-9A-Za-z.-]*) return 1 ;;
  esac
  case "$_sp_vv_v" in
    [0-9]*) ;;
    *) return 1 ;;
  esac
  case "$_sp_vv_v" in
    *-*)
      _sp_vv_core=${_sp_vv_v%%-*}
      _sp_vv_pre=${_sp_vv_v#*-}
      case "$_sp_vv_pre" in
        '' | .* | *. | *..*) return 1 ;;
      esac
      ;;
  esac
  case "$_sp_vv_core" in
    '' | *[!0-9.]*) return 1 ;;
  esac
  case "$_sp_vv_core" in
    [0-9]*) return 0 ;;
  esac
  return 1
}

# _sk_posix_ver_field —— 取核心的第 n 段（缺省补 0）
_sk_posix_ver_field() {
  _sp_vf_v=$1
  _sp_vf_n=$2
  _sp_vf_i=0
  while [ "$_sp_vf_i" -le "$_sp_vf_n" ]; do
    case "$_sp_vf_v" in
      *.*)
        _sp_vf_part=${_sp_vf_v%%.*}
        _sp_vf_v=${_sp_vf_v#*.}
        ;;
      *)
        _sp_vf_part=$_sp_vf_v
        _sp_vf_v=""
        ;;
    esac
    if [ "$_sp_vf_i" -eq "$_sp_vf_n" ]; then
      [ -n "$_sp_vf_part" ] || _sp_vf_part=0
      printf '%s' "$_sp_vf_part"
      return 0
    fi
    if [ -z "$_sp_vf_v" ]; then
      printf '%s' "0"
      return 0
    fi
    _sp_vf_i=$((_sp_vf_i + 1))
  done
  printf '%s' "0"
  return 0
}

# _sk_posix_ver_pre_cmp —— 预发布后缀比较（点分隔的标识符逐段比）
#
# 数字段按数值比（去掉前导零再比，否则 08 < 9 会判错）；
# 数字段 vs 字母段：数字段**更小**（semver 口径：1.0-alpha < 1.0-beta）；
# 字母段按字符串比。
_sk_posix_ver_pre_cmp() {
  _sp_pc_a=$1
  _sp_pc_b=$2
  while [ -n "$_sp_pc_a" ] || [ -n "$_sp_pc_b" ]; do
    case "$_sp_pc_a" in
      *.*)
        _sp_pc_x=${_sp_pc_a%%.*}
        _sp_pc_a=${_sp_pc_a#*.}
        ;;
      *)
        _sp_pc_x=$_sp_pc_a
        _sp_pc_a=""
        ;;
    esac
    case "$_sp_pc_b" in
      *.*)
        _sp_pc_y=${_sp_pc_b%%.*}
        _sp_pc_b=${_sp_pc_b#*.}
        ;;
      *)
        _sp_pc_y=$_sp_pc_b
        _sp_pc_b=""
        ;;
    esac
    if [ -z "$_sp_pc_x" ] && [ -n "$_sp_pc_y" ]; then
      printf '%s' "-1"
      return 0
    fi
    if [ -n "$_sp_pc_x" ] && [ -z "$_sp_pc_y" ]; then
      printf '%s' "1"
      return 0
    fi
    if [ -z "$_sp_pc_x" ]; then
      printf '%s' "0"
      return 0
    fi
    case "$_sp_pc_x" in
      *[!0-9]*)
        case "$_sp_pc_y" in
          *[!0-9]*)
            if [ "$_sp_pc_x" = "$_sp_pc_y" ]; then
              :
            elif [ "$_sp_pc_x" \!= "$_sp_pc_y" ]; then
              # POSIX 不定义字符串的 < 比较（shellcheck SC3012：\< 在 POSIX sh 里
              # 是未定义行为，dash 与 ash 的行为也不保证一致）⇒ 改用 sort 的
              # 字典序：sort 在 POSIX 里是**指定**的（按当前 locale 的 collation）。
              if printf '%s\n%s\n' "$_sp_pc_x" "$_sp_pc_y" | sort | head -n 1 | grep -qxF "$_sp_pc_x"; then
                printf '%s' "-1"
                return 0
              fi
              printf '%s' "1"
              return 0
            fi
            ;;
          *)
            printf '%s' "1"
            return 0
            ;;
        esac
        ;;
      *)
        case "$_sp_pc_y" in
          *[!0-9]*)
            printf '%s' "-1"
            return 0
            ;;
          *)
            # 去前导零：**不能**用 $((10#...)) —— 那是 bash 扩展，
            # dash / busybox ash 不认（实测报 "arithmetic expression:
            # expecting EOF" ⇒ 整个比较静默返回空）。
            # POSIX 的做法：把前导零剥掉；全零就是 0。
            _sp_pc_nx=$_sp_pc_x
            while [ "${_sp_pc_nx#0}" != "$_sp_pc_nx" ] && [ "${#_sp_pc_nx}" -gt 1 ]; do
              _sp_pc_nx=${_sp_pc_nx#0}
            done
            _sp_pc_ny=$_sp_pc_y
            while [ "${_sp_pc_ny#0}" != "$_sp_pc_ny" ] && [ "${#_sp_pc_ny}" -gt 1 ]; do
              _sp_pc_ny=${_sp_pc_ny#0}
            done
            if [ "$_sp_pc_nx" -lt "$_sp_pc_ny" ]; then
              printf '%s' "-1"
              return 0
            fi
            if [ "$_sp_pc_nx" -gt "$_sp_pc_ny" ]; then
              printf '%s' "1"
              return 0
            fi
            ;;
        esac
        ;;
    esac
  done
  printf '%s' "0"
  return 0
}

ver_cmp() {
  if [ "$#" -lt 2 ]; then
    return 2
  fi
  # 剥 v / V 前缀（bash core 同一口径：#173）
  _sp_vc_a=$1
  _sp_vc_b=$2
  case "$_sp_vc_a" in
    v*) _sp_vc_a=${_sp_vc_a#v} ;;
    V*) _sp_vc_a=${_sp_vc_a#V} ;;
  esac
  case "$_sp_vc_b" in
    v*) _sp_vc_b=${_sp_vc_b#v} ;;
    V*) _sp_vc_b=${_sp_vc_b#V} ;;
  esac
  if ! _sk_posix_ver_valid "$_sp_vc_a" || ! _sk_posix_ver_valid "$_sp_vc_b"; then
    return 2
  fi
  # 核心与预发布分开比（bash core 同一口径：#173）
  _sp_vc_core_a=$_sp_vc_a
  _sp_vc_core_b=$_sp_vc_b
  _sp_vc_pre_a=""
  _sp_vc_pre_b=""
  case "$_sp_vc_a" in
    *-*)
      _sp_vc_core_a=${_sp_vc_a%%-*}
      _sp_vc_pre_a=${_sp_vc_a#*-}
      ;;
  esac
  case "$_sp_vc_b" in
    *-*)
      _sp_vc_core_b=${_sp_vc_b%%-*}
      _sp_vc_pre_b=${_sp_vc_b#*-}
      ;;
  esac
  _sp_vc_i=0
  while [ "$_sp_vc_i" -lt 32 ]; do
    _sp_vc_x=$(_sk_posix_ver_field "$_sp_vc_core_a" "$_sp_vc_i")
    _sp_vc_y=$(_sk_posix_ver_field "$_sp_vc_core_b" "$_sp_vc_i")
    if [ "$_sp_vc_x" -lt "$_sp_vc_y" ]; then
      printf '%s\n' -1
      return 0
    fi
    if [ "$_sp_vc_x" -gt "$_sp_vc_y" ]; then
      printf '%s\n' 1
      return 0
    fi
    _sp_vc_i=$((_sp_vc_i + 1))
  done
  # 核心相等，接着比预发布（semver 口径：正式版 > 同核心的预发布）
  if [ -z "$_sp_vc_pre_a" ] && [ -z "$_sp_vc_pre_b" ]; then
    printf '%s\n' 0
    return 0
  fi
  if [ -z "$_sp_vc_pre_a" ]; then
    printf '%s\n' 1
    return 0
  fi
  if [ -z "$_sp_vc_pre_b" ]; then
    printf '%s\n' -1
    return 0
  fi
  printf '%s\n' "$(_sk_posix_ver_pre_cmp "$_sp_vc_pre_a" "$_sp_vc_pre_b")"
  return 0
}

# ver_gt A B —— A > B 吗
ver_gt() {
  _sp_vg=$(ver_cmp "$1" "$2") || return $?
  [ "$_sp_vg" = "1" ]
}

# ver_lt A B —— A < B 吗
ver_lt() {
  _sp_vl=$(ver_cmp "$1" "$2") || return $?
  [ "$_sp_vl" = "-1" ]
}

# ver_eq A B —— A == B 吗
ver_eq() {
  _sp_ve=$(ver_cmp "$1" "$2") || return $?
  [ "$_sp_ve" = "0" ]
}

# ---- 单实例锁 ----

# _sk_posix_lock_path NAME —— 锁的路径
_sk_posix_lock_path() {
  printf '%s/shellkit-%s.lock\n' "${SHELLKIT_LOCK_DIR:-${TMPDIR:-/tmp}}" "${1:-}"
}

# lock_acquire NAME [TIMEOUT] —— 拿锁（拿到即进清理栈）
lock_acquire() {
  case "${1:-}" in
    '' | . | .. | *[!A-Za-z0-9_.-]*)
      log_error "invalid lock name: ${1:-}"
      return 2
      ;;
  esac
  _sp_lk_path=$(_sk_posix_lock_path "$1")
  _sp_lk_wait=${2:-0}
  case "$_sp_lk_wait" in
    '' | *[!0-9]*) _sp_lk_wait=0 ;;
  esac
  _sp_lk_tries=0
  _sp_lk_stale=0
  while :; do
    if mkdir "$_sp_lk_path" 2>/dev/null; then
      printf '%s\n' "$$" >"$_sp_lk_path/pid" 2>/dev/null || true
      # 与主库 _sk_lock_hook 同一口径：清理栈里挂的是**静默**清理，
      # 不是公开的 lock_release —— 否则退出时碰到别人的锁会多打一条错误。
      trap_push "_sk_posix_lock_cleanup $1"
      trap_install
      return 0
    fi
    # mkdir 失败有两种原因，必须分开（#172）：
    #   a) 锁目录已经存在 ⇒ 真的有人在持锁；
    #   b) 建不出来（父路径不存在 / 权限不足 / 父级不是目录）
    #      ⇒ **不是**「有人在持锁」⇒ 再重试多少次都没用。
    # 原来这两种都落进「回收僵尸锁」分支 ⇒ mkdir 永远失败 ⇒
    # rm -rf + sleep 1 无限循环 ⇒ **零输出**（连错都没报）⇒
    # 设备侧脚本静默挂死。
    if [ ! -d "$_sp_lk_path" ]; then
      log_error "cannot create the lock directory: $_sp_lk_path"
      return 3
    fi
    _sp_lk_pid=$(cat "$_sp_lk_path/pid" 2>/dev/null || true)
    if [ -n "$_sp_lk_pid" ] && kill -0 "$_sp_lk_pid" 2>/dev/null; then
      # 与主库同一口径：被活着的实例占用 ⇒ 退 3（SK_PRECOND），消息带锁目录路径
      log_error "another instance is running: $1 ($_sp_lk_path)"
      return 3
    fi
    # 僵尸锁：持有者已经没了 ⇒ 回收（但只回收有限次）
    if [ "$_sp_lk_stale" -lt 3 ]; then
      _sp_lk_stale=$((_sp_lk_stale + 1))
      rm -rf "$_sp_lk_path" 2>/dev/null || true
      continue
    fi
    if [ "$_sp_lk_wait" -gt 0 ] && [ "$_sp_lk_tries" -ge "$_sp_lk_wait" ]; then
      log_error "another instance is running: $1 ($_sp_lk_path)"
      return 3
    fi
    _sp_lk_tries=$((_sp_lk_tries + 1))
    sleep 1
  done
}

# lock_release NAME —— 放锁
lock_release() {
  # 与主库 _sk_lock_name_ok 同一口径：名字会变成路径，必须先挡住 ../ 与斜杠
  case "${1:-}" in
    '' | . | .. | *[!A-Za-z0-9_.-]*)
      log_error "invalid lock name: ${1:-}"
      return 2
      ;;
  esac
  _sp_lr_path=$(_sk_posix_lock_path "$1")
  if [ ! -d "$_sp_lr_path" ]; then
    # 锁已经不在了 ⇒ 但清理栈里可能还挂着一条清理 ⇒ 照样摘掉，
    # 否则退出时它还会再跑一次（那时锁可能已经被别人拿到了）。
    _sk_posix_trap_forget "_sk_posix_lock_cleanup $1"
    return 0
  fi
  # 只删**自己持有**的锁（#171）：
  # 原来无条件 rm -rf ⇒ 手动释放后锁被别人拿到 ⇒ 退出清理栈再跑一次
  # release ⇒ 把**别人**的锁删掉 ⇒ 两边都能进临界区 ⇒ 互斥静默失效。
  _sp_lr_pid=$(cat "$_sp_lr_path/pid" 2>/dev/null || true)
  # pid 文件缺失/为空时也不能当自己的锁删（与主库 [ "$__pid" != "$$" ] 一致）
  if [ "$_sp_lr_pid" != "$$" ]; then
    log_error "lock is held by another process: $1 (pid ${_sp_lr_pid:-?})"
    return 3
  fi
  rm -rf "$_sp_lr_path" 2>/dev/null || true
  # 告诉清理栈「这条已经手工做过了」⇒ 退出时不要再跑。
  _sk_posix_trap_forget "_sk_posix_lock_cleanup $1"
  return 0
}

# require_root —— 必须是 root 运行；否则返回 3（SK_PRECOND）
require_root() {
  if [ "$(id -u 2>/dev/null)" = "0" ]; then
    return 0
  fi
  log_error "This action must be run as root"
  return 3
}

# require_file PATH... —— 零参数返回 2（SK_USAGE）；有文件不存在返回 3（SK_PRECOND）
require_file() {
  if [ "$#" -lt 1 ]; then
    log_error "Usage: require_file PATH..."
    return 2
  fi
  for _sp_rf in "$@"; do
    if [ ! -e "$_sp_rf" ]; then
      log_error "Required file not found: $_sp_rf"
      return 3
    fi
  done
  return 0
}

# _sk_posix_lock_cleanup NAME —— 退出时的静默锁清理（对应主库 _sk_lock_cleanup_all）
#
# 只删**自己持有**的锁；别人的锁（或空 pid）不碰、也不报错 ——
# 「拒绝并打印 lock is held by another process」是手动调 lock_release 时的语义。
_sk_posix_lock_cleanup() {
  _sp_lc_dir=$(_sk_posix_lock_path "${1:-}")
  _sp_lc_pid=$(cat "$_sp_lc_dir/pid" 2>/dev/null || true)
  if [ -n "${_sp_lc_pid:-}" ] && [ "$_sp_lc_pid" = "$$" ]; then
    rm -rf "$_sp_lc_dir" 2>/dev/null || true
  fi
  _sk_posix_trap_forget "_sk_posix_lock_cleanup ${1:-}"
  return 0
}

# lock_held NAME —— 返回码判断是否被占；被占时 stdout 输出持有者 pid
lock_held() {
  # 与主库 lock_held 同一口径：非法锁名静默退 2（不打印日志）
  case "${1:-}" in
    '' | . | .. | *[!A-Za-z0-9_.-]*) return 2 ;;
  esac
  _sp_lh_dir=$(_sk_posix_lock_path "$1")
  if [ ! -d "$_sp_lh_dir" ]; then
    return 1
  fi
  _sp_lh_pid=$(cat "$_sp_lh_dir/pid" 2>/dev/null || true)
  printf '%s\n' "${_sp_lh_pid:-}"
  return 0
}

# ---- 机器可读状态 ----

# status_is_machine —— 现在是机器模式吗
status_is_machine() {
  [ "${SHELLKIT_STATUS_MODE:-human}" = "machine" ]
}

# status_state_valid STATE —— 状态码合法吗
status_state_valid() {
  case "${1:-}" in
    not_installed | installed | installed:running | installed:stopped | configured | not_configured | n/a)
      return 0
      ;;
  esac
  return 1
}

# status_emit STATE HUMAN_MSG —— 输出状态
status_emit() {
  # 与主库同一口径：state 与 human 两个参数，缺参不报错（主库退 0），
  # human 文案用 %b 打印（解释 \n \t 这类转义）。曾用 %s ⇒ 转义被当字面量。
  _sp_se_state=${1:-}
  _sp_se_human=${2:-}
  if status_is_machine; then
    printf 'STATE=%s\n' "$_sp_se_state"
  else
    printf '%b\n' "$_sp_se_human"
  fi
  return 0
}

# status_version VERSION —— 机器模式下输出 VERSION 行
status_version() {
  if status_is_machine; then
    printf 'VERSION=%s\n' "${1:-}"
  fi
  return 0
}

# status_extra KEY=VALUE —— 机器模式下输出 EXTRA 行
status_extra() {
  if status_is_machine; then
    printf 'EXTRA=%s\n' "${1:-}"
  fi
  return 0
}

# ---- 进程与看门狗（设备侧那一层）----
#
# 这一层与主库的 proc_* **同名同语义**（返回码一致）：
# 主库那一份靠 bash 的作业控制（set -m）让后台任务自带进程组，
# 设备侧的 busybox ash 上没有作业控制 ⇒ 进程组得靠 setsid 拿。
#
# 三条**实测**出来的约束（busybox 1.36 容器里逐条验过，不是推测）：
#
#   1. 整组杀不能带 --：
#      busybox 与 dash 都把 -- 当成 pid（busybox 报 "invalid number '--'"，
#      dash 报 "Illegal number: -"）⇒ 必须用 kill -TERM -PGID（负号紧跟数字）。
#      而 bash 只认带 -- 的写法（把 -PGID 当成信号名）⇒ 两种都试。
#   2. busybox 的 ps 不认 -p（"ps: invalid option -- 'p'"），也不认 stat=
#      的表头抑制 ⇒ 状态与进程组都从 /proc/<pid>/stat 取，ps 只当兜底。
#   3. busybox 的 setsid 在非交互 shell 里**不 fork**（父进程拿到的 $! 就是
#      最终那条命令的 pid）；但「已经是组长」时它会 fork ⇒
#      pid 让**子进程自己写**（exec 不改 pid ⇒ 写的必然是真正那条命令）。
#
# 与主库同名 ⇒ 两份**不要同时加载**：bash 后定义覆盖先定义，
# 同时加载时后加载的那份会顶掉先加载的那份（语义一致，差别只在能不能拿到
# 进程组）。按需只加载一份。

# _sk_posix_proc_dir_trusted DIR —— 这个已经存在的目录能不能当运行时目录
#
#   只看「不是软链」不够：/tmp 是共享目录，攻击者可以先把目录建好（自己所有、777）
#   ⇒ 我们 mkdir -p 对已存在的目录什么也不做 ⇒ pid 文件落在别人的目录里 ⇒
#   他能改写内容（-1、别人的 pid）⇒ proc_stop 照单执行。
#   判据：所有者是当前用户、组与其他人都不可写（只读放行：755 是 mkdir -p 的默认）。
#
#   用 ls -ldn 而不是 stat：stat 不是 POSIX 命令（设备侧 busybox 不一定有）；
#   -n = 数字 uid/gid，不查用户名。只取前两个字段（权限位 / 数字 uid），
#   目录名里有空格或通配符都不影响它们。
_sk_posix_proc_dir_trusted() {
  _sp_pdt_d="${1:-}"
  _sp_pdt_uid=$(id -u 2>/dev/null) || return 1
  [ -n "$_sp_pdt_uid" ] || return 1
  # shellcheck disable=SC2012 # find 给不出「所有者 + 权限位」的可移植口径
  # （GNU 的 -printf 不是 POSIX / busybox 都有；ls -ldn 是唯一可移植读法，
  #  且这里只取前两个字段 —— 目录名里有空格、通配符都不参与解析）
  _sp_pdt_meta=$(ls -ldn "$_sp_pdt_d" 2>/dev/null | awk '{ print $1 " " $3; exit }')
  [ -n "$_sp_pdt_meta" ] || return 1
  _sp_pdt_perm=${_sp_pdt_meta%% *}
  _sp_pdt_owner=${_sp_pdt_meta#* }
  # 至少 10 位（macOS 的 ls 会在权限位后加 @/+ 表示扩展属性/ACL，不能要求正好 10 位）
  case "$_sp_pdt_perm" in
    ??????????*) ;;
    *) return 1 ;;
  esac
  # -n 被忽略（有些精简 ls）时第三列是用户名 ⇒ 两种写法都认，取不到就拒
  [ "$_sp_pdt_owner" = "$_sp_pdt_uid" ] || [ "$_sp_pdt_owner" = "$(id -un 2>/dev/null)" ] || return 1
  # 权限位是 d rwx rwx rwx：第 6 位是组写位，第 9 位是其他人写位
  _sp_pdt_rest=${_sp_pdt_perm#?????}
  case "$_sp_pdt_rest" in w*) return 1 ;; esac
  _sp_pdt_rest=${_sp_pdt_perm#????????}
  case "$_sp_pdt_rest" in w*) return 1 ;; esac
  return 0
}

# _sk_posix_proc_dir —— 运行时目录（pid 文件与日志都在这儿）
_sk_posix_proc_dir() {
  _sp_pd_dir="${SHELLKIT_PROC_DIR:-}"
  if [ -z "$_sp_pd_dir" ]; then
    _sp_pd_dir="${TMPDIR:-/tmp}/shellkit-proc-$(id -u 2>/dev/null || printf '0')"
  fi
  if [ -L "$_sp_pd_dir" ]; then
    log_error "refusing to use a symlinked runtime directory: $_sp_pd_dir"
    return 3
  fi
  if [ ! -d "$_sp_pd_dir" ]; then
    mkdir -p "$_sp_pd_dir" 2>/dev/null || {
      log_error "cannot create the runtime directory: $_sp_pd_dir"
      return 3
    }
    chmod 700 "$_sp_pd_dir" 2>/dev/null || true
  fi
  # 「建得出来」不等于「可以信任」：目录可能本来就存在（别人建的）；
  # 建完也要验 —— 建与验之间被抢先落一个同名目录，就是同一个洞。
  if ! _sk_posix_proc_dir_trusted "$_sp_pd_dir"; then
    log_error "refusing to use an unsafe runtime directory (must be owned by the current user and not writable by other users): $_sp_pd_dir"
    return 3
  fi
  printf '%s' "$_sp_pd_dir"
}

# _sk_posix_proc_valid_name NAME —— 名字能不能当文件名的组成部分
#   名字会变成路径（<name>.pid）⇒ 带 / 或 .. 的名字能写到目录之外。
_sk_posix_proc_valid_name() {
  case "${1:-}" in
    '' | . | ..) return 1 ;;
    *[!A-Za-z0-9._-]*) return 1 ;;
  esac
  return 0
}

# _sk_posix_proc_valid_pid PID —— pid 文件里的内容能不能当 pid 用（只认正整数）
#
#   pid 文件是磁盘上的状态：kill -0 -1 会成功（发给当前用户所有进程）
#   ⇒ 「-1」会被判成「进程还活着」；随后 kill -TERM -1 会打掉调用方
#   自己的所有进程。0（整个进程组）、带空格、空串同理，一律不当 pid 用。
_sk_posix_proc_valid_pid() {
  case "${1:-}" in
    '' | *[!0-9]*) return 1 ;;
    0*) return 1 ;;
  esac
  return 0
}

# _sk_posix_sleep_frac SECONDS —— 小数秒的 sleep
#   精简系统的 sleep 可能只认整数秒 ⇒ 先探一次，不行就退化成 1 秒。
_SK_POSIX_FRACT_SLEEP=unknown
_sk_posix_sleep_frac() {
  if [ "$_SK_POSIX_FRACT_SLEEP" = "unknown" ]; then
    if sleep 0.05 2>/dev/null; then
      _SK_POSIX_FRACT_SLEEP=yes
    else
      _SK_POSIX_FRACT_SLEEP=no
    fi
  fi
  if [ "$_SK_POSIX_FRACT_SLEEP" = "yes" ]; then
    sleep "${1:-1}"
  else
    sleep 1
  fi
}

# _sk_posix_proc_stat_fields PID —— /proc/<pid>/stat 里我们要的那几段
#
# 格式：pid (comm) state ppid pgrp session …
# comm 里可能有空格与括号 ⇒ 只能从**最后一个右括号**之后开始切。
# shellcheck disable=SC2086
_sk_posix_proc_stat_fields() {
  _sp_sf_pid="${1:-}"
  [ -n "$_sp_sf_pid" ] || return 1
  [ -r "/proc/$_sp_sf_pid/stat" ] || return 1
  _sp_sf_rest=$(sed 's/^.*) //' "/proc/$_sp_sf_pid/stat" 2>/dev/null || true)
  # shellcheck disable=SC2086
  set -- $_sp_sf_rest
  # $1=state $2=ppid $3=pgrp $4=session
  [ "$#" -ge 3 ] || return 1
  printf '%s %s %s' "${1:-}" "${2:-}" "${3:-}"
  return 0
}

# _sk_posix_proc_state PID —— 这个进程的状态字符（S / R / Z …）
#
# 查不到就返回 1（调用方按「查不到状态」处理：判据变粗，但绝不误杀）。
_sk_posix_proc_state() {
  _sp_st_pid="${1:-}"
  [ -n "$_sp_st_pid" ] || return 1
  _sp_st_fields=$(_sk_posix_proc_stat_fields "$_sp_st_pid") || _sp_st_fields=""
  if [ -n "$_sp_st_fields" ]; then
    # shellcheck disable=SC2086
    set -- $_sp_st_fields
    printf '%s' "${1:-}"
    return 0
  fi
  # 兜底：ps 的最后一行（busybox 会先打一行表头，表头不是状态）
  _sp_st_stat=$(ps -o stat= -p "$_sp_st_pid" 2>/dev/null | tail -n 1 | tr -d '[:space:]' || true)
  [ -n "$_sp_st_stat" ] || return 1
  printf '%s' "$_sp_st_stat"
  return 0
}

# _sk_posix_proc_state_is_dead STATE —— 这个状态算不算「已经没了」
#
# 僵尸（Z）与正在消亡（X）都算没了：它们还在进程表里，但 kill -0 对它们
# **仍然成功** ⇒ 只用 kill -0 判活会把僵尸当成活进程 ⇒ pid 文件永远清不掉、
# 看门狗永远以为进程还在（手写看门狗最常见的坑）。
_sk_posix_proc_state_is_dead() {
  case "${1:-}" in
    Z* | X*) return 0 ;;
  esac
  return 1
}

# _sk_posix_proc_alive PID —— 这个 pid 上还有活进程吗
#   查不到状态时退化成 kill -0（判据变粗：僵尸会被当成活着，pid 文件不会自动清）。
_sk_posix_proc_alive() {
  _sp_pa_pid="${1:-}"
  # 先判内容再问内核：kill -0 对 -1 / 0 这种「不是 pid 的 pid」也会成功
  _sk_posix_proc_valid_pid "$_sp_pa_pid" || return 1
  kill -0 "$_sp_pa_pid" 2>/dev/null || return 1
  _sp_pa_state=$(_sk_posix_proc_state "$_sp_pa_pid") || _sp_pa_state=""
  if [ -n "$_sp_pa_state" ] && _sk_posix_proc_state_is_dead "$_sp_pa_state"; then
    return 1
  fi
  return 0
}

# _sk_posix_proc_start_token PID —— 这个 pid 的启动标识（用来识别 pid 复用）
#
#   pid 会被复用：pid 文件里那个数字对应的进程死了之后，同一个 pid 可能落到
#   别的进程上 ⇒ 只凭数字就 kill 会打到无关进程上。
#     Linux     —— /proc/<pid>/stat 去掉 pid 与 comm 之后的第 20 段（启动滴答数）；
#     BSD/macOS —— ps -o lstart=（LC_ALL=C 钉死措辞、TZ=UTC 钉住时区：
#                  调用方中途改 TZ 不会让同一进程算出两个 token）。
#   取不到返回 1 ⇒ 调用方退化成「只凭 pid」（老行为）。
_sk_posix_proc_start_token() {
  _sp_tok_pid="${1:-}"
  _sk_posix_proc_valid_pid "$_sp_tok_pid" || return 1
  _sp_tok_rest=$(sed 's/^.*) //' "/proc/$_sp_tok_pid/stat" 2>/dev/null || true)
  if [ -n "$_sp_tok_rest" ]; then
    # shellcheck disable=SC2086
    set -- $_sp_tok_rest
    if [ "$#" -ge 20 ]; then
      printf 'lin:%s' "${20}"
      return 0
    fi
  fi
  _sp_tok_rest=$(LC_ALL=C TZ=UTC ps -o lstart= -p "$_sp_tok_pid" 2>/dev/null | tail -n 1 | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
  [ -n "$_sp_tok_rest" ] || return 1
  printf 'ps:%s' "$_sp_tok_rest"
}

# _sk_posix_proc_identity_ok DIR NAME PID —— pid 文件里那个 pid 还是当初那一个进程吗
#
#   身份文件不存在（老版本起的进程）或读不出启动标识 ⇒ 判不了 ⇒ 放行（老行为）；
#   判得了就必须逐字相同，不同就是 pid 被复用 ⇒ 调用方不许 kill。
_sk_posix_proc_identity_ok() {
  _sp_ido_dir="${1:-}"
  _sp_ido_name="${2:-}"
  _sp_ido_pid="${3:-}"
  _sp_ido_rec=$(cat "$_sp_ido_dir/$_sp_ido_name.start" 2>/dev/null || true)
  [ -n "$_sp_ido_rec" ] || return 0
  _sp_ido_cur=$(_sk_posix_proc_start_token "$_sp_ido_pid") || return 0
  [ "$_sp_ido_rec" = "$_sp_ido_cur" ]
}

# _sk_posix_proc_pgid PID —— 这个进程的进程组 id
_sk_posix_proc_pgid() {
  _sp_pg_pid="${1:-}"
  [ -n "$_sp_pg_pid" ] || return 1
  _sp_pg_fields=$(_sk_posix_proc_stat_fields "$_sp_pg_pid") || _sp_pg_fields=""
  if [ -n "$_sp_pg_fields" ]; then
    # shellcheck disable=SC2086
    set -- $_sp_pg_fields
    printf '%s' "${3:-}"
    return 0
  fi
  _sp_pg_out=$(ps -o pgid= -p "$_sp_pg_pid" 2>/dev/null | tr -d '[:space:]' || true)
  [ -n "$_sp_pg_out" ] || return 1
  printf '%s' "$_sp_pg_out"
  return 0
}

# _sk_posix_proc_self_pgid —— 调用方自己所在的进程组
_sk_posix_proc_self_pgid() {
  _sk_posix_proc_pgid "$$"
}

# _sk_posix_proc_group_of PID —— 这个进程能不能「整组停」
#
# 判据只有这一处（别在别处再写一遍）：
#   目标自己就是组长（pgid == pid）**且**那个组不是调用方自己的组。
# 少一条的后果：
#   - 不查 pgid == pid ⇒ 可能打到别人的组；
#   - 不查 pgid != 自己的组 ⇒ **自杀**：脚本被自己组的信号打死，
#     退出码 143，看着像「被信号停掉」，其实是我们自己动的手。
_sk_posix_proc_group_of() {
  _sp_go_pid="${1:-}"
  [ -n "$_sp_go_pid" ] || return 1
  _sp_go_pgid=$(_sk_posix_proc_pgid "$_sp_go_pid") || return 1
  [ "$_sp_go_pgid" = "$_sp_go_pid" ] || return 1
  _sp_go_self=$(_sk_posix_proc_self_pgid) || return 1
  [ -n "$_sp_go_self" ] || return 1
  [ "$_sp_go_pgid" != "$_sp_go_self" ] || return 1
  printf '%s' "$_sp_go_pgid"
  return 0
}

# _sk_posix_proc_group_pids PGID —— 这个组里还有哪些 pid
#
# 扫 /proc 而不是问 ps：busybox 的 ps 不认 -p，输出格式也不可控。
_sk_posix_proc_group_pids() {
  _sp_gp_pgid="${1:-}"
  [ -n "$_sp_gp_pgid" ] || return 0
  awk -v g="$_sp_gp_pgid" '
    {
      line = $0
      last = 0
      while (match(line, /\)[ \t]/)) {
        last = RSTART
        line = substr(line, RSTART + 1)
      }
      if (last == 0) next
      rest = substr($0, last + 2)
      n = split(rest, f, /[ \t]+/)
      if (n < 3) next
      if (f[3] != g) next
      pid = $1
      sub(/^[ \t]+/, "", pid)
      print pid
    }
  ' /proc/[0-9]*/stat 2>/dev/null || true
  return 0
}

# _sk_posix_proc_group_busy PGID —— 这个组里还有活着的进程吗（僵尸不算）
_sk_posix_proc_group_busy() {
  _sp_gb_pgid="${1:-}"
  [ -n "$_sp_gb_pgid" ] || return 1
  _sp_gb_pids=$(_sk_posix_proc_group_pids "$_sp_gb_pgid")
  for _sp_gb_pid in $_sp_gb_pids; do
    if _sk_posix_proc_alive "$_sp_gb_pid"; then
      return 0
    fi
  done
  return 1
}

# _sk_posix_kill_group SIGNAL PGID —— 整组停
#
# ⚠ 信号名**必须带前导 -**（kill -TERM，不是 kill TERM）：
#   busybox 的 kill 认不带横杠的信号名（把 "TERM" 当信号），
#   而 dash 与 bash 会把它当成**一个 pid** ⇒ "TERM: Illegal number"
#   ⇒ 整组杀根本没发生 ⇒ 进程停不掉（退出码 3）。
#   同一份代码在三种 shell 上三种结果，而且**只在有 setsid 的机器上**
#   才走到这条路（macOS 没有 setsid ⇒ 走「只停主进程」的降级 ⇒ 看不出来）。
#
# 两种 pid 写法都试（实测）：
#   kill -TERM -- -1234  —— bash 认；busybox 报 "invalid number '--'"，
#                           dash 报 "Illegal number: -"
#   kill -TERM -1234     —— busybox / dash / bash 都认（负 pid = 进程组）
_sk_posix_kill_group() {
  _sp_kg_sig="${1:-TERM}"
  _sp_kg_pgid="${2:-}"
  [ -n "$_sp_kg_pgid" ] || return 1
  kill "-$_sp_kg_sig" -- "-$_sp_kg_pgid" 2>/dev/null && return 0
  kill "-$_sp_kg_sig" "-$_sp_kg_pgid" 2>/dev/null && return 0
  return 1
}

# _sk_posix_proc_spawn PIDFILE LOGFILE COMMAND... —— 引导一个后台进程
#
# pid 由**子进程自己写**（而不是父进程拿 $!）：setsid 在「已经是组长」时会
# fork ⇒ 那时 $! 是 setsid 的 pid，不是真正那条命令的 pid ⇒ 父进程记下来的
# pid 指向一个马上就退出的进程 ⇒ 探活永远失败、pid 文件永远清不掉。
# 子进程写的是 exec 之后那条命令的 pid（exec 不改 pid）⇒ 一定是它。
#
# 脱离终端三级退化（按可用性）：
#   setsid —— 有就优先：顺便给一个新会话与新进程组 ⇒ 整组停止才做得到；
#   nohup  —— 只解决 SIGHUP，没有新进程组 ⇒ 整组停止退化成只停主进程；
#   子 shell 里 trap '' HUP 再 exec —— 都没有时的兜底
#            （被忽略的信号跨 exec 继承 ⇒ 子进程不会因终端关闭而收到 SIGHUP）。
_sk_posix_proc_spawn() {
  _sp_sp_pidfile="${1:-}"
  _sp_sp_logfile="${2:-}"
  shift 2
  # shellcheck disable=SC2016
  _sp_sp_boot='printf "%s\n" "$$" > "$1.tmp" && mv -f "$1.tmp" "$1"; shift; exec "$@"'
  if command -v setsid >/dev/null 2>&1; then
    setsid sh -c "$_sp_sp_boot" sk "$_sp_sp_pidfile" "$@" >>"$_sp_sp_logfile" 2>&1 </dev/null &
  elif command -v nohup >/dev/null 2>&1; then
    nohup sh -c "$_sp_sp_boot" sk "$_sp_sp_pidfile" "$@" >>"$_sp_sp_logfile" 2>&1 </dev/null &
  else
    (
      trap '' HUP
      exec sh -c "$_sp_sp_boot" sk "$_sp_sp_pidfile" "$@"
    ) >>"$_sp_sp_logfile" 2>&1 </dev/null &
  fi
  return 0
}

# proc_start NAME COMMAND... —— 后台拉起一个进程
#
# 脱离终端、记 pid 文件（子进程自己写）、日志**追加**（不截断 ——
# 截断会把上次的现场抹掉，出事时没得查）。
#
# 退出码：0 成功 / 1 拉起失败 / 2 用法错 / 3 前置条件不满足
proc_start() {
  if [ "$#" -lt 2 ]; then
    log_error "usage: proc_start NAME COMMAND..."
    return 2
  fi
  _sp_s_name="$1"
  shift
  if ! _sk_posix_proc_valid_name "$_sp_s_name"; then
    log_error "invalid process name: $_sp_s_name"
    return 2
  fi
  if ! command -v "${1:-}" >/dev/null 2>&1; then
    log_error "the command does not exist: ${1:-}"
    return 3
  fi
  _sp_s_dir=$(_sk_posix_proc_dir) || return 3
  _sp_s_pidfile="$_sp_s_dir/$_sp_s_name.pid"
  _sp_s_idfile="$_sp_s_dir/$_sp_s_name.start"
  _sp_s_logfile="$_sp_s_dir/$_sp_s_name.log"
  if [ -L "$_sp_s_pidfile" ]; then
    log_error "refusing to write through a symlink: $_sp_s_pidfile"
    return 3
  fi
  # 已经在跑 ⇒ 不再拉第二份（两份进程抢同一个端口）
  if [ -f "$_sp_s_pidfile" ]; then
    _sp_s_old=$(cat "$_sp_s_pidfile" 2>/dev/null || true)
    # 「还活着」还不够：那个 pid 可能已经被别人复用了 —— 复用后 kill 会打到无关进程
    if _sk_posix_proc_alive "$_sp_s_old" &&
      _sk_posix_proc_identity_ok "$_sp_s_dir" "$_sp_s_name" "$_sp_s_old"; then
      log_error "the process is already running: $_sp_s_name ($_sp_s_old)"
      return 3
    fi
    # 僵尸 pid 文件 / 复用后的旧 pid：清掉，否则下次 start 会误判「已经在跑」
    rm -f "$_sp_s_pidfile" "$_sp_s_idfile" 2>/dev/null || true
  fi
  _sk_posix_proc_spawn "$_sp_s_pidfile" "$_sp_s_logfile" "$@" || return 1
  # 等 pid 文件落地（子进程写的）：最多 5 秒
  _sp_s_wait=0
  while [ "$_sp_s_wait" -lt 50 ]; do
    if [ -s "$_sp_s_pidfile" ]; then
      break
    fi
    _sk_posix_sleep_frac 0.1
    _sp_s_wait=$((_sp_s_wait + 1))
  done
  _sp_s_pid=$(cat "$_sp_s_pidfile" 2>/dev/null || true)
  case "$_sp_s_pid" in
    '' | *[!0-9]*)
      rm -f "$_sp_s_pidfile" "$_sp_s_idfile" 2>/dev/null || true
      log_error "the process did not report its pid: $_sp_s_name"
      return 1
      ;;
  esac
  # 启动标识在**判活之前**取：之后进程可能被系统回收、pid 被复用
  _sp_s_token=$(_sk_posix_proc_start_token "$_sp_s_pid") || _sp_s_token=""
  if [ -n "$_sp_s_token" ]; then
    if ! printf '%s\n' "$_sp_s_token" >"$_sp_s_idfile.tmp" 2>/dev/null ||
      ! mv -f "$_sp_s_idfile.tmp" "$_sp_s_idfile" 2>/dev/null; then
      rm -f "$_sp_s_idfile.tmp" 2>/dev/null || true
      log_warn "cannot record the process start time; the pid is the only identity: $_sp_s_name"
    fi
  else
    rm -f "$_sp_s_idfile" 2>/dev/null || true
  fi
  # 拉起来就退出（命令本身有问题：不存在、参数错、立刻崩）⇒ 明确报错
  _sk_posix_sleep_frac 0.3
  if ! _sk_posix_proc_alive "$_sp_s_pid"; then
    # 整组清掉：命令自己起来就崩，但它可能已经派生了子进程 ——
    # 只杀主进程会留下孤儿（端口还占着，正是这一层要根治的坑）
    _sp_s_pgid=$(_sk_posix_proc_group_of "$_sp_s_pid") || _sp_s_pgid=""
    if [ -n "$_sp_s_pgid" ]; then
      _sk_posix_kill_group TERM "$_sp_s_pgid" || kill -TERM "$_sp_s_pid" 2>/dev/null || true
    else
      kill -TERM "$_sp_s_pid" 2>/dev/null || true
    fi
    rm -f "$_sp_s_pidfile" "$_sp_s_idfile" 2>/dev/null || true
    log_error "the process exited immediately: $_sp_s_name (see $_sp_s_logfile)"
    return 1
  fi
  return 0
}

# proc_stop NAME —— 停掉那个进程（能整组停就整组停）
#
# 只 kill 主进程 ⇒ 子进程残留、端口还占着 —— 这是手写最常见的坑。
# 这里先给整组 TERM，留收尾的时间；还在就 KILL 整组。
#
# 拿不到进程组时**明确退化成只杀主进程**（宁可留子进程，也不能自杀 ——
# kill 打到自己的组上会静默自杀，退出码 143）。
#
# 退出码：0 已停 / 2 用法错 / 3 停不掉
proc_stop() {
  if [ "$#" -lt 1 ]; then
    log_error "usage: proc_stop NAME"
    return 2
  fi
  _sp_st_name="$1"
  if ! _sk_posix_proc_valid_name "$_sp_st_name"; then
    log_error "invalid process name: $_sp_st_name"
    return 2
  fi
  _sp_st_dir=$(_sk_posix_proc_dir) || return 3
  _sp_st_pidfile="$_sp_st_dir/$_sp_st_name.pid"
  _sp_st_idfile="$_sp_st_dir/$_sp_st_name.start"
  # 没有 pid 文件 ⇒ 没在跑（停一个没跑的东西是成功，不是错误）
  [ -f "$_sp_st_pidfile" ] || return 0
  _sp_st_pid=$(cat "$_sp_st_pidfile" 2>/dev/null || true)
  # 文件的**内容**不可信：不是正整数就当没有（kill -0 -1 会成功 ⇒ 判成「活着」）
  if ! _sk_posix_proc_valid_pid "$_sp_st_pid"; then
    log_warn "the pid file does not contain a valid pid; removing it: $_sp_st_pidfile"
    rm -f "$_sp_st_pidfile" "$_sp_st_idfile" 2>/dev/null || true
    return 0
  fi
  # 是正整数也还不够：那个 pid 可能已经被别的进程复用
  if ! _sk_posix_proc_identity_ok "$_sp_st_dir" "$_sp_st_name" "$_sp_st_pid"; then
    log_warn "the recorded pid now belongs to another process; not stopping it: $_sp_st_name ($_sp_st_pid)"
    rm -f "$_sp_st_pidfile" "$_sp_st_idfile" 2>/dev/null || true
    return 0
  fi
  if ! _sk_posix_proc_alive "$_sp_st_pid"; then
    rm -f "$_sp_st_pidfile" "$_sp_st_idfile" 2>/dev/null || true
    return 0
  fi
  _sp_st_pgid=$(_sk_posix_proc_group_of "$_sp_st_pid") || _sp_st_pgid=""
  if [ -n "$_sp_st_pgid" ]; then
    _sk_posix_kill_group TERM "$_sp_st_pgid" || kill -TERM "$_sp_st_pid" 2>/dev/null || true
  else
    kill -TERM "$_sp_st_pid" 2>/dev/null || true
  fi
  # 等它收尾（最多 10 秒）：主进程没了还不够 —— 组里可能还有子进程在跑
  _sp_st_i=0
  while [ "$_sp_st_i" -lt 100 ]; do
    _sp_st_alive=0
    _sk_posix_proc_alive "$_sp_st_pid" && _sp_st_alive=1
    if [ "$_sp_st_alive" = "0" ] && [ -n "$_sp_st_pgid" ] && _sk_posix_proc_group_busy "$_sp_st_pgid"; then
      _sp_st_alive=1
    fi
    [ "$_sp_st_alive" = "0" ] && break
    _sk_posix_sleep_frac 0.1
    _sp_st_i=$((_sp_st_i + 1))
  done
  _sp_st_alive=0
  _sk_posix_proc_alive "$_sp_st_pid" && _sp_st_alive=1
  if [ "$_sp_st_alive" = "0" ] && [ -n "$_sp_st_pgid" ] && _sk_posix_proc_group_busy "$_sp_st_pgid"; then
    _sp_st_alive=1
  fi
  if [ "$_sp_st_alive" = "1" ]; then
    if [ -n "$_sp_st_pgid" ]; then
      _sk_posix_kill_group KILL "$_sp_st_pgid" || kill -KILL "$_sp_st_pid" 2>/dev/null || true
    else
      kill -KILL "$_sp_st_pid" 2>/dev/null || true
    fi
    # KILL 之后再看一眼：还在就如实报停不掉（退出码 3），别假装成功
    _sp_st_i=0
    while [ "$_sp_st_i" -lt 20 ]; do
      _sp_st_alive=0
      _sk_posix_proc_alive "$_sp_st_pid" && _sp_st_alive=1
      if [ "$_sp_st_alive" = "0" ] && [ -n "$_sp_st_pgid" ] && _sk_posix_proc_group_busy "$_sp_st_pgid"; then
        _sp_st_alive=1
      fi
      [ "$_sp_st_alive" = "0" ] && break
      _sk_posix_sleep_frac 0.1
      _sp_st_i=$((_sp_st_i + 1))
    done
    if [ "$_sp_st_alive" = "1" ]; then
      log_error "cannot stop the process: $_sp_st_name ($_sp_st_pid)"
      return 3
    fi
  fi
  rm -f "$_sp_st_pidfile" "$_sp_st_idfile" 2>/dev/null || true
  return 0
}

# proc_is_running NAME —— 探活
#
# 僵尸 pid 文件会被清掉：文件还在、进程早没了 —— 手写看门狗最常见的另一种坑
#（探活永远失败，但没人清理，重启就一直起不来）。
#
# 退出码：0 在跑 / 1 没在跑（僵尸 pid 文件会被清掉）/ 2 用法错 / 3 目录不可用
proc_is_running() {
  if [ "$#" -lt 1 ]; then
    log_error "usage: proc_is_running NAME"
    return 2
  fi
  _sp_ir_name="$1"
  if ! _sk_posix_proc_valid_name "$_sp_ir_name"; then
    log_error "invalid process name: $_sp_ir_name"
    return 2
  fi
  _sp_ir_dir=$(_sk_posix_proc_dir) || return 3
  _sp_ir_pidfile="$_sp_ir_dir/$_sp_ir_name.pid"
  _sp_ir_idfile="$_sp_ir_dir/$_sp_ir_name.start"
  [ -f "$_sp_ir_pidfile" ] || return 1
  _sp_ir_pid=$(cat "$_sp_ir_pidfile" 2>/dev/null || true)
  # 内容不是正整数 / pid 已被复用 ⇒ 都不是「我们的进程还在跑」
  if ! _sk_posix_proc_valid_pid "$_sp_ir_pid" ||
    ! _sk_posix_proc_identity_ok "$_sp_ir_dir" "$_sp_ir_name" "$_sp_ir_pid"; then
    rm -f "$_sp_ir_pidfile" "$_sp_ir_idfile" 2>/dev/null || true
    return 1
  fi
  if _sk_posix_proc_alive "$_sp_ir_pid"; then
    return 0
  fi
  rm -f "$_sp_ir_pidfile" "$_sp_ir_idfile" 2>/dev/null || true
  return 1
}

# proc_watchdog [--interval SEC] [--max-backoff SEC] [--max-restarts N] NAME COMMAND...
#
# 看门狗：进程挂了拉起来，带退避。
# 退避：连续失败时按 1→2→4… 翻倍（上限 --max-backoff）——
# 没有退避的重启是**风暴**：进程起来就崩 ⇒ 无限循环重启，把机器打满。
# 进程连续活过几个周期 ⇒ 退避归零。
# --max-restarts N：连续 N 次拉起失败就放弃并返回非 0（0 = 不限）。
#
# 退出码：0 被信号停掉 / 1 放弃 / 2 用法错
proc_watchdog() {
  _sp_w_interval=5
  _sp_w_backoff_max=60
  _sp_w_restarts=0
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --interval)
        shift
        _sp_w_interval="${1:-}"
        ;;
      --max-backoff)
        shift
        _sp_w_backoff_max="${1:-}"
        ;;
      --max-restarts)
        shift
        _sp_w_restarts="${1:-}"
        ;;
      -h | --help)
        printf '%s\n' "Usage: proc_watchdog [--interval SEC] [--max-backoff SEC] [--max-restarts N] NAME COMMAND..."
        return 0
        ;;
      --)
        shift
        break
        ;;
      *)
        break
        ;;
    esac
    shift
  done
  if [ "$#" -lt 2 ]; then
    log_error "usage: proc_watchdog [options] NAME COMMAND..."
    return 2
  fi
  _sp_w_name="$1"
  shift
  if ! _sk_posix_proc_valid_name "$_sp_w_name"; then
    log_error "invalid process name: $_sp_w_name"
    return 2
  fi
  case "$_sp_w_interval" in
    '' | *[!0-9]*)
      log_error "invalid interval: $_sp_w_interval"
      return 2
      ;;
  esac
  case "$_sp_w_backoff_max" in
    '' | *[!0-9]*)
      log_error "invalid backoff: $_sp_w_backoff_max"
      return 2
      ;;
  esac
  case "$_sp_w_restarts" in
    '' | *[!0-9]*)
      log_error "invalid restart limit: $_sp_w_restarts"
      return 2
      ;;
  esac
  # 0 秒间隔是热循环（100% CPU），0 秒退避是重启风暴 —— 两个都不接受
  if [ "$_sp_w_interval" -lt 1 ]; then
    log_error "invalid interval: $_sp_w_interval"
    return 2
  fi
  if [ "$_sp_w_backoff_max" -lt 1 ]; then
    log_error "invalid backoff: $_sp_w_backoff_max"
    return 2
  fi
  _sp_w_backoff=1
  _sp_w_consec=0
  _sp_w_up=0
  _sp_w_rc=0
  # 被停时把子进程也带走 —— 留下一个孤儿占着端口，比不停更糟
  trap_push "proc_stop '$_sp_w_name'" || true
  trap_install || true
  while :; do
    if ! proc_is_running "$_sp_w_name"; then
      if [ "$_sp_w_consec" -gt 0 ]; then
        # 退避要看得见：没有退避的重启是风暴，运维要能看出「在等」
        log_info "waiting before the next restart: $_sp_w_backoff s"
        sleep "$_sp_w_backoff"
      fi
      if proc_start "$_sp_w_name" "$@"; then
        _sp_w_up=0
      else
        # 失败计数只加一次（下面那个「没在跑」的分支统一加）——
        # 两处都加会把一次失败算成两次，--max-restarts 的上限就少了一半
        log_error "the watchdog could not start the process: $_sp_w_name"
      fi
    fi
    sleep "$_sp_w_interval"
    if proc_is_running "$_sp_w_name"; then
      _sp_w_up=$((_sp_w_up + 1))
      if [ "$_sp_w_up" -ge 3 ]; then
        # 连续活过三个周期 ⇒ 之前那次挂掉是偶发，退避归零
        _sp_w_backoff=1
        _sp_w_consec=0
      fi
    else
      _sp_w_backoff=$((_sp_w_backoff * 2))
      if [ "$_sp_w_backoff" -gt "$_sp_w_backoff_max" ]; then
        _sp_w_backoff=$_sp_w_backoff_max
      fi
      _sp_w_consec=$((_sp_w_consec + 1))
    fi
    if [ "$_sp_w_restarts" -gt 0 ] && [ "$_sp_w_consec" -ge "$_sp_w_restarts" ]; then
      log_error "the watchdog gave up after too many failed restarts: $_sp_w_name"
      _sp_w_rc=1
      break
    fi
  done
  proc_stop "$_sp_w_name" || true
  return "$_sp_w_rc"
}

# ---- 平台探测与前置检查（与主库同名同义）----

# SK_OS / SK_ARCH —— 与主库同名同义。主库用 \$OSTYPE 零 fork；设备侧没有可靠
# 的 OSTYPE 口径 ⇒ 装载时各 fork 一次 uname（只在 source 这份库时跑一次）。
_sk_posix_os_detect() {
  case "$(uname -s 2>/dev/null)" in
    linux* | Linux*) SK_OS=linux ;;
    darwin* | Darwin*) SK_OS=darwin ;;
    *) SK_OS=other ;;
  esac
  case "$(uname -m 2>/dev/null)" in
    arm64* | aarch64*) SK_ARCH=aarch64 ;;
    x86_64* | amd64*) SK_ARCH=x86_64 ;;
    *) SK_ARCH=other ;;
  esac
}
_sk_posix_os_detect

# os_name —— linux | darwin | other
os_name() { printf '%s\n' "$SK_OS"; }

# os_arch —— x86_64 | aarch64 | other
os_arch() { printf '%s\n' "$SK_ARCH"; }

# os_is_root —— 当前是否以 root 身份运行（id -u 为 0 ⇒ 0，否则 1）
os_is_root() {
  if [ "$(id -u 2>/dev/null)" = "0" ]; then
    return 0
  fi
  return 1
}

# os_has_cmd CMD... —— 零参数退 2；任一命令缺失退 1（与主库同口径，不记 SK_ERRMSG）
os_has_cmd() {
  if [ "$#" -lt 1 ]; then
    log_error "Usage: os_has_cmd CMD..."
    return 2
  fi
  for _sp_c in "$@"; do
    if ! command -v "$_sp_c" >/dev/null 2>&1; then
      return 1
    fi
  done
  return 0
}

# require_cmd CMD... —— 零参数退 2；缺命令退 3 并记 SK_ERRMSG（与主库同口径）
require_cmd() {
  if [ "$#" -lt 1 ]; then
    log_error "Usage: require_cmd CMD..."
    return 2
  fi
  for _sp_c in "$@"; do
    if ! command -v "$_sp_c" >/dev/null 2>&1; then
      log_error "Required command not found: $_sp_c"
      return 3
    fi
  done
  return 0
}

# ---- 发行版与桌面探测（与主库同名同义）----

# os_release_field KEY [FILE] —— 读 os-release 风格文件的字段值
os_release_field() {
  if [ "$#" -lt 1 ]; then
    log_error "Usage: os_release_field KEY [FILE]"
    return 2
  fi
  _sp_orf_key=$1
  _sp_orf_file=${2:-}
  if [ -z "$_sp_orf_key" ]; then
    log_error "Usage: os_release_field KEY [FILE]"
    return 2
  fi
  if [ -z "$_sp_orf_file" ]; then
    for _sp_orf_f in /etc/os-release /usr/lib/os-release; do
      if [ -r "$_sp_orf_f" ]; then
        _sp_orf_file="$_sp_orf_f"
        break
      fi
    done
  fi
  if [ -z "$_sp_orf_file" ] || [ ! -r "$_sp_orf_file" ]; then
    return 0
  fi
  # 只认行首的 KEY= 这一种写法；KEY 用 awk 的 -v 传（当字符串，不当代码）
  _sp_orf_v=$(awk -v k="$_sp_orf_key" 'index($0, k "=") == 1 && !f { print substr($0, length(k) + 2); f = 1 }' "$_sp_orf_file" 2>/dev/null) || _sp_orf_v=""
  [ -n "$_sp_orf_v" ] || return 0
  # 剥引号：前导一个、末尾一个，各自独立；剩下的中间若还带引号 => 整体不匹配（返回空）
  case "$_sp_orf_v" in
    \"*) _sp_orf_v=${_sp_orf_v#\"} ;;
    \'*) _sp_orf_v=${_sp_orf_v#\'} ;;
  esac
  case "$_sp_orf_v" in
    *\") _sp_orf_v=${_sp_orf_v%\"} ;;
    *\') _sp_orf_v=${_sp_orf_v%\'} ;;
  esac
  case "$_sp_orf_v" in
    *\"* | *\'*) _sp_orf_v='' ;;
  esac
  printf '%s' "$_sp_orf_v"
  return 0
}

# os_distro_id [FILE] —— 小写的发行版 ID
os_distro_id() {
  _sp_odid_id=$(os_release_field ID "${1:-}") || _sp_odid_id=""
  _sp_str_lower "$_sp_odid_id"
  return 0
}

# os_distro_name [FILE] —— 发行版显示名（PRETTY_NAME，空则回退 NAME）
os_distro_name() {
  _sp_odn_v=$(os_release_field PRETTY_NAME "${1:-}") || _sp_odn_v=""
  if [ -z "$_sp_odn_v" ]; then
    _sp_odn_v=$(os_release_field NAME "${1:-}") || _sp_odn_v=""
  fi
  printf '%s' "$_sp_odn_v"
  return 0
}

# _sp_os_pkg_family —— 按包管理器实测发行版族；没有支持的包管理器返回 1
_sp_os_pkg_family() {
  for _sp_opf_m in apt-get dnf yum zypper pacman apk; do
    command -v "$_sp_opf_m" >/dev/null 2>&1 || continue
    case "$_sp_opf_m" in
      apt-get) printf '%s' 'debian' ;;
      dnf | yum) printf '%s' 'rhel' ;;
      zypper) printf '%s' 'suse' ;;
      pacman) printf '%s' 'arch' ;;
      apk) printf '%s' 'alpine' ;;
    esac
    return 0
  done
  return 1
}

# os_distro_family [FILE] —— 发行版族：debian|rhel|suse|arch|alpine|unknown
# 判定顺序：包管理器实测（仅主机模式） -> ID_LIKE 词表 -> ID 词表
os_distro_family() {
  _sp_odf_file=${1:-}
  if [ -z "$_sp_odf_file" ]; then
    _sp_odf_fam=$(_sp_os_pkg_family) || _sp_odf_fam=""
    if [ -n "$_sp_odf_fam" ]; then
      printf '%s' "$_sp_odf_fam"
      return 0
    fi
  fi
  # 族判定 ②：ID_LIKE 词表（麒麟靠它区分服务器版 / 桌面版）
  _sp_odf_like=$(_sp_str_lower "$(os_release_field ID_LIKE "$_sp_odf_file")") || _sp_odf_like=""
  case "$_sp_odf_like" in
    *debian* | *ubuntu* | *mint*)
      printf '%s' 'debian'
      return 0
      ;;
    *rhel* | *fedora* | *centos* | *euler* | *anolis* | *amzn*)
      printf '%s' 'rhel'
      return 0
      ;;
    *suse*)
      printf '%s' 'suse'
      return 0
      ;;
    *arch* | *manjaro*)
      printf '%s' 'arch'
      return 0
      ;;
    *alpine*)
      printf '%s' 'alpine'
      return 0
      ;;
  esac
  # 族判定 ③：ID 词表兜底。kylin 刻意不入表 —— 服务器版基于 RHEL 系、桌面版基于 Ubuntu 系，
  # 硬编码任何一个族都会误判一半场景，交由 ①实测 / ②ID_LIKE 决定
  _sp_odf_id=$(_sp_str_lower "$(os_release_field ID "$_sp_odf_file")") || _sp_odf_id=""
  case "$_sp_odf_id" in
    debian | ubuntu | deepin | openkylin | uos | linuxmint | kali)
      printf '%s' 'debian'
      return 0
      ;;
    centos | rhel | rocky | almalinux | fedora | amzn | ol | openeuler | anolis)
      printf '%s' 'rhel'
      return 0
      ;;
    opensuse* | sles)
      printf '%s' 'suse'
      return 0
      ;;
    arch | manjaro)
      printf '%s' 'arch'
      return 0
      ;;
    alpine)
      printf '%s' 'alpine'
      return 0
      ;;
  esac
  printf '%s' 'unknown'
  return 0
}

# os_desktop_env —— 桌面环境：ukui|dde|gnome|kde|xfce|mate|cinnamon|lxqt|budgie|none
# 与主库同一口径：所有线索拼成一个串，再按桌面类型优先级匹配（ukui > dde > kde > gnome > ...）
os_desktop_env() {
  _sp_ode_clues=''
  for _sp_ode_v in "${XDG_CURRENT_DESKTOP:-}" "${XDG_SESSION_DESKTOP:-}" "${DESKTOP_SESSION:-}"; do
    [ -n "$_sp_ode_v" ] || continue
    _sp_ode_clues="$_sp_ode_clues $(_sp_str_lower "$_sp_ode_v")"
  done
  for _sp_ode_b in ukui-session kwin_x11 startdde dde-desktop gnome-session gnome-shell \
    plasmashell startplasma-x11 xfce4-session mate-session cinnamon-session lxsession; do
    command -v "$_sp_ode_b" >/dev/null 2>&1 || continue
    _sp_ode_clues="$_sp_ode_clues $_sp_ode_b"
  done
  case "$_sp_ode_clues" in
    *ukui*) printf '%s' 'ukui' ;;
    *dde* | *deepin*) printf '%s' 'dde' ;;
    *plasma* | *kde*) printf '%s' 'kde' ;;
    *gnome*) printf '%s' 'gnome' ;;
    *xfce*) printf '%s' 'xfce' ;;
    *mate*) printf '%s' 'mate' ;;
    *cinnamon*) printf '%s' 'cinnamon' ;;
    *lxqt* | *lxsession*) printf '%s' 'lxqt' ;;
    *budgie*) printf '%s' 'budgie' ;;
    *) printf '%s' 'none' ;;
  esac
  return 0
}

# os_is_desktop —— 当前是否在桌面环境
os_is_desktop() {
  _sp_oid_env=$(os_desktop_env) || _sp_oid_env='none'
  if [ -z "$_sp_oid_env" ] || [ "$_sp_oid_env" = 'none' ]; then
    return 1
  fi
  return 0
}

# ---- 能力查询 ----

# posix_capable NAME —— 这个函数在 POSIX 子集里能用吗
#
# 设备侧脚本据此判断「这条能不能用」，而不是靠试 —— 试出来的失败往往是
# 「装上就挂」，而现场装不了 shellkit 补救。
posix_capable() {
  if [ "$#" -lt 1 ] || [ -z "$1" ]; then
    return 2
  fi
  if command -v "$1" >/dev/null 2>&1; then
    return 0
  fi
  return 1
}
