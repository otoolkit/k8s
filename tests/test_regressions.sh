#!/usr/bin/env bash
# 回归 issue #1–#4：
#   #1 health 未知动作必须 rc=2（打印 ERROR 就不能是成功退出）
#   #2 --verbose 必须真的产出 debug（帮助承诺 enable debug output）
#   #3 文档三处清单与 --help 一致（llms 标题数字、llms 表行数、README 全覆盖）
#   #4 交互菜单 EOF 必须以非 0 退出（ERROR 与 rc=0 不许同框）
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

ENTRY="$TEST_ROOT/bin/k8stoolbox"

# 隔离宿主 kubeconfig：本文件只测「用法/退出码/debug/菜单」语义，不需要真集群。
# 不隔离的话，宿主里一个打不通的 context（如隧道黑洞）会让 health 的每次
# kubectl 调用等 TCP 超时，测试被环境拖死（2026-12-14 实测踩到）。
export KUBECONFIG="$TEST_TMP_ROOT/no-such-kubeconfig"
K8S_CONTEXT=""
export K8S_CONTEXT

# ================= #1 health 未知动作退出码 =================

# CASE: health 未知动作 rc=2（用法错）
assert_exit_code 2 "$ENTRY" health nosuchsub

# CASE: 错误信息照常给出（含建议）
out=$("$ENTRY" health nosuchsub 2>&1)
assert_contains "$out" "未知动作" "health unknown action must log the error"

# CASE: --json 分支同样 rc=2（同一处丢码，两条路径都要守）
assert_exit_code 2 "$ENTRY" health nosuchsub --json

# CASE: 用法错**优先于**环境前置条件 —— 没有 kubectl 的机器上也必须退 2
#
# ⚠️ 这条把「次序规则」钉成**机器无关**的断言：把 kubectl 从 PATH 里摘掉，
# 再跑一次未知动作。原来的用例（直接跑 health nosuchsub）只在**没装 kubectl**
# 的机器上才咬得住这条规则 —— CI 的 ubuntu runner 有 kubectl ⇒ 即便有人把
# 前置条件挪回用法校验之前，它照样绿 ⇒ 缺陷能溜过 2/3 的平台。
# macos-latest CI 实测过这个形态：runner 没装 kubectl ⇒ 退 3，断言当场红。
_path_saved=$PATH
_bash_bin=$(command -v bash 2>/dev/null || printf '/bin/bash')
if command -v kubectl >/dev/null 2>&1; then
  # 不能整目录删掉：/usr/bin/kubectl 与 dirname/readlink/tr 同目录（Kylin 等
  # 发行版就是如此）。在临时目录里给 PATH 中除 kubectl 外的命令建软链，
  # 得到「有 coreutils、没有 kubectl」的 PATH。
  _shim="$TEST_TMP_ROOT/nokubectl-bin"
  mkdir -p "$_shim"
  _ifs_saved=$IFS
  IFS=:
  for _p in $PATH; do
    [ -d "$_p" ] || continue
    for _f in "$_p"/*; do
      [ -e "$_f" ] || continue
      _bn=${_f##*/}
      [ "$_bn" = "kubectl" ] && continue
      [ -e "$_shim/$_bn" ] || ln -s "$_f" "$_shim/$_bn" 2>/dev/null || true
    done
  done
  IFS=$_ifs_saved
  PATH="$_shim"
fi
assert_exit_code 2 "$_bash_bin" "$ENTRY" health nosuchsub
PATH=$_path_saved

# ================= #2 --verbose =================

# 用 stub kubectl：断言必须与「机器装没装 kubectl」无关
# （CI 的 macOS runner 没有 kubectl，真 kubectl 会让这组用例整个失效）
STUB="$TEST_TMP_ROOT/stubbin"
mkdir -p "$STUB"
cat >"$STUB/kubectl" <<'EOF'
#!/bin/sh
case "${1:-}" in
  version) echo "Client Version: v0.0.0-stub" ;;
esac
exit 0
EOF
chmod +x "$STUB/kubectl"

# CASE: --verbose 产出 [DEBUG] 且能看到 kubectl 调用
err=$(PATH="$STUB:$PATH" "$ENTRY" --verbose health all 2>&1 >/dev/null)
assert_contains "$err" "[DEBUG]" "--verbose must emit DEBUG lines"
assert_contains "$err" "kubectl" "debug line should show the kubectl call"

# CASE: 不带 --verbose 时没有任何 [DEBUG]
err=$(PATH="$STUB:$PATH" "$ENTRY" health all 2>&1 >/dev/null)
assert_not_contains "$err" "[DEBUG]" "no DEBUG output without --verbose"

# CASE: --verbose 不污染 stdout（stdout 仍是纯数据）
out=$(PATH="$STUB:$PATH" "$ENTRY" --verbose health all 2>/dev/null)
assert_not_contains "$out" "[DEBUG]" "DEBUG must not leak to stdout"

# ================= #3 文档清单一致性 =================

help_count=$("$ENTRY" --help | awk '/^Commands:/{f=1;next} /^Options:/{f=0} f && /^  [a-z]/{print $1}' | wc -l | tr -d ' ')
llms_header=$(sed -n 's/^## 命令速览（\([0-9][0-9]*\) 个）$/\1/p' "$TEST_ROOT/docs/llms.txt")
llms_rows=$(awk '/^## 命令速览/{f=1;next} /^## /{f=0} f && /^\| `/{c++} END{print c+0}' "$TEST_ROOT/docs/llms.txt")

# 失配时先把两边清单打出来（CI 与本机命令数不一致时不用盲猜是哪两条）
if [ "$help_count" != "$llms_header" ] || [ "$help_count" != "$llms_rows" ]; then
  {
    echo "debug: help_count=$help_count llms_header=$llms_header llms_rows=$llms_rows"
    echo "debug: help command list:"
    "$ENTRY" --help | awk '/^Commands:/{f=1;next} /^Options:/{f=0} f && /^  [a-z]/{print "  - "$1}'
    echo "debug: SHELLKIT_LANG=$SHELLKIT_LANG HOME_EXT=$(ls "$HOME/.k8stoolbox/ext" 2>/dev/null | tr '\n' ' ')"
  } >&2
fi

# CASE: llms.txt 速览标题数字 == --help 实际命令数
assert_eq "$help_count" "$llms_header" "llms heading count must match --help"

# CASE: llms.txt 速览表行数 == --help 实际命令数
assert_eq "$help_count" "$llms_rows" "llms table row count must match --help"

# CASE: README 命令一览必须覆盖每个命令（分组表，行数≠命令数，逐名断言）
readme_sec=$(awk '/^## 命令一览/{f=1;next} /^## /{f=0} f' "$TEST_ROOT/README.md")
_cmd_line=$("$ENTRY" --help | awk '/^Commands:/{f=1;next} /^Options:/{f=0} f && /^  [a-z]/{print $1}')
while IFS= read -r _c; do
  [ -n "$_c" ] || continue
  assert_contains "$readme_sec" "\`$_c\`" "README command table must list $_c"
done <<EOF
$_cmd_line
EOF

# ================= #4 交互菜单 EOF 退出码 =================

if ! command -v python3 >/dev/null 2>&1; then
  echo "SKIP: python3 not available for pty test"
  exit 0
fi

# pty 驱动：起交互模式，按脚本发键，只靠 waitpid 判退出（os.read 抛 EIO 不算挂死）
_drive() {
  # $1 = 空格分隔的按键序列（\x04=Ctrl-D, q\\n=退出, 1\\n=进组）
  python3 - "$ENTRY" "$1" <<'PY'
import os, pty, select, sys, time, signal

entry, script = sys.argv[1], sys.argv[2]
keys = [k.encode().decode('unicode_escape').encode('latin1') for k in script.split()] if script else []
PROMPT = '选择'.encode()

pid, fd = pty.fork()
if pid == 0:
    os.execv('/bin/bash', ['/bin/bash', '-c', entry])

out = b''
idx = 0
start = time.time()

def reap(grace):
    deadline = time.time() + grace
    while time.time() < deadline:
        wp, status = os.waitpid(pid, os.WNOHANG)
        if wp != 0:
            if hasattr(os, 'waitstatus_to_exitcode'):
                return os.waitstatus_to_exitcode(status)
            if os.WIFEXITED(status):
                return os.WEXITSTATUS(status)
            if os.WIFSIGNALED(status):
                return -os.WTERMSIG(status)
            return 1
        select.select([fd], [], [], 0.3)
    return None

while time.time() - start < 12:
    r, _, _ = select.select([fd], [], [], 0.3)
    if r:
        try:
            data = os.read(fd, 4096)
        except OSError:
            data = b''
        if data:
            out += data
    if idx < len(keys) and out.count(PROMPT) > idx:
        time.sleep(0.3)
        try:
            os.write(fd, keys[idx])
        except OSError:
            break
        idx += 1

rc = reap(8) if idx >= len(keys) else None
if rc is not None:
    try:
        os.close(fd)
    except OSError:
        pass
    print('EXIT=%d' % rc)
    sys.exit(0)

try:
    os.kill(pid, signal.SIGKILL)
    os.waitpid(pid, 0)
except (ProcessLookupError, ChildProcessError):
    pass
try:
    os.close(fd)
except OSError:
    pass
print('HANG')
PY
}

# CASE: 主提示符 EOF → rc=1（打了 ERROR 就不能是成功退出）
result=$(_drive '\x04')
assert_eq "EXIT=1" "$result" "main-prompt EOF must exit 1"

# CASE: q 退出仍是 rc=0（回归保护）
result=$(_drive 'q\n')
assert_eq "EXIT=0" "$result" "q must still exit 0"

# CASE: 子菜单 EOF 后回到主菜单，再 EOF 必须以 rc=1 收场
result=$(_drive '1\n \x04 \x04')
assert_eq "EXIT=1" "$result" "submenu-then-main EOF must exit 1"

# CASE: 主提示符 Ctrl-C → 提示并干净退出 rc=130（issue#15）
# bash 3.2 的 read 在带 trap 时会被重启，提示符处做不到「取消后继续」；
# 设计取舍：立即回显「已取消（Ctrl-C），退出」+ rc=130，而不是无声掉回 shell。
result=$(_drive '\x03')
assert_eq "EXIT=130" "$result" "Ctrl-C must exit cleanly with 130"

# ================= #5 diag/logs 失败不许打 OK、不许 rc=0 =================
# KUBECONFIG 指向不存在的文件 ⇒ 集群必然不可达，与运行环境无关

# CASE: diag 集群不可达 → rc=3，且不得出现 [ OK ] 诊断完成
out=$(KUBECONFIG=/nonexistent/kubeconfig "$ENTRY" diag pod --name nosuchpod -o "$TEST_TMP_ROOT/diag-t" 2>&1)
_drc=0
KUBECONFIG=/nonexistent/kubeconfig "$ENTRY" diag pod --name nosuchpod -o "$TEST_TMP_ROOT/diag-t" >/dev/null 2>&1 || _drc=$?
assert_eq "3" "$_drc" "diag must fail rc=3 when cluster unreachable"
assert_not_contains "$out" "[ OK ] 诊断完成" "diag must not claim OK after ERROR"

# CASE: logs collect 集群不可达 → rc=3，且不得出现 [ OK ] 日志已收集
out=$(KUBECONFIG=/nonexistent/kubeconfig "$ENTRY" logs collect -o "$TEST_TMP_ROOT/logs-t" 2>&1)
_lrc=0
KUBECONFIG=/nonexistent/kubeconfig "$ENTRY" logs collect -o "$TEST_TMP_ROOT/logs-t" >/dev/null 2>&1 || _lrc=$?
assert_eq "3" "$_lrc" "logs collect must fail rc=3 when cluster unreachable"
assert_not_contains "$out" "[ OK ] 日志已收集" "logs must not claim OK after ERROR"

# CASE: logs pod 缺 --name → rc=2（用法错不许被 || true 吞掉）
out=$("$ENTRY" logs pod 2>&1)
_prc=0
"$ENTRY" logs pod >/dev/null 2>&1 || _prc=$?
assert_eq "2" "$_prc" "logs pod without --name must be rc=2"
assert_not_contains "$out" "[ OK ] 日志已收集" "usage error must not be followed by OK"
