#!/usr/bin/env bash
# 冒烟：CLI 基本面。离线可跑，不连集群。
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

ENTRY="$TEST_ROOT/bin/k8stoolbox"

# CASE: --version 打印版本号（来自工程 VERSION 文件）
want=$(tr -d '[:space:]' <"$TEST_ROOT/VERSION")
out=$("$ENTRY" --version 2>/dev/null)
assert_eq "$want" "$out" "--version prints the project version"

# CASE: --help 退出码 0 且列出命令
assert_exit_code 0 "$ENTRY" --help
out=$("$ENTRY" --help 2>/dev/null)
for c in backup restore upgrade deploy health diag logs clean space collect cheat doctor version; do
  assert_contains "$out" "$c" "help lists command $c"
done

# CASE: 未知命令返回 SK_USAGE(2)
assert_exit_code 2 "$ENTRY" definitely-not-a-command

# CASE: 日志不能污染 stdout
out=$("$ENTRY" cheat backup 2>/dev/null)
assert_not_contains "$out" "[INFO]" "logs must not pollute stdout"
assert_not_contains "$out" "[WARN]" "logs must not pollute stdout"
assert_not_contains "$out" "[ERROR]" "logs must not pollute stdout"
