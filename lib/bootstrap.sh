#!/usr/bin/env bash
#
# bootstrap.sh —— K8sToolbox 基础层入口（**给别人引用的唯一入口**）
#
# 只装配「能力」，不装配「界面」：source 它拿到 API，不会注册子命令、
# 不会进交互菜单、不会跑 cli_run。想做自己的运维脚本，从这里起步：
#
#     . /path/to/k8stoolbox/lib/bootstrap.sh
#     k8s_need_kubectl || exit $?
#     k8s_kubectl get nodes
#
# 分层（由下往上）：
#   shellkit          通用 Bash 能力（日志/配置/原子写/重试/锁/CLI 框架）
#                     落点由 lib/find_shellkit.sh 查找：自带 vendor / 组装根
#                     共享副本 / 同级检出 / 用户·系统安装，任选其一
#   lib/k8s.sh        K8s 领域 API（kubectl 包装、备份路径、检查记账）
#   lib/registry.sh   命令元数据（分组/依赖/风险），给交互与扩展用
#   ---- 以上是基础层，被引用时就是这些 ----
#   lib/app.sh        应用装配：配置 + 内置命令 + ext/ 扩展发现
#   lib/interactive.sh 交互式前端
#   bin/k8stoolbox    入口：直接执行 / 交互 / embed
#
# 稳定性：API_VERSION 会变的函数都标了 @stability；
#         k8s_* / k8tb_* 公开名视为稳定接口，改动走 API_VERSION 升版。

# ---- 定位自身 ----
# 被 source 时 BASH_SOURCE 是本文件；被软链进来时要先解软链。
__k8tb_self=${BASH_SOURCE[0]}
while [ -L "$__k8tb_self" ]; do
  __k8tb_linkdir=$(cd -P "$(dirname "$__k8tb_self")" &>/dev/null && pwd)
  __k8tb_self=$(readlink "$__k8tb_self")
  case "$__k8tb_self" in
    /*) ;;
    *) __k8tb_self="$__k8tb_linkdir/$__k8tb_self" ;;
  esac
done
K8TB_ROOT="$(cd -P "$(dirname "$__k8tb_self")/.." &>/dev/null && pwd)"
export K8TB_ROOT
unset __k8tb_self __k8tb_linkdir

# K8TB_HOME 允许外部覆盖安装位置（嵌入到别的工程时由装配方设置）
K8TB_HOME="${K8TB_HOME:-$K8TB_ROOT}"
export K8TB_HOME

# ---- 公开 API 版本 ----
# 语义：+1 = 有破坏性改动（改名/删函数/改退出码语义）。
K8TB_API_VERSION=1
export K8TB_API_VERSION

# ---- 依赖：shellkit（查找链 + 进程内只载一次，见 lib/find_shellkit.sh）----
# shellcheck disable=SC1091
. "$K8TB_ROOT/lib/find_shellkit.sh"
# shellcheck disable=SC1091
if ! load_shellkit "$K8TB_ROOT" "$K8TB_HOME"; then
  return 3 2>/dev/null || exit 3
fi

# ---- 领域层 ----
# shellcheck disable=SC1091
. "$K8TB_ROOT/lib/k8s.sh"
# shellcheck disable=SC1091
. "$K8TB_ROOT/lib/registry.sh"

# _t 的可用性：shellkit 自带 i18n；这里给个兜底，让基础层不依赖 i18n 也能跑
if ! declare -F _t >/dev/null 2>&1; then
  _t() { printf '%s' "${1:-}"; }
fi
