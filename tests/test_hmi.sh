#!/usr/bin/env bash
# 回归 HMI 打磨：长输出分页 + health 分级进度
#   - pager：用 APP_PAGER_FORCE_TTY=1（app_pager 的测试钩子）确定性验证分页
#     分支，不依赖 pty —— GitHub runner 的 pty 行为跨平台不一致（ubuntu 上
#     pty 断言曾把直通输出误判成走了 pager）。
#   - health all：逐项打 "[n/7] xxx" 进度（stderr）。用例自带 stub kubectl，
#     与跑测试的机器装没装 kubectl 无关（macOS runner 就没装）。
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

ENTRY="$TEST_ROOT/bin/k8stoolbox"
export KUBECONFIG="$TEST_TMP_ROOT/no-such-kubeconfig"

# ---- 桩 pager：被调用时把参数写进标记文件并吞掉 stdin ----
PSTUB="$TEST_TMP_ROOT/pager.sh"
CALLED="$TEST_TMP_ROOT/pager.called"
cat >"$PSTUB" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${PAGER_CALLED:?}"
cat >/dev/null
EOF
chmod +x "$PSTUB"

# CASE: 终端下 llms 必须调用 PAGER（桩记录到调用即证明）
rm -f "$CALLED"
out=$(APP_PAGER_FORCE_TTY=1 PAGER="$PSTUB" PAGER_CALLED="$CALLED" "$ENTRY" llms 2>/dev/null)
assert_true test -f "$CALLED"
assert_contains "$(cat "$CALLED")" "-R" "pager should get -R by default"
assert_not_contains "$out" "llms.txt" "TTY output must go through PAGER"

# CASE: 非 TTY 必须绕过 pager（内容完整，桩不被调用）
rm -f "$CALLED"
out=$(PAGER="$PSTUB" PAGER_CALLED="$CALLED" "$ENTRY" llms 2>/dev/null)
assert_contains "$out" "llms.txt" "non-TTY must bypass pager"
assert_false test -f "$CALLED"

# CASE: NO_PAGER=1 在终端下也直通（内容完整）
rm -f "$CALLED"
out=$(APP_PAGER_FORCE_TTY=1 NO_PAGER=1 PAGER="$PSTUB" PAGER_CALLED="$CALLED" "$ENTRY" llms 2>/dev/null)
assert_contains "$out" "llms.txt" "NO_PAGER must bypass pager even on TTY"
assert_false test -f "$CALLED"

# CASE: PAGER 不存在时降级直通（不许丢输出、不许报错）
rm -f "$CALLED"
out=$(APP_PAGER_FORCE_TTY=1 PAGER="$TEST_TMP_ROOT/no-such-pager-xyz" "$ENTRY" llms 2>/dev/null)
assert_contains "$out" "llms.txt" "missing pager must fall back to cat"

# CASE: cheat 同样走 pager（同一封装，抽查一处）
rm -f "$CALLED"
out=$(APP_PAGER_FORCE_TTY=1 PAGER="$PSTUB" PAGER_CALLED="$CALLED" "$ENTRY" cheat all 2>/dev/null)
assert_true test -f "$CALLED"

# ---------- health 进度（自带 stub kubectl，环境无关） ----------
STUB="$TEST_TMP_ROOT/stubbin"
mkdir -p "$STUB"
cat >"$STUB/kubectl" <<'EOF'
#!/usr/bin/env bash
echo "error: unreachable" >&2
exit 1
EOF
chmod +x "$STUB/kubectl"

err=$(PATH="$STUB:$PATH" KUBECONFIG="$TEST_TMP_ROOT/no-such-kubeconfig" "$ENTRY" health all 2>&1 >/dev/null)
for i in 1 2 3 4 5 6 7; do
  case "$err" in
    *"[$i/7]"*) ;;
    *) _fail "missing progress [$i/7] in health output" ;;
  esac
done
assert_contains "$err" "[1/7] nodes" "progress names first check"
assert_contains "$err" "[7/7] api" "progress names last check"
