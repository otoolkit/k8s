#!/usr/bin/env bash
#
# find_shellkit.sh —— shellkit 发现与加载（各 toolbox 通用，可整文件拷贝）
#
# 用法（在各项目的 bootstrap.sh 里 source）：
#   . /path/to/find_shellkit.sh
#   load_shellkit "$PROJECT_ROOT" || return 3
#   # 之后 shellkit 的 API 已可用（log_* / run / cli_* …）
#
# 出参（load_shellkit / find_shellkit 成功后）：
#   SHELLKIT_ROOT  实际用的那份 shellkit 的根目录
#   SHELLKIT_LIB   它的 lib/bootstrap.sh
#   SHELLKIT_LOADED  已加载副本的根目录（进程内只加载一次）
#
# 查找链（先命中先用）：
#   1. $SHELLKIT_DIR                 显式指定（环境变量）
#   2. <项目>/../vendor/shellkit     组装根共享副本（多工程共用一份）
#   3. <项目>/../shellkit            同级目录（开发时 shellkit 与项目并列）
#   4. <项目>/vendor/shellkit        工程自带副本（独立发布 / 离线）
#   5. $PROJECT_HOME/vendor/shellkit 重定位安装时的 vendor（PROJECT_HOME 可覆盖）
#   6. $HOME/.local/share/shellkit   用户安装
#   7. /usr/local/share/shellkit     系统安装
#
# 加载守卫：同一 bash 进程里第二个工程 source 时**不再**重新 source shellkit。
# shellkit 的 bootstrap 会重置 SK_CLI_NAMES 等全局，二次加载会把先注册的
# 子命令冲掉 —— 多工程组装进同一进程时靠这道守卫保平安。
#
# 组合复用（借另一个 toolbox 的能力，见文件尾 use_toolbox）：
#   use_toolbox linuxtoolbox "$PWD" || return 2
#   # 之后 linuxtoolbox 的 lin_* 可用；它的 vendor/shellkit 不会被引用
#
# 退出码：0 找到（或已加载） / 3 没找到

find_shellkit() {
  local __base="${1:-.}" __home="${2:-}" __candidate="" __skdir="" __canon=""

  # 输入规范化：返回值 SHELLKIT_ROOT/LIB/LOADED 会导出给调用方，调用方
  # 之后 cd 也不能让它失效 ⇒ 相对路径的 BASE/HOME/SHELLKIT_DIR 先 cd -P
  # 成绝对路径。（step 2/3 原本就有 cd；step 1/4/5 直接拼原值会留下相对路径）
  if [ -d "$__base" ]; then
    __canon="$(cd -P "$__base" 2>/dev/null && pwd)" && __base="$__canon"
  fi
  if [ -n "$__home" ] && [ -d "$__home" ]; then
    __canon="$(cd -P "$__home" 2>/dev/null && pwd)" && __home="$__canon"
  fi
  if [ -n "${SHELLKIT_DIR:-}" ]; then
    if [ -d "$SHELLKIT_DIR" ]; then
      __canon="$(cd -P "$SHELLKIT_DIR" 2>/dev/null && pwd)" && __skdir="$__canon"
    fi
    [ -n "$__skdir" ] || __skdir="$SHELLKIT_DIR"
  fi

  # 1. 显式指定
  if [ -n "$__skdir" ]; then
    __candidate="$__skdir/lib/bootstrap.sh"
    if [ -r "$__candidate" ]; then
      SHELLKIT_ROOT="$__skdir"
      SHELLKIT_LIB="$__candidate"
      export SHELLKIT_LIB SHELLKIT_ROOT
      return 0
    fi
  fi

  # 2. 组装根共享副本（newproject/vendor/shellkit + newproject/<toolbox>/）
  __candidate="$__base/../vendor/shellkit/lib/bootstrap.sh"
  if [ -r "$__candidate" ]; then
    SHELLKIT_ROOT="$(cd "$__base/../vendor/shellkit" && pwd)"
    SHELLKIT_LIB="$SHELLKIT_ROOT/lib/bootstrap.sh"
    export SHELLKIT_LIB SHELLKIT_ROOT
    return 0
  fi

  # 3. 同级目录（开发时 shellkit 与项目并列）
  __candidate="$__base/../shellkit/lib/bootstrap.sh"
  if [ -r "$__candidate" ]; then
    SHELLKIT_ROOT="$(cd "$__base/../shellkit" && pwd)"
    SHELLKIT_LIB="$SHELLKIT_ROOT/lib/bootstrap.sh"
    export SHELLKIT_LIB SHELLKIT_ROOT
    return 0
  fi

  # 4. 工程自带副本（独立发布时 vendor 进来）
  __candidate="$__base/vendor/shellkit/lib/bootstrap.sh"
  if [ -r "$__candidate" ]; then
    SHELLKIT_ROOT="$__base/vendor/shellkit"
    SHELLKIT_LIB="$SHELLKIT_ROOT/lib/bootstrap.sh"
    export SHELLKIT_LIB SHELLKIT_ROOT
    return 0
  fi

  # 5. 重定位安装（LTB_HOME / K8TB_HOME 等覆盖过安装位置时）
  if [ -n "$__home" ] && [ "$__home" != "$__base" ]; then
    __candidate="$__home/vendor/shellkit/lib/bootstrap.sh"
    if [ -r "$__candidate" ]; then
      SHELLKIT_ROOT="$__home/vendor/shellkit"
      SHELLKIT_LIB="$SHELLKIT_ROOT/lib/bootstrap.sh"
      export SHELLKIT_LIB SHELLKIT_ROOT
      return 0
    fi
  fi

  # 6. 用户安装
  __candidate="${HOME}/.local/share/shellkit/lib/bootstrap.sh"
  if [ -r "$__candidate" ]; then
    SHELLKIT_ROOT="${HOME}/.local/share/shellkit"
    SHELLKIT_LIB="$SHELLKIT_ROOT/lib/bootstrap.sh"
    export SHELLKIT_LIB SHELLKIT_ROOT
    return 0
  fi

  # 7. 系统安装
  __candidate="/usr/local/share/shellkit/lib/bootstrap.sh"
  if [ -r "$__candidate" ]; then
    SHELLKIT_ROOT="/usr/local/share/shellkit"
    SHELLKIT_LIB="$SHELLKIT_ROOT/lib/bootstrap.sh"
    export SHELLKIT_LIB SHELLKIT_ROOT
    return 0
  fi

  return 3
}

# load_shellkit [BASE_DIR [HOME_DIR]] —— 找到并加载 shellkit（进程内只载一次）
# @exitcode 0 加载成功（或已在本进程加载过）
# @exitcode 3 没找到
load_shellkit() {
  local __base="${1:-.}" __home="${2:-}"

  # 已加载判定：shellkit 的 bootstrap 会导出 SK_VERSION 并定义 log_info。
  # 项目入口会用工程 VERSION 覆盖 SK_VERSION，变量仍在 —— 判「已设置」不判值。
  if [ -n "${SK_VERSION:-}" ] && declare -F log_info >/dev/null 2>&1; then
    if [ -z "${SHELLKIT_ROOT:-}" ] && [ -n "${SHELLKIT_HOME:-}" ]; then
      SHELLKIT_ROOT="$SHELLKIT_HOME"
      export SHELLKIT_ROOT
    fi
    SHELLKIT_LOADED="${SHELLKIT_LOADED:-${SHELLKIT_ROOT:-}}"
    export SHELLKIT_LOADED
    return 0
  fi

  if ! find_shellkit "$__base" "$__home"; then
    printf '[ERROR] 找不到 shellkit（SHELLKIT_DIR=%s）\n' "${SHELLKIT_DIR:-<unset>}" >&2
    printf '        查找顺序: $SHELLKIT_DIR → ../vendor/shellkit → ../shellkit → vendor/shellkit → $PROJECT_HOME/vendor/shellkit → ~/.local/share/shellkit → /usr/local/share/shellkit\n' >&2
    return 3
  fi

  # shellcheck disable=SC1090
  . "$SHELLKIT_LIB"
  SHELLKIT_LOADED="$SHELLKIT_ROOT"
  export SHELLKIT_LOADED
  return 0
}

# use_toolbox NAME [BASE_DIR] —— 组合复用：借用另一个 toolbox 的公开 API
#
# 用法（在自己的脚本里，shellkit 会被先装上）：
#   use_toolbox linuxtoolbox "$PWD" || exit $?
#   lin_need_tools tar        # linuxtoolbox 的 lin_* 现在可用
#
# 解析链（先命中先用）：
#   1. <BASE>/../NAME          同级检出 / 组装根 / embed 的 vendor 槽
#   2. <BASE>/vendor/NAME      工程自带
#   3. $HOME/.local/share/NAME 用户安装
#   4. /usr/local/share/NAME   系统安装
#
# 只 source 目标的 lib/bootstrap.sh（基础层；它的命令与界面不进来）。
# shellkit 一律用调用方上下文先加载的那份 —— 加载守卫让目标自己的
# vendor/shellkit 永远不会被碰（借能力不借库）。
#
# 幂等：同一 NAME 一个进程里只 source 一次（SK_TOOLBOX_LOADED 空格列表）。
#
# 出参：
#   TOOLBOX_ROOT       借到的 toolbox 根目录
#   SK_TOOLBOX_LOADED  本进程已借过的 toolbox 名（空格分隔，追加）
#
# 退出码：0 成功（含已借过） / 2 借不到（NAME 非法 / 目标缺 lib/bootstrap.sh /
#         shellkit 未就位） / 3 找不到 NAME
use_toolbox() {
  local __name="${1:-}" __base="${2:-.}"
  local __root="" __candidate="" __found_dir=""

  case "$__name" in
    '' | . | .. | */*)
      printf '[ERROR] use_toolbox: NAME 非法（%s）\n' "$__name" >&2
      return 2
      ;;
  esac

  for __candidate in \
    "$__base/../$__name" \
    "$__base/vendor/$__name" \
    "${HOME}/.local/share/$__name" \
    "/usr/local/share/$__name"; do
    if [ -r "$__candidate/lib/bootstrap.sh" ]; then
      __root="$(cd "$__candidate" 2>/dev/null && pwd)"
      break
    fi
    # 目录在但缺 bootstrap：记下第一个，报错时好指路
    if [ -z "$__found_dir" ] && [ -d "$__candidate" ]; then
      __found_dir="$__candidate"
    fi
  done

  if [ -z "$__root" ]; then
    if [ -n "$__found_dir" ]; then
      printf '[ERROR] use_toolbox: %s 缺 lib/bootstrap.sh（%s）\n' "$__name" "$__found_dir" >&2
      return 2
    fi
    printf '[ERROR] use_toolbox: 找不到 %s（../%s → vendor/%s → ~/.local/share/%s → /usr/local/share/%s）\n' \
      "$__name" "$__name" "$__name" "$__name" "$__name" >&2
    return 3
  fi

  TOOLBOX_ROOT="$__root"
  export TOOLBOX_ROOT

  # 幂等：同一 NAME 不重复 source
  case " ${SK_TOOLBOX_LOADED:-} " in
    *" $__name "*) return 0 ;;
  esac

  # 先把 shellkit 从调用方上下文装上 —— 加载守卫让目标自己的
  # vendor/shellkit 不会被碰（借能力不借库）
  if ! load_shellkit "$__base"; then
    printf '[ERROR] use_toolbox: shellkit 未就位，拒绝加载 %s（会误引它自带的 shellkit）\n' "$__name" >&2
    return 2
  fi

  # shellcheck disable=SC1090
  if ! . "$__root/lib/bootstrap.sh"; then
    printf '[ERROR] use_toolbox: source %s/lib/bootstrap.sh 失败\n' "$__root" >&2
    return 2
  fi

  SK_TOOLBOX_LOADED="${SK_TOOLBOX_LOADED:-}${SK_TOOLBOX_LOADED:+ }$__name"
  export SK_TOOLBOX_LOADED
  return 0
}
