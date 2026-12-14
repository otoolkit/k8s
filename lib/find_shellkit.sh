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
# 退出码：0 找到（或已加载） / 3 没找到

find_shellkit() {
  local __base="${1:-.}" __home="${2:-}" __candidate=""

  # 1. 显式指定
  if [ -n "${SHELLKIT_DIR:-}" ]; then
    __candidate="$SHELLKIT_DIR/lib/bootstrap.sh"
    if [ -r "$__candidate" ]; then
      SHELLKIT_ROOT="$SHELLKIT_DIR"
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
