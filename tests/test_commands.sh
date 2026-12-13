#!/usr/bin/env bash
# 离线子命令行为：version / cheat / doctor / backup / restore 演练。
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

ENTRY="$TEST_ROOT/bin/k8stoolbox"
WORKDIR="${TEST_TMP_ROOT:-/tmp}/k8tb-cases"
mkdir -p "$WORKDIR"

# CASE: version 输出三行以上版本信息
out=$("$ENTRY" version 2>/dev/null)
assert_contains "$out" "k8stoolbox" "version prints toolbox version"
assert_contains "$out" "shellkit" "version prints shellkit version"

# CASE: cheat 各主题都出内容
out=$("$ENTRY" cheat backup 2>/dev/null)
assert_contains "$out" "backup" "cheat backup mentions backup"
assert_exit_code 0 "$ENTRY" cheat all
assert_exit_code 2 "$ENTRY" cheat no-such-topic

# CASE: doctor 退出码 0（可有告警，不可有失败）
assert_exit_code 0 "$ENTRY" doctor

# CASE: backup config 到临时目录并校验通过
B="$WORKDIR/backup-cfg"
rm -rf "$B"
assert_exit_code 0 "$ENTRY" backup config -o "$B"
assert_true test -f "$B/MANIFEST.txt"
assert_true test -f "$B/SHA256SUMS"
assert_exit_code 0 "$ENTRY" backup verify "$B"

# CASE: backup verify 对不存在目录返回前置条件错(3)
assert_exit_code 3 "$ENTRY" backup verify "$WORKDIR/nope"

# CASE: backup list 离线可跑
assert_exit_code 0 "$ENTRY" backup list

# CASE: backup 未知动作返回用法错(2)
assert_exit_code 2 "$ENTRY" backup no-such-action

# CASE: restore 缺目录返回前置条件错(3)；演练模式不改集群
assert_exit_code 3 "$ENTRY" restore resources --dir "$WORKDIR/nope" --yes

# CASE: clean / space 演练模式离线可跑（集群不可达时返回前置条件错）
"$ENTRY" clean pods -o "$WORKDIR/clean" >/dev/null 2>&1 || true
assert_exit_code 0 "$ENTRY" space report -o "$WORKDIR/space"

# CASE: collect bundle 产出 tar 包
rm -rf "$WORKDIR/collect"
out=$("$ENTRY" collect bundle -o "$WORKDIR/collect" 2>/dev/null)
tarfile=$(printf '%s\n' "$out" | tail -1)
assert_true test -f "$tarfile"
