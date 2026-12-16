#!/usr/bin/env bash
# bootstrap 解析链与加载守卫：SHELLKIT_DIR / 组装根共享副本 / 同级检出 / 自带 vendor，
# 以及「同一进程只载一次」——多工程组装进一个 bash 时不得冲掉先注册的命令。
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

FIND="$TEST_ROOT/lib/find_shellkit.sh"
assert_true test -f "$FIND"

# 解析/加载都在干净子进程里跑：本文件自己不预载 shellkit，守卫才有「第一次」可测。
# 宿主机的上级目录可能恰好有 shellkit/ 或 vendor/，所以解析用例一律在
# 隔离临时树里搭「假工程」，不直接拿 TEST_ROOT 当项目根。
# 每个用例输出一行结果或以非零码退出。

# CASE: find_shellkit —— 默认命中工程自带 vendor（上级干净时）
rc=0
out=$(env -u SHELLKIT_DIR -u SHELLKIT_ROOT -u SHELLKIT_LIB -u SHELLKIT_LOADED -u SK_VERSION \
  bash -c '
    set -u
    iso="'"$TEST_TMP_ROOT"'/iso-own-$$"
    mkdir -p "$iso/proj/vendor/shellkit/lib"
    : >"$iso/proj/vendor/shellkit/lib/bootstrap.sh"
    . "'"$FIND"'"
    find_shellkit "$iso/proj" "$iso/proj" || exit 3
    printf "ROOT=%s\n" "$SHELLKIT_ROOT"
  ') || rc=$?
assert_eq "0" "$rc" "find_shellkit own vendor exit"
assert_contains "$out" "/iso-own-" "isolated own-vendor project"
assert_contains "$out" "/proj/vendor/shellkit" "own vendor hit when no parent candidates"

# CASE: find_shellkit —— 组装根共享副本优先于工程自带 vendor
rc=0
out=$(env -u SHELLKIT_DIR -u SHELLKIT_ROOT -u SHELLKIT_LIB -u SHELLKIT_LOADED -u SK_VERSION \
  bash -c '
    set -u
    asm="'"$TEST_TMP_ROOT"'/asm-$$"
    mkdir -p "$asm/vendor/shellkit/lib" "$asm/proj/vendor/shellkit/lib"
    : >"$asm/vendor/shellkit/lib/bootstrap.sh"
    : >"$asm/proj/vendor/shellkit/lib/bootstrap.sh"
    # 两个候选都在：共享副本必须赢
    . "'"$FIND"'"
    find_shellkit "$asm/proj" "$asm/proj" || exit 3
    printf "ROOT=%s\n" "$SHELLKIT_ROOT"
  ') || rc=$?
assert_eq "0" "$rc" "find_shellkit parent vendor exit"
assert_contains "$out" "/asm-" "parent-vendor project"
assert_contains "$out" "/vendor/shellkit" "parent vendor path returned"
# 共享副本在 proj 的上级，不在 proj 自己下面
assert_not_contains "$out" "/proj/vendor/shellkit" "parent vendor beats own vendor"

# CASE: find_shellkit —— $SHELLKIT_DIR 显式指定最优先
rc=0
out=$(env -u SHELLKIT_ROOT -u SHELLKIT_LIB -u SHELLKIT_LOADED -u SK_VERSION \
  SHELLKIT_DIR="$TEST_ROOT/vendor/shellkit" \
  bash -c '
    set -u
    . "'"$FIND"'"
    find_shellkit "'"$TEST_ROOT"'" "'"$TEST_ROOT"'" || exit 3
    printf "ROOT=%s\n" "$SHELLKIT_ROOT"
  ') || rc=$?
assert_eq "0" "$rc" "SHELLKIT_DIR override exit"
assert_eq "ROOT=$TEST_ROOT/vendor/shellkit" "$out" "SHELLKIT_DIR wins"

# CASE: find_shellkit —— 什么都没有时报 3
rc=0
out=$(env -u SHELLKIT_DIR -u SHELLKIT_ROOT -u SHELLKIT_LIB -u SHELLKIT_LOADED -u SK_VERSION \
  HOME="$TEST_TMP_ROOT/nohome" \
  bash -c '
    set -u
    mkdir -p "$HOME"
    . "'"$FIND"'"
    # 塞进空目录当「项目根」，且避开宿主机的用户/系统安装
    empty="'"$TEST_TMP_ROOT"'/empty-proj"
    mkdir -p "$empty"
    find_shellkit "$empty" "$empty" >/dev/null
  ') || rc=$?
assert_eq "3" "$rc" "nothing found exits 3"

# CASE: load_shellkit —— 加载后 API 可用，且 SHELLKIT_LOADED 已设
# （用 SHELLKIT_DIR 钉死落点：宿主机上级可能有 ../shellkit 检出，会抢先命中）
rc=0
out=$(env -u SHELLKIT_ROOT -u SHELLKIT_LIB -u SHELLKIT_LOADED -u SK_VERSION \
  SHELLKIT_DIR="$TEST_ROOT/vendor/shellkit" \
  bash -c '
    set -u
    . "'"$FIND"'"
    load_shellkit "'"$TEST_ROOT"'" "'"$TEST_ROOT"'" || exit 3
    declare -F log_info >/dev/null || exit 4
    declare -F cli_cmd >/dev/null || exit 5
    printf "LOADED=%s\n" "$SHELLKIT_LOADED"
  ') || rc=$?
assert_eq "0" "$rc" "load_shellkit provides API"
assert_eq "LOADED=$TEST_ROOT/vendor/shellkit" "$out" "SHELLKIT_LOADED set to resolved root"

# CASE: load_shellkit —— 二次加载不得重置 SK_CLI_NAMES（组装多工程的核心守卫）
rc=0
out=$(env -u SHELLKIT_ROOT -u SHELLKIT_LIB -u SHELLKIT_LOADED -u SK_VERSION \
  SHELLKIT_DIR="$TEST_ROOT/vendor/shellkit" \
  bash -c '
    set -u
    . "'"$FIND"'"
    load_shellkit "'"$TEST_ROOT"'" "'"$TEST_ROOT"'" || exit 3
    cli_cmd __probe_cmd "probe" "__probe_cmd" || exit 4
    cli_has __probe_cmd || exit 5
    # 第二次：同一进程再装另一个工程的 bootstrap 路径
    load_shellkit "'"$TEST_ROOT"'" "'"$TEST_ROOT"'" || exit 6
    cli_has __probe_cmd || exit 7
    printf "GUARD=ok\n"
  ') || rc=$?
assert_eq "0" "$rc" "load guard keeps registry"
assert_eq "GUARD=ok" "$out" "second load is a no-op"

# CASE: load_shellkit —— 组装布局下无自带 vendor 也能加载（剥离后的形态）
rc=0
out=$(env -u SHELLKIT_DIR -u SHELLKIT_ROOT -u SHELLKIT_LIB -u SHELLKIT_LOADED -u SK_VERSION \
  bash -c '
    set -u
    asm="'"$TEST_TMP_ROOT"'/asm-stripped-$$"
    mkdir -p "$asm/vendor/shellkit" "$asm/proj"
    cp -R "'"$TEST_ROOT"'/vendor/shellkit/." "$asm/vendor/shellkit/"
    . "'"$FIND"'"
    load_shellkit "$asm/proj" "$asm/proj" || exit 3
    declare -F log_info >/dev/null || exit 4
    printf "ROOT=%s\n" "$SHELLKIT_ROOT"
  ') || rc=$?
assert_eq "0" "$rc" "stripped project loads shared shellkit"
assert_contains "$out" "/asm-stripped-" "stripped project uses parent vendor"
assert_contains "$out" "/vendor/shellkit" "stripped project resolved shellkit root"
assert_not_contains "$out" "/proj/vendor" "stripped project has no own vendor hit"

# CASE: bootstrap 二次 source —— 完整入口进来也走守卫
rc=0
out=$(env -u SHELLKIT_ROOT -u SHELLKIT_LIB -u SHELLKIT_LOADED -u SK_VERSION \
  SHELLKIT_DIR="$TEST_ROOT/vendor/shellkit" \
  bash -c '
    set -u
    . "'"$TEST_ROOT"'/lib/bootstrap.sh" || exit 3
    cli_cmd __probe_boot "probe" "__probe_boot" || exit 4
    . "'"$TEST_ROOT"'/lib/bootstrap.sh" || exit 5
    cli_has __probe_boot || exit 6
    printf "BOOT=ok\n"
  ') || rc=$?
assert_eq "0" "$rc" "double bootstrap keeps registry"
assert_eq "BOOT=ok" "$out" "double bootstrap is safe"

# ---- use_toolbox：组合复用（借别的 toolbox 的能力，不借它的 shellkit）----

# CASE: use_toolbox —— 同级目录命中，API 可用且出参已设
tb=$(tmpdir)
mkdir -p "$tb/proj" "$tb/faketb/lib"
cat >"$tb/faketb/lib/bootstrap.sh" <<'EOF'
FAKE_API=1
fake_hello() { printf '%s' hello; }
EOF
rc=0
out=$(env -u SHELLKIT_DIR -u SHELLKIT_ROOT -u SHELLKIT_LIB -u SHELLKIT_LOADED -u SK_VERSION -u SK_TOOLBOX_LOADED -u TOOLBOX_ROOT \
  SHELLKIT_DIR="$TEST_ROOT/vendor/shellkit" \
  bash -c '
    set -u
    . "'"$FIND"'"
    use_toolbox faketb "'"$tb"'/proj" || exit 3
    [ "${FAKE_API:-}" = "1" ] || exit 4
    declare -F fake_hello >/dev/null || exit 5
    printf "ROOT=%s\n" "$TOOLBOX_ROOT"
    printf "LOADED=%s\n" "$SK_TOOLBOX_LOADED"
  ') || rc=$?
assert_eq "0" "$rc" "use_toolbox sibling hit exit"
assert_contains "$out" "/faketb" "TOOLBOX_ROOT is the borrowed toolbox"
assert_contains "$out" "LOADED=faketb" "SK_TOOLBOX_LOADED records the name"

# CASE: use_toolbox —— embed 布局 vendor/<NAME> 命中
tb=$(tmpdir)
mkdir -p "$tb/proj/vendor/faketb/lib"
cat >"$tb/proj/vendor/faketb/lib/bootstrap.sh" <<'EOF'
FAKE_API=1
EOF
rc=0
out=$(env -u SHELLKIT_DIR -u SHELLKIT_ROOT -u SHELLKIT_LIB -u SHELLKIT_LOADED -u SK_VERSION -u SK_TOOLBOX_LOADED -u TOOLBOX_ROOT \
  SHELLKIT_DIR="$TEST_ROOT/vendor/shellkit" \
  bash -c '
    set -u
    . "'"$FIND"'"
    use_toolbox faketb "'"$tb"'/proj" || exit 3
    [ "${FAKE_API:-}" = "1" ] || exit 4
    printf "ROOT=%s\n" "$TOOLBOX_ROOT"
  ') || rc=$?
assert_eq "0" "$rc" "use_toolbox vendor hit exit"
assert_contains "$out" "/proj/vendor/faketb" "embed vendor layout hit"

# CASE: use_toolbox —— 幂等：二次调用不再 source（加载计数不涨）
tb=$(tmpdir)
mkdir -p "$tb/proj" "$tb/faketb/lib"
cat >"$tb/faketb/lib/bootstrap.sh" <<'EOF'
FAKE_LOADS=$(( ${FAKE_LOADS:-0} + 1 ))
EOF
rc=0
out=$(env -u SHELLKIT_DIR -u SHELLKIT_ROOT -u SHELLKIT_LIB -u SHELLKIT_LOADED -u SK_VERSION -u SK_TOOLBOX_LOADED -u TOOLBOX_ROOT \
  SHELLKIT_DIR="$TEST_ROOT/vendor/shellkit" \
  bash -c '
    set -u
    . "'"$FIND"'"
    use_toolbox faketb "'"$tb"'/proj" || exit 3
    use_toolbox faketb "'"$tb"'/proj" || exit 4
    printf "LOADS=%s\n" "${FAKE_LOADS:-0}"
    printf "ROOT=%s\n" "$TOOLBOX_ROOT"
  ') || rc=$?
assert_eq "0" "$rc" "use_toolbox idempotent exit"
assert_contains "$out" "LOADS=1" "second use_toolbox does not re-source"
assert_contains "$out" "/faketb" "TOOLBOX_ROOT still set on idempotent hit"

# CASE: use_toolbox —— 找不到报 3 / 缺 lib/bootstrap.sh 报 2 / NAME 非法报 2
tb=$(tmpdir)
mkdir -p "$tb/proj" "$tb/emptytb"
rc=0
out=$(env -u SHELLKIT_DIR -u SHELLKIT_ROOT -u SHELLKIT_LIB -u SHELLKIT_LOADED -u SK_VERSION -u SK_TOOLBOX_LOADED -u TOOLBOX_ROOT \
  HOME="$tb/nohome" \
  bash -c '
    set -u
    mkdir -p "$HOME"
    . "'"$FIND"'"
    use_toolbox nosuchtb "'"$tb"'/proj" >/dev/null 2>&1
  ') || rc=$?
assert_eq "3" "$rc" "unknown toolbox exits 3"

rc=0
out=$(env -u SHELLKIT_DIR -u SHELLKIT_ROOT -u SHELLKIT_LIB -u SHELLKIT_LOADED -u SK_VERSION -u SK_TOOLBOX_LOADED -u TOOLBOX_ROOT \
  HOME="$tb/nohome" \
  bash -c '
    set -u
    . "'"$FIND"'"
    use_toolbox emptytb "'"$tb"'/proj" >/dev/null 2>&1
  ') || rc=$?
assert_eq "2" "$rc" "toolbox without lib/bootstrap.sh exits 2"

rc=0
out=$(env -u SHELLKIT_DIR -u SHELLKIT_ROOT -u SHELLKIT_LIB -u SHELLKIT_LOADED -u SK_VERSION -u SK_TOOLBOX_LOADED -u TOOLBOX_ROOT \
  SHELLKIT_DIR="$TEST_ROOT/vendor/shellkit" \
  bash -c '
    set -u
    . "'"$FIND"'"
    use_toolbox "" "'"$tb"'/proj" >/dev/null 2>&1
  ') || rc=$?
assert_eq "2" "$rc" "empty NAME exits 2"

# CASE: use_toolbox —— 借能力不借库：目标自带的 vendor/shellkit 不被引用
# 布局模拟组合复用：调用方走组装根共享 shellkit，借来的目标自带一份「毒丸」shellkit。
tb=$(tmpdir)
mkdir -p "$tb/proj" "$tb/vendor/shellkit/lib" \
  "$tb/nohome/.local/share/faketb/lib" "$tb/nohome/.local/share/faketb/vendor/shellkit/lib"
cp -R "$TEST_ROOT/vendor/shellkit/." "$tb/vendor/shellkit/"
cp "$FIND" "$tb/nohome/.local/share/faketb/lib/find_shellkit.sh"
cat >"$tb/nohome/.local/share/faketb/lib/bootstrap.sh" <<'EOF'
FAKE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
. "$FAKE_ROOT/lib/find_shellkit.sh"
load_shellkit "$FAKE_ROOT" "$FAKE_ROOT" || return 3
FAKE_API=1
EOF
cat >"$tb/nohome/.local/share/faketb/vendor/shellkit/lib/bootstrap.sh" <<'EOF'
POISON_TOUCHED=1
EOF
rc=0
out=$(env -u SHELLKIT_DIR -u SHELLKIT_ROOT -u SHELLKIT_LIB -u SHELLKIT_LOADED -u SK_VERSION -u SK_TOOLBOX_LOADED -u TOOLBOX_ROOT \
  HOME="$tb/nohome" \
  bash -c '
    set -u
    . "'"$FIND"'"
    use_toolbox faketb "'"$tb"'/proj" || exit 3
    [ "${FAKE_API:-}" = "1" ] || exit 4
    [ -z "${POISON_TOUCHED:-}" ] || exit 5
    printf "SHARED=%s\n" "$SHELLKIT_LOADED"
  ') || rc=$?
assert_eq "0" "$rc" "use_toolbox never touches target bundled shellkit"
assert_contains "$out" "/vendor/shellkit" "caller-side shellkit is loaded"
assert_not_contains "$out" "/faketb/vendor" "loaded shellkit is not the target's"

# 对照：不预载 shellkit 直接 source 目标 bootstrap，毒丸会被吃掉（证明毒丸是活的）
rc=0
out=$(env -u SHELLKIT_DIR -u SHELLKIT_ROOT -u SHELLKIT_LIB -u SHELLKIT_LOADED -u SK_VERSION -u SK_TOOLBOX_LOADED -u TOOLBOX_ROOT \
  HOME="$tb/nohome" \
  bash -c '
    set -u
    . "$HOME/.local/share/faketb/lib/bootstrap.sh" || exit 3
    [ "${POISON_TOUCHED:-}" = "1" ] || exit 4
    printf "POISON=live\n"
  ') || rc=$?
assert_eq "0" "$rc" "control: direct source hits bundled shellkit"
assert_eq "POISON=live" "$out" "poison shellkit is reachable without use_toolbox"

# ---- 相对路径输入：SHELLKIT_ROOT 必须是绝对路径（cd 之后仍可读）----

# CASE: load_shellkit 传相对 BASE（.）→ SHELLKIT_ROOT 绝对且 cd 后仍可读
rel="$TEST_TMP_ROOT/rels-$$"
mkdir -p "$rel/proj/vendor/shellkit/lib"
: >"$rel/proj/vendor/shellkit/lib/bootstrap.sh"
echo "9.9.9" >"$rel/proj/vendor/shellkit/VERSION"
rc=0
out=$(env -u SHELLKIT_DIR -u SHELLKIT_ROOT -u SHELLKIT_LIB -u SHELLKIT_LOADED -u SK_VERSION \
  bash -c '
    set -u
    cd "'"$rel"'/proj" || exit 2
    . "'"$FIND"'"
    load_shellkit . >/dev/null 2>&1 || exit 3
    printf "ROOT=%s\n" "$SHELLKIT_ROOT"
    cd /
    [ -r "$SHELLKIT_ROOT/VERSION" ] && echo AFTER-CD-OK || echo AFTER-CD-BROKEN
  ') || rc=$?
assert_eq "0" "$rc" "relative BASE load exits 0"
assert_contains "$out" "ROOT=/" "relative BASE yields absolute SHELLKIT_ROOT"
assert_contains "$out" "AFTER-CD-OK" "relative BASE SHELLKIT_ROOT readable after cd"
assert_not_contains "$out" "AFTER-CD-BROKEN" "relative BASE SHELLKIT_ROOT must not break after cd"

# CASE: SHELLKIT_DIR 传相对路径 → SHELLKIT_ROOT 绝对（cd 后仍可读）
mkdir -p "$rel/kit/lib"
: >"$rel/kit/lib/bootstrap.sh"
echo "8.8.8" >"$rel/kit/VERSION"
rc=0
out=$(env -u SHELLKIT_ROOT -u SHELLKIT_LIB -u SHELLKIT_LOADED -u SK_VERSION \
  SHELLKIT_DIR=./kit \
  bash -c '
    set -u
    cd "'"$rel"'" || exit 2
    . "'"$FIND"'"
    load_shellkit "'"$rel"'/proj" >/dev/null 2>&1 || exit 3
    printf "ROOT=%s\n" "$SHELLKIT_ROOT"
    cd /
    [ -r "$SHELLKIT_ROOT/VERSION" ] && echo AFTER-CD-OK || echo AFTER-CD-BROKEN
  ') || rc=$?
assert_eq "0" "$rc" "relative SHELLKIT_DIR load exits 0"
assert_contains "$out" "ROOT=/" "relative SHELLKIT_DIR yields absolute root"
assert_contains "$out" "AFTER-CD-OK" "relative SHELLKIT_DIR root readable after cd"

# CASE: 相对 HOME_DIR 的 vendor/shellkit（step5 重定位）→ 绝对
mkdir -p "$rel/home/vendor/shellkit/lib"
: >"$rel/home/vendor/shellkit/lib/bootstrap.sh"
echo "7.7.7" >"$rel/home/vendor/shellkit/VERSION"
rc=0
out=$(env -u SHELLKIT_DIR -u SHELLKIT_ROOT -u SHELLKIT_LIB -u SHELLKIT_LOADED -u SK_VERSION \
  bash -c '
    set -u
    cd "'"$rel"'" || exit 2
    . "'"$FIND"'"
    load_shellkit "'"$rel"'/noproj" ./home >/dev/null 2>&1 || exit 3
    printf "ROOT=%s\n" "$SHELLKIT_ROOT"
    cd /
    [ -r "$SHELLKIT_ROOT/VERSION" ] && echo AFTER-CD-OK || echo AFTER-CD-BROKEN
  ') || rc=$?
assert_eq "0" "$rc" "relative HOME_DIR load exits 0"
assert_contains "$out" "ROOT=/" "relative HOME_DIR yields absolute root"
assert_contains "$out" "AFTER-CD-OK" "relative HOME_DIR root readable after cd"
