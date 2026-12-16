#!/usr/bin/env bash
# 架构层测试：registry 元数据、扩展发现、embed、交互式守卫。
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

ENTRY="$TEST_ROOT/bin/k8stoolbox"
WORKDIR="${TEST_TMP_ROOT:-/tmp}/k8tb-arch"
mkdir -p "$WORKDIR"

# ---------- registry ----------

# CASE: 基础层可独立 source，不带命令
out=$(bash -c ". '$TEST_ROOT/lib/bootstrap.sh' 2>/dev/null; echo cmds=\${#K8TB_REG_NAME[@]} api=\$K8TB_API_VERSION")
assert_contains "$out" "cmds=0" "bootstrap alone registers no commands"
assert_contains "$out" "api=1" "API version is exported"

# CASE: 装配后内置命令带元数据
out=$(bash -c ". '$TEST_ROOT/lib/bootstrap.sh' 2>/dev/null; . '$TEST_ROOT/lib/app.sh' 2>/dev/null
  echo group=\$(k8tb_cmd_get backup group)
  echo risk=\$(k8tb_cmd_get clean risk)
  echo origin=\$(k8tb_cmd_get backup origin)
  echo ext=\$(k8tb_cmd_get hello origin)")
assert_contains "$out" "group=备份与恢复" "backup has a group"
assert_contains "$out" "risk=high" "clean is high risk"
assert_contains "$out" "origin=core" "core origin tag"
assert_contains "$out" "ext=ext:" "extension origin tag"

# CASE: k8tb_cmd_get 字段错误返回 2，命令不存在返回 3
bash -c ". '$TEST_ROOT/lib/bootstrap.sh' 2>/dev/null; . '$TEST_ROOT/lib/app.sh' 2>/dev/null
  k8tb_cmd_get backup nosuchfield" >/dev/null 2>&1
assert_eq "2" "$?" "unknown field returns SK_USAGE"
bash -c ". '$TEST_ROOT/lib/bootstrap.sh' 2>/dev/null; . '$TEST_ROOT/lib/app.sh' 2>/dev/null
  k8tb_cmd_get nosuchcmd desc" >/dev/null 2>&1
assert_eq "3" "$?" "unknown command returns SK_PRECOND"

# CASE: 重复注册被拒绝
bash -c ". '$TEST_ROOT/lib/bootstrap.sh' 2>/dev/null; . '$TEST_ROOT/lib/app.sh' 2>/dev/null
  k8tb_cmd backup 'dup' ''" >/dev/null 2>&1
assert_eq "2" "$?" "duplicate registration is rejected"

# CASE: k8tb_cmd_ready 检查依赖
bash -c ". '$TEST_ROOT/lib/bootstrap.sh' 2>/dev/null; . '$TEST_ROOT/lib/app.sh' 2>/dev/null
  k8tb_cmd_ready cheat" >/dev/null 2>&1
assert_eq "0" "$?" "cheat has no deps and is ready"
# health 依赖 kubectl：装了就该 ready，没装就该报缺
if command -v kubectl >/dev/null 2>&1; then
  bash -c ". '$TEST_ROOT/lib/bootstrap.sh' 2>/dev/null; . '$TEST_ROOT/lib/app.sh' 2>/dev/null
    k8tb_cmd_ready health" >/dev/null 2>&1
  assert_eq "0" "$?" "health is ready when kubectl exists"
else
  bash -c ". '$TEST_ROOT/lib/bootstrap.sh' 2>/dev/null; . '$TEST_ROOT/lib/app.sh' 2>/dev/null
    k8tb_cmd_ready health" >/dev/null 2>&1
  assert_eq "3" "$?" "health reports missing kubectl when absent"
fi

# ---------- 扩展 ----------

# CASE: 扩展里的命令能直接执行
out=$("$ENTRY" hello --who tester 2>/dev/null)
assert_contains "$out" "hello tester" "extension command runs"

# CASE: extend list 认得出扩展来源
out=$("$ENTRY" extend list 2>/dev/null)
assert_contains "$out" "ext:" "extend list shows extension origin"
assert_contains "$out" "hello" "extend list shows the hello command"

# CASE: extend path 列出查找路径
out=$("$ENTRY" extend path 2>/dev/null)
assert_contains "$out" "ext" "extend path mentions ext dir"

# CASE: extend new 生成骨架，重复生成报错
export K8TB_EXT_DIR="$WORKDIR/ext"
rm -rf "$K8TB_EXT_DIR"
f=$("$ENTRY" extend new mytool 2>/dev/null | tail -1)
assert_true test -f "$f"
assert_contains "$(cat "$f")" "k8tb_cmd mytool" "scaffold registers the command"
"$ENTRY" extend new mytool >/dev/null 2>&1
assert_eq "3" "$?" "second extend new refuses to overwrite"

# CASE: 新扩展目录里的命令被自动加载
out=$(bash -c "export K8TB_EXT_DIR='$WORKDIR/ext'
  . '$TEST_ROOT/lib/bootstrap.sh' 2>/dev/null
  . '$TEST_ROOT/lib/app.sh' 2>/dev/null
  k8tb_cmd_get mytool desc")
assert_contains "$out" "mytool" "newly scaffolded extension is loaded"

# CASE: extend new 拒绝非法名字
"$ENTRY" extend new 'bad name' >/dev/null 2>&1
assert_eq "2" "$?" "invalid extension name is rejected"

# ---------- 交互守卫 ----------

# CASE: 无终端进交互模式返回 3，且给出可执行提示
out=$("$ENTRY" < /dev/null 2>&1)
assert_eq "3" "$?" "interactive without tty returns SK_PRECOND"
assert_contains "$out" "交互模式需要终端" "interactive guard explains itself"
assert_contains "$out" "k8stoolbox" "guard suggests direct invocation"

# ---------- embed ----------

# CASE: embed to 拷出基础库，另一进程 source 后 API 可用
TGT="$WORKDIR/consumer"
rm -rf "$TGT" && mkdir -p "$TGT"
"$ENTRY" embed to "$TGT" >/dev/null 2>&1
assert_true test -f "$TGT/vendor/k8stoolbox/lib/bootstrap.sh"
assert_true test -f "$TGT/vendor/shellkit/lib/bootstrap.sh"
assert_true test -f "$TGT/vendor/k8stoolbox/API.md"
# 老布局（target 自带 vendor/shellkit）不再产生
assert_false test -d "$TGT/vendor/k8stoolbox/vendor"

out=$(bash -c "set -euo pipefail
  . '$TGT/vendor/k8stoolbox/lib/bootstrap.sh'
  echo api=\$K8TB_API_VERSION
  echo size=\$(k8s_human_size 2048)")
assert_contains "$out" "api=1" "embedded library exports API version"
assert_contains "$out" "size=2K" "embedded library functions work"

# CASE: embed 二次执行需 --force
"$ENTRY" embed to "$TGT" >/dev/null 2>&1
assert_eq "3" "$?" "second embed refuses without --force"
"$ENTRY" embed to "$TGT" --force >/dev/null 2>&1
assert_eq "0" "$?" "embed --force overwrites"

# CASE: 共享槽已有 shellkit 就跳过（嵌第二个 toolbox 的场景），--force 才刷新
TGT2="$WORKDIR/consumer2"
rm -rf "$TGT2" && mkdir -p "$TGT2/vendor/shellkit/lib"
: >"$TGT2/vendor/shellkit/lib/bootstrap.sh"
echo "MARKER=old" >"$TGT2/vendor/shellkit/MARKER"
"$ENTRY" embed to "$TGT2" >/dev/null 2>&1
assert_eq "0" "$?" "embed alongside existing shared slot succeeds"
assert_true test -f "$TGT2/vendor/k8stoolbox/lib/bootstrap.sh"
assert_true test -f "$TGT2/vendor/shellkit/MARKER"
"$ENTRY" embed to "$TGT2" --force >/dev/null 2>&1
assert_eq "0" "$?" "embed --force refreshes the shared slot"
assert_false test -f "$TGT2/vendor/shellkit/MARKER"
assert_true test -s "$TGT2/vendor/shellkit/lib/bootstrap.sh"

# CASE: api 命令输出文档
out=$("$ENTRY" api 2>/dev/null)
assert_contains "$out" "K8sToolbox 公开 API" "api prints the API doc"
assert_contains "$out" "k8tb_cmd" "api documents k8tb_cmd"

# CASE: embed 目标路径被普通文件占用 → 友好报错 rc=3（不是裸 mkdir 错）
FTP="$WORKDIR/fileproj"
rm -rf "$FTP" && mkdir -p "$FTP/vendor"
: >"$FTP/vendor/k8stoolbox"
out=$("$ENTRY" embed to "$FTP" 2>&1)
assert_eq "3" "$?" "embed onto a file is precondition error"
assert_contains "$out" "不是目录" "embed onto a file explains the conflict"
assert_not_contains "$out" "mkdir:" "no raw mkdir error"

# CASE: embed 共享槽路径被普通文件占用 → 友好报错 rc=3
SFP="$WORKDIR/slotfile"
rm -rf "$SFP" && mkdir -p "$SFP/vendor"
: >"$SFP/vendor/shellkit"
out=$("$ENTRY" embed to "$SFP" 2>&1)
assert_eq "3" "$?" "embed with slot-as-file is precondition error"
assert_contains "$out" "不是目录" "slot-as-file explained"
