#!/usr/bin/env bash
# 回归 issue#13：菜单注册表必须与 --help 命令清单一致。
# 背景：llms 曾只用裸 cli_cmd 注册（进 CLI 清单但不进 K8TB_REG_* 菜单注册表）
# ⇒ banner/菜单 20 vs --help/文档 21，且交互模式 c) 派发 rc=3 完全不可达。
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

ENTRY="$TEST_ROOT/bin/k8stoolbox"

# 从菜单注册表倒出命令名集合（独立子 shell，避免污染测试进程）
reg_list() {
  bash -c '
    set -uo pipefail
    export APP_ROOT="$1" K8TB_ROOT="$1" K8TB_HOME="$1"
    . "$APP_ROOT/lib/bootstrap.sh" 2>/dev/null || exit 1
    . "$APP_ROOT/lib/app.sh" 2>/dev/null || exit 1
    i=0
    while [ "$i" -lt "${#K8TB_REG_NAME[@]}" ]; do
      echo "${K8TB_REG_NAME[$i]}"
      i=$((i + 1))
    done
  ' bash "$TEST_ROOT" 2>/dev/null | sort
}

cli_list() {
  "$ENTRY" --help | awk '/^Commands:/{f=1;next} /^Options:/{f=0} f && /^  [a-z]/{print $1}' | sort
}

# CASE: 菜单注册表 == --help 清单（逐名相等，防「只用一半注册 API」的漂移）
cli=$(cli_list)
reg=$(reg_list)
assert_eq "$cli" "$reg" "menu registry must equal --help command list"

# CASE: llms 必须在菜单注册表里（c) 派发与分组入口都依赖它）
assert_contains "$reg" "llms" "llms must be in menu registry"

# CASE: llms 的 handler 能取到（c) 直接输入 llms 的派发路径）
h=$(bash -c '
  set -uo pipefail
  export APP_ROOT="$1" K8TB_ROOT="$1" K8TB_HOME="$1"
  . "$APP_ROOT/lib/bootstrap.sh" 2>/dev/null || exit 1
  . "$APP_ROOT/lib/app.sh" 2>/dev/null || exit 1
  k8tb_cmd_get llms handler
' bash "$TEST_ROOT" 2>/dev/null)
assert_ne "" "$h" "k8tb_cmd_get llms handler must resolve"

# CASE: llms 归入某个分组（banner 分组计数才不会漏它）
g=$(bash -c '
  set -uo pipefail
  export APP_ROOT="$1" K8TB_ROOT="$1" K8TB_HOME="$1"
  . "$APP_ROOT/lib/bootstrap.sh" 2>/dev/null || exit 1
  . "$APP_ROOT/lib/app.sh" 2>/dev/null || exit 1
  k8tb_cmd_get llms group
' bash "$TEST_ROOT" 2>/dev/null)
assert_ne "" "$g" "llms must belong to a menu group"
