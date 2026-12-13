#!/usr/bin/env bash
# install.sh：本地安装/卸载 + 「绝不删源码目录」回归守卫。
# 背景：早期版本把本地仓库赋给清理变量，trap 退出时 rm -rf 删掉了整个工程——
# 这个测试就是那场事故的墓碑：文件数前后必须一致。
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

INSTALL="$TEST_ROOT/install.sh"

# 源码树文件数（不含测试临时区）
count_src() {
  find "$TEST_ROOT" -type f | wc -l | tr -d ' '
}

# CASE: 本地安装 → 二进制可用 → 配置生成 → 卸载
before=$(count_src)
T=$(mktemp -d "${TEST_TMP_ROOT}/inst.XXXXXX")

assert_exit_code 0 bash "$INSTALL" --prefix "$T/share" --link-dir "$T/bin" --yes
assert_true test -x "$T/bin/k8stoolbox"
assert_true test -f "$T/share/config"
assert_true test -f "$T/share/docs/llms.txt"

out=$("$T/bin/k8stoolbox" --version 2>/dev/null)
assert_ne "" "$out" "installed binary prints version"

out=$("$T/bin/k8stoolbox" llms 2>/dev/null)
assert_contains "$out" "llms.txt" "installed binary serves llms"

assert_exit_code 0 bash "$INSTALL" --prefix "$T/share" --link-dir "$T/bin" --yes --uninstall
assert_false test -e "$T/bin/k8stoolbox"
assert_false test -d "$T/share"

# CASE: 回归守卫 —— 安装与卸载都没碰源码树
after=$(count_src)
assert_eq "$before" "$after" "source tree untouched (cleanup must never rm the repo)"

# CASE: 可疑目录保护 —— 卸载拒绝删除根/家目录这类路径
assert_exit_code 3 bash "$INSTALL" --prefix / --link-dir "$T/bin" --yes --uninstall
