#!/usr/bin/env bash
#
# find_shellkit.sh —— shellkit 发现与加载
#
# 用法（在各项目的 bootstrap.sh 里 source）：
#   . /path/to/find_shellkit.sh
#   load_shellkit "$PROJECT_ROOT" || return 3
#   # 之后 shellkit 的 API 已可用（log_* / run / cli_* …）
#
# 出参（load_shellkit 成功后）：
#   SHELLKIT_ROOT  实际用的那份 shellkit 的根目录
#   SHELLKIT_LIB   它的 lib/bootstrap.sh
#
# 查找链（先命中先用）：
#   1. $SHELLKIT_DIR               显式指定（环境变量）
#   2. <项目>/../shellkit          同级目录（开发时多项目并列）
#   3. <项目>/vendor/shellkit      工程自带副本（独立发布）
#   4. $HOME/.local/share/shellkit 用户安装
#   5. /usr/local/share/shellkit   系统安装
#
# 退出码：0 找到 / 3 没找到

find_shellkit() {
  local __base="${1:-.}" __candidate=""

  # 1. 显式指定
  if [ -n "${SHELLKIT_DIR:-}" ]; then
    __candidate="$SHELLKIT_DIR/lib/bootstrap.sh"
    if [ -r "$__candidate" ]; then
      SHELLKIT_LIB="$__candidate"
      SHELLKIT_ROOT="$SHELLKIT_DIR"
      export SHELLKIT_LIB SHELLKIT_ROOT
      return 0
    fi
  fi

  # 2. 同级目录（开发时 shellkit 与项目并列）
  __candidate="$__base/../shellkit/lib/bootstrap.sh"
  if [ -r "$__candidate" ]; then
    SHELLKIT_ROOT="$(cd "$__base/../shellkit" && pwd)"
    SHELLKIT_LIB="$SHELLKIT_ROOT/lib/bootstrap.sh"
    export SHELLKIT_LIB SHELLKIT_ROOT
    return 0
  fi

  # 3. 工程自带副本（独立发布时 vendor 进来）
  __candidate="$__base/vendor/shellkit/lib/bootstrap.sh"
  if [ -r "$__candidate" ]; then
    SHELLKIT_ROOT="$__base/vendor/shellkit"
    SHELLKIT_LIB="$SHELLKIT_ROOT/lib/bootstrap.sh"
    export SHELLKIT_LIB SHELLKIT_ROOT
    return 0
  fi

  # 4. 用户安装
  __candidate="${HOME}/.local/share/shellkit/lib/bootstrap.sh"
  if [ -r "$__candidate" ]; then
    SHELLKIT_ROOT="${HOME}/.local/share/shellkit"
    SHELLKIT_LIB="$SHELLKIT_ROOT/lib/bootstrap.sh"
    export SHELLKIT_LIB SHELLKIT_ROOT
    return 0
  fi

  # 5. 系统安装
  __candidate="/usr/local/share/shellkit/lib/bootstrap.sh"
  if [ -r "$__candidate" ]; then
    SHELLKIT_ROOT="/usr/local/share/shellkit"
    SHELLKIT_LIB="$SHELLKIT_ROOT/lib/bootstrap.sh"
    export SHELLKIT_LIB SHELLKIT_ROOT
    return 0
  fi

  return 3
}

# load_shellkit [BASE_DIR] —— 找到并加载 shellkit
# @exitcode 0 加载成功
# @exitcode 3 没找到
load_shellkit() {
  find_shellkit "${1:-.}" || {
    printf '[ERROR] 找不到 shellkit（SHELLKIT_DIR=%s）\n' "${SHELLKIT_DIR:-<unset>}" >&2
    printf '        查找顺序: $SHELLKIT_DIR → ../shellkit → vendor/shellkit → ~/.local/share/shellkit → /usr/local/share/shellkit\n' >&2
    return 3
  }
  . "$SHELLKIT_LIB"
  return 0
}
