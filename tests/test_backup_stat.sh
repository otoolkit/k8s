#!/usr/bin/env bash
# 回归：GNU stat -f 的 File: 输出曾让 backup status/diff 与 restore preflight 崩；
# backup preflight 曾因缺 return 继续落入备份目录创建并产生 mkdir '' 错误。
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

ENTRY="$TEST_ROOT/bin/k8stoolbox"
WORK=$(mktemp -d "${TEST_TMP_ROOT}/k8s-stat.XXXXXX")
ROOT="$WORK/backups"
BKD="$ROOT/20261228-test"
mkdir -p "$BKD"
printf 'apiVersion: v1\nkind: Namespace\nmetadata:\n  name: default\n' >"$BKD/resources-1.yaml"
printf 'kubeconfig-content\n' >"$BKD/kubeconfig"
printf 'BACKUP_DIR=%s\n' "$ROOT" >"$WORK/config"
export APP_CONF="$WORK/config"
export HOME="$WORK/home"
mkdir -p "$HOME"
export K8S_LOG_DIR="$WORK/logs"

STUB="$WORK/bin"
mkdir -p "$STUB"
cat >"$STUB/kubectl" <<'EOF'
#!/bin/sh
case "${1:-}" in
  version) echo "Client Version: v0.0.0-stub" ;;
esac
exit 0
EOF
chmod +x "$STUB/kubectl"
export PATH="$STUB:$PATH"
export KUBECONFIG="$WORK/no-kubeconfig"

# CASE: backup status 在 GNU stat 下也能算年龄（不再 File: unbound variable）
rc=0
out=$("$ENTRY" backup status 2>"$WORK/status.err") || rc=$?
assert_eq "0" "$rc" "backup status exits 0"
assert_contains "$out" "total=1" "backup status counts backup dirs"
err=$(cat "$WORK/status.err")
assert_not_contains "$err" "unbound variable" "backup status does not crash on GNU stat"
assert_not_contains "$err" "File:" "backup status does not parse File: as mtime"

# CASE: backup diff 同样格式化时间（不把 File: 混进输出）
out=$("$ENTRY" backup diff 2>"$WORK/diff.err") || true
err=$(cat "$WORK/diff.err")
assert_not_contains "$err" "File:" "backup diff does not leak GNU stat File:"

# CASE: backup preflight 只做预检，不创建 preflight-* 备份目录、不报 mkdir ''
rc=0
out=$("$ENTRY" backup preflight 2>"$WORK/preflight.err") || rc=$?
assert_eq "0" "$rc" "backup preflight exits 0"
assert_contains "$out" "备份前预检" "backup preflight prints report"
err=$(cat "$WORK/preflight.err")
assert_not_contains "$err" "cannot create directory" "backup preflight has no mkdir ''"
assert_not_contains "$out" "preflight-" "preflight must not create a backup dir"
count=$(find "$ROOT" -maxdepth 1 -mindepth 1 -type d 2>/dev/null | wc -l | tr -d ' ')
assert_eq "1" "$count" "backup preflight does not add backup dirs"

# CASE: restore preflight 年龄判断基于数字 mtime（不再把 File: 送给 [ -gt ]）
rc=0
out=$("$ENTRY" restore preflight --dir "$BKD" 2>"$WORK/restore.err") || rc=$?
assert_eq "0" "$rc" "restore preflight exits 0"
err=$(cat "$WORK/restore.err")
assert_not_contains "$err" "File:" "restore preflight does not pass File: to test"
assert_not_contains "$err" "binary operator" "restore preflight mtime is numeric"

# CASE: restore resources 不带 --apply 是演练，不应被确认提示拦成「已取消」
rc=0
"$ENTRY" restore resources --dir "$BKD" >"$WORK/restore-plan.out" 2>"$WORK/restore-plan.err" || rc=$?
assert_eq "0" "$rc" "restore resources dry-run exits 0"
err=$(cat "$WORK/restore-plan.err")
assert_contains "$err" "演练: kubectl apply" "restore resources dry-run prints plan"
assert_not_contains "$err" "已取消" "dry-run must not be cancelled by confirm"
