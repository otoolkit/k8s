#!/usr/bin/env bash
# 回归 issue #12：SHA256SUMS 用绝对路径 ⇒ 备份拷走/移动后 verify 校验的是**原位置**的文件。
#
# 两种结局都错：
#   · 原位置还在 ⇒ 拷贝被篡改测不出来（假阴性，更危险）；
#   · 原位置已删（异地容灾的常态）⇒ 完好的备份也验不过。
#
# 判据钉的是「备份可搬运」这条承诺本身：生成 → 拷走 → 校验必须针对拷贝。
set -u
. "$(cd "$(dirname "$0")" && pwd)/test_helper.sh"

. "$TEST_ROOT/vendor/shellkit/lib/bootstrap.sh"
. "$TEST_ROOT/lib/k8s.sh"
# backup.sh 末尾会调用注册函数；这里只测 manifest/verify，给个空 stub
k8tb_cmd() { :; }
. "$TEST_ROOT/commands/backup.sh"

D="$TEST_TMP_ROOT/bk"
rm -rf "$D"
mkdir -p "$D"
printf 'kubeconfig-content\n' >"$D/kubeconfig"
printf 'pki-content\n' >"$D/pki.tar.gz"

backup_write_manifest "$D" "config" >/dev/null 2>&1
assert_true test -f "$D/SHA256SUMS"

# CASE: 清单里不许出现绝对路径
assert_not_contains "$(cat "$D/SHA256SUMS")" "$D" "SHA256SUMS must not contain absolute paths"

# CASE: 把备份拷走之后，校验必须针对**拷贝**本身
C="$TEST_TMP_ROOT/bk-copy"
rm -rf "$C"
cp -R "$D" "$C"
assert_exit_code 0 cmd_backup_verify "$C"

# CASE: 篡改拷贝里的文件 ⇒ 必须判红（原来验的是原位置 ⇒ 篡改测不出来）
printf 'tampered\n' >>"$C/kubeconfig"
assert_exit_code 5 cmd_backup_verify "$C"

# CASE: 原位置删掉（异地容灾的常态）⇒ 完好的拷贝仍然验得过
E="$TEST_TMP_ROOT/bk-copy2"
rm -rf "$E"
cp -R "$D" "$E"
rm -rf "$D"
assert_exit_code 0 cmd_backup_verify "$E"
