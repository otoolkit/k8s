#!/usr/bin/env bash
# 回归 HMI 打磨：长输出分页 + health 分级进度
#   - pager：仅 stdout 是终端时生效；PAGER 可覆盖、NO_PAGER=1 直通
#   - health all：逐项打 "[n/7] xxx" 进度（stderr）
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

ENTRY="$TEST_ROOT/bin/k8stoolbox"
export KUBECONFIG="$TEST_TMP_ROOT/no-such-kubeconfig"

# ---------- pager 行为（pty 断言） ----------

# CASE: 终端下走 PAGER（用 PAGER=true 吞掉输出证明真的调了 pager）
out=$(python3 - "$ENTRY" <<'PY'
import os, pty, select, sys, time, signal
entry = sys.argv[1]
pid, fd = pty.fork()
if pid == 0:
    os.environ['PAGER'] = 'true'
    os.execv('/bin/bash', ['/bin/bash', '-c', entry + ' llms'])
out = b''; start = time.time()
while time.time() - start < 12:
    r, _, _ = select.select([fd], [], [], 0.3)
    if r:
        try: d = os.read(fd, 4096)
        except OSError: d = b''
        if not d: break
        out += d
    wp, _ = os.waitpid(pid, os.WNOHANG)
    if wp: break
try: os.close(fd)
except OSError: pass
print(out.decode('utf-8', 'replace'))
PY
)
assert_not_contains "$out" "llms.txt" "TTY output must go through PAGER (true swallows it)"

# CASE: 非 TTY 必须绕过 pager（内容完整）
out=$(PAGER=true "$ENTRY" llms 2>/dev/null)
assert_contains "$out" "llms.txt" "non-TTY must bypass pager"

# CASE: NO_PAGER=1 在终端下也直通
out=$(python3 - "$ENTRY" <<'PY'
import os, pty, select, sys, time
entry = sys.argv[1]
pid, fd = pty.fork()
if pid == 0:
    os.environ['PAGER'] = 'true'
    os.environ['NO_PAGER'] = '1'
    os.execv('/bin/bash', ['/bin/bash', '-c', entry + ' llms'])
out = b''; start = time.time()
while time.time() - start < 12:
    r, _, _ = select.select([fd], [], [], 0.3)
    if r:
        try: d = os.read(fd, 4096)
        except OSError: d = b''
        if not d: break
        out += d
    wp, _ = os.waitpid(pid, os.WNOHANG)
    if wp: break
try: os.close(fd)
except OSError: pass
print(out.decode('utf-8', 'replace'))
PY
)
assert_contains "$out" "llms.txt" "NO_PAGER must bypass pager even on TTY"

# ---------- health 进度 ----------

# CASE: health all 逐项打 "[n/7] xxx" 进度（stderr）
err=$(KUBECONFIG="$TEST_TMP_ROOT/no-such-kubeconfig" "$ENTRY" health all 2>&1 >/dev/null)
for i in 1 2 3 4 5 6 7; do
  case "$err" in
    *"[$i/7]"*) ;;
    *) _fail "missing progress [$i/7] in health output" ;;
  esac
done
assert_contains "$err" "[1/7] nodes" "progress names first check"
assert_contains "$err" "[7/7] api" "progress names last check"
