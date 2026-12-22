#!/usr/bin/env bash
# etcd 工具箱委托：懒加载、连接参数解析、缺失降级、恢复编排与 cheat 提示。
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

ENTRY="$TEST_ROOT/bin/k8stoolbox"

# CASE: k8s_etcd_settings 显式覆盖环境变量
out=$(K8S_DISTRO=kubeadm ETCD_ENDPOINTS=https://10.0.0.1:2379 ETCD_CACERT=/tmp/ca ETCD_CERT=/tmp/cert ETCD_KEY=/tmp/key bash -c '
  set -u
  . "$1/vendor/shellkit/lib/bootstrap.sh"
  . "$1/lib/k8s.sh"
  k8s_etcd_settings
  printf "%s|%s|%s|%s\n" "$K8S_ETCD_ENDPOINTS" "$K8S_ETCD_CACERT" "$K8S_ETCD_CERT" "$K8S_ETCD_KEY"
' _ "$TEST_ROOT" 2>/dev/null)
assert_eq "https://10.0.0.1:2379|/tmp/ca|/tmp/cert|/tmp/key" "$out" "k8s_etcd_settings honors explicit overrides"

# CASE: k3s 与 kubeadm 默认证书路径
out=$(env -u ETCD_CACERT -u ETCD_CERT -u ETCD_KEY K8S_DISTRO=k3s bash -c '
  set -u
  . "$1/vendor/shellkit/lib/bootstrap.sh"
  . "$1/lib/k8s.sh"
  k8s_etcd_settings
  printf "%s|%s|%s\n" "$K8S_ETCD_CACERT" "$K8S_ETCD_CERT" "$K8S_ETCD_KEY"
' _ "$TEST_ROOT" 2>/dev/null)
assert_eq "/var/lib/rancher/k3s/server/tls/etcd/ca.crt|/var/lib/rancher/k3s/server/tls/etcd/server.crt|/var/lib/rancher/k3s/server/tls/etcd/server.key" "$out" "k3s default cert paths"
out=$(env -u ETCD_CACERT -u ETCD_CERT -u ETCD_KEY K8S_DISTRO=kubeadm bash -c '
  set -u
  . "$1/vendor/shellkit/lib/bootstrap.sh"
  . "$1/lib/k8s.sh"
  k8s_etcd_settings
  printf "%s|%s|%s\n" "$K8S_ETCD_CACERT" "$K8S_ETCD_CERT" "$K8S_ETCD_KEY"
' _ "$TEST_ROOT" 2>/dev/null)
assert_eq "/etc/kubernetes/pki/etcd/ca.crt|/etc/kubernetes/pki/etcd/server.crt|/etc/kubernetes/pki/etcd/server.key" "$out" "kubeadm default cert paths"

# CASE: 懒加载同级 etcd 工具箱（use_toolbox）
out=$(env -u SK_TOOLBOX_LOADED bash -c '
  set -u
  . "$1/vendor/shellkit/lib/bootstrap.sh"
  . "$1/lib/find_shellkit.sh"
  . "$1/lib/k8s.sh"
  iso="'"$TEST_TMP_ROOT"'/tb-load"
  rm -rf "$iso"; mkdir -p "$iso/proj" "$iso/etcd/lib" "$iso/home"
  printf "%s\n" "etcd_snapshot_save() { return 0; }" >"$iso/etcd/lib/bootstrap.sh"
  K8TB_ROOT="$iso/proj"
  HOME="$iso/home"
  k8s_etcd_toolbox_load || exit 4
  declare -F etcd_snapshot_save >/dev/null || exit 5
  printf "loaded\n"
' _ "$TEST_ROOT" 2>/dev/null)
assert_eq "loaded" "$out" "k8s_etcd_toolbox_load lazily loads sibling etcd toolbox"

# CASE: 未安装 etcd 工具箱返回 SK_PRECOND(3)
rc=0
env -u SK_TOOLBOX_LOADED bash -c '
  set -u
  . "$1/vendor/shellkit/lib/bootstrap.sh"
  . "$1/lib/find_shellkit.sh"
  . "$1/lib/k8s.sh"
  iso="'"$TEST_TMP_ROOT"'/tb-none"
  rm -rf "$iso"; mkdir -p "$iso/proj" "$iso/home"
  K8TB_ROOT="$iso/proj"
  HOME="$iso/home"
  k8s_etcd_toolbox_load
' _ "$TEST_ROOT" >/dev/null 2>&1 || rc=$?
assert_eq "3" "$rc" "missing etcd toolbox returns SK_PRECOND"

# CASE: backup_do_etcd 缺 etcd 工具箱时跳过且不失败
SKIPDIR="$TEST_TMP_ROOT/etcd-skip"
rm -rf "$SKIPDIR"; mkdir -p "$SKIPDIR"
out=$(bash -c '
  set -u
  . "$1/vendor/shellkit/lib/bootstrap.sh"
  . "$1/lib/k8s.sh"
  . "$1/lib/registry.sh"
  . "$1/commands/backup.sh"
  use_toolbox() { return 3; }
  backup_do_etcd "$2" 2>"$2/err.log"
  rc=$?
  printf "rc=%s\n" "$rc"
  grep -q "未安装 etcd 工具箱" "$2/err.log" && printf "warned\n"
' _ "$TEST_ROOT" "$SKIPDIR" 2>/dev/null)
assert_contains "$out" "rc=0" "backup_do_etcd skips without etcd toolbox"
assert_contains "$out" "warned" "backup_do_etcd warns about missing etcd toolbox"
assert_false test -e "$SKIPDIR/etcd.snapshot"

# CASE: backup_do_etcd 委托 etcd API 并显式传入 k8s 解析的连接参数
BDIR="$TEST_TMP_ROOT/etcd-delegate"
rm -rf "$BDIR"; mkdir -p "$BDIR"
: >"$BDIR/ca.crt"; : >"$BDIR/client.crt"; : >"$BDIR/client.key"
bash -c '
  set -u
  . "$1/vendor/shellkit/lib/bootstrap.sh"
  . "$1/lib/k8s.sh"
  . "$1/lib/registry.sh"
  . "$1/commands/backup.sh"
  d="$2"
  export ETCD_ENDPOINTS=https://etcd.k8s:2379
  export ETCD_CACERT="$d/ca.crt" ETCD_CERT="$d/client.crt" ETCD_KEY="$d/client.key"
  etcd_client_available() { return 0; }
  etcd_snapshot_save() {
    snap=$1; shift
    printf "%s\n" "$*" >"$d/save.args"
    printf "SNAPSHOT" >"$snap"
    return 0
  }
  etcd_snapshot_verify() { printf "%s\n" "$1" >"$d/verify.args"; return 0; }
  backup_do_etcd "$d" 2>"$d/err.log"
' _ "$TEST_ROOT" "$BDIR" >/dev/null 2>&1
out=$(cat "$BDIR/save.args" 2>/dev/null)
assert_contains "$out" "--endpoints https://etcd.k8s:2379" "passes k8s endpoints to etcd API"
assert_contains "$out" "--cacert $BDIR/ca.crt" "passes k8s cacert to etcd API"
assert_contains "$out" "--cert $BDIR/client.crt" "passes k8s cert to etcd API"
assert_contains "$out" "--key $BDIR/client.key" "passes k8s key to etcd API"
assert_true test -s "$BDIR/etcd.snapshot"
assert_eq "$BDIR/etcd.snapshot" "$(cat "$BDIR/verify.args" 2>/dev/null)" "verifies generated snapshot"
assert_contains "$(cat "$BDIR/err.log" 2>/dev/null)" "etcd 快照校验通过" "logs verify ok"

# CASE: restore_do_etcd 演练输出 etcdtoolbox 命令并保留 kubeadm/k3s 编排
RDRY="$TEST_TMP_ROOT/restore-dry"
rm -rf "$RDRY"; mkdir -p "$RDRY"
printf 'SNAPSHOT' >"$RDRY/etcd.snapshot"
out=$(K8S_DISTRO=k3s bash -c '
  set -u
  . "$1/vendor/shellkit/lib/bootstrap.sh"
  . "$1/lib/k8s.sh"
  . "$1/lib/registry.sh"
  . "$1/commands/restore.sh"
  export ETCD_RESTORE_DIR="$2/restore-data"
  restore_do_etcd "$2" ""
' _ "$TEST_ROOT" "$RDRY" 2>/dev/null)
assert_contains "$out" "etcdtoolbox snapshot restore" "dry-run points to etcd toolbox"
assert_contains "$out" "systemctl stop k3s" "keeps k3s orchestration"
assert_contains "$out" "mv /var/lib/rancher/k3s/server/db/etcd" "keeps k3s data dir switch"
assert_not_contains "$out" "etcdctl snapshot restore" "dry-run no longer emits raw etcdctl restore"

# CASE: restore_do_etcd --apply 缺 etcd 工具箱返回 SK_PRECOND(3)
rc=0
bash -c '
  set -u
  . "$1/vendor/shellkit/lib/bootstrap.sh"
  . "$1/lib/k8s.sh"
  . "$1/lib/registry.sh"
  . "$1/commands/restore.sh"
  use_toolbox() { return 3; }
  export ETCD_RESTORE_DIR="$2/restore-data"
  restore_do_etcd "$2" 1 >/dev/null 2>&1
' _ "$TEST_ROOT" "$RDRY" || rc=$?
assert_eq "3" "$rc" "restore_do_etcd apply requires etcd toolbox"

# CASE: restore_do_etcd --apply 委托 etcd 工具箱恢复原语
RAPP="$TEST_TMP_ROOT/restore-apply"
rm -rf "$RAPP"; mkdir -p "$RAPP"
printf 'SNAPSHOT' >"$RAPP/etcd.snapshot"
: >"$RAPP/ca.crt"; : >"$RAPP/client.crt"; : >"$RAPP/client.key"
bash -c '
  set -u
  . "$1/vendor/shellkit/lib/bootstrap.sh"
  . "$1/lib/k8s.sh"
  . "$1/lib/registry.sh"
  . "$1/commands/restore.sh"
  d="$2"
  export ETCD_RESTORE_DIR="$d/restore-data"
  export ETCD_ENDPOINTS=https://etcd.k8s:2379
  export ETCD_CACERT="$d/ca.crt" ETCD_CERT="$d/client.crt" ETCD_KEY="$d/client.key"
  etcd_snapshot_save() { return 0; }
  etcd_client_available() { return 0; }
  etcd_snapshot_verify() { printf "verified\n" >"$d/verify.log"; return 0; }
  etcd_snapshot_restore() {
    snap=$1; data=$2; shift 2
    printf "%s|%s|%s\n" "$snap" "$data" "$*" >"$d/restore.args"
    return 0
  }
  restore_do_etcd "$d" 1 2>"$d/err.log"
' _ "$TEST_ROOT" "$RAPP" >/dev/null 2>&1
assert_true test -f "$RAPP/verify.log"
out=$(cat "$RAPP/restore.args" 2>/dev/null)
assert_contains "$out" "$RAPP/etcd.snapshot|$RAPP/restore-data|" "restores snapshot to configured data dir"
assert_contains "$out" "--endpoints https://etcd.k8s:2379" "passes k8s endpoints on restore"
assert_true test -d "$RAPP/restore-data"

# CASE: k8stoolbox cheat etcd 只给 etcd 工具箱提示
out=$("$ENTRY" cheat etcd 2>/dev/null)
assert_contains "$out" "etcd 工具箱" "cheat etcd points to etcd toolbox"
assert_contains "$out" "etcdtoolbox cheat show etcd" "cheat etcd gives hint command"
assert_not_contains "$out" "ETCDCTL_API=3 etcdctl --endpoints" "cheat etcd no longer duplicates etcdctl cheatsheet"
out=$("$ENTRY" cheat backup 2>/dev/null)
assert_contains "$out" "etcdtoolbox cheat show snapshot" "cheat backup points to etcd toolbox"
