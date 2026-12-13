#!/usr/bin/env bash
# Bash 3.2 陷阱守卫：这些模式一旦出现，脚本会在某个不起眼的地方错，
# 而且错得不像脚本的问题。宁可测试红，也不要线上炸。
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

SRC_DIR="$TEST_ROOT"

# 收集我们自己的源码（不查 vendor，那是别人的镜像）
collect_sources() {
  find "$SRC_DIR/lib" "$SRC_DIR/commands" "$SRC_DIR/ext" "$SRC_DIR/bin" \
    -name '*.sh' -type f 2>/dev/null
  printf '%s\n' "$SRC_DIR/bin/k8stoolbox"
}

# shellkit 保留出参名：这些名字被当作「出参变量名」传进去时，
# printf -v 会写回库自己的局部变量，调用方静默失效。
RESERVED='__ans|__answer|__arg|__buf|__choices|__confirm_ans|__count|__default|__hint|__i|__idx|__long|__msg|__n|__opt|__opt_var|__out|__parsed|__prompt|__rc|__s|__short|__start|__timeout|__tries|__v|__val|__var'

# CASE: $var 后面紧跟非 ASCII 必须写成 ${var}
#   Bash 3.2 会把多字节字符拼进变量名（如 $__kadm）→ unbound variable）
out=$(collect_sources | while IFS= read -r f; do
  [ -f "$f" ] || continue
  perl -ne 'print "'"$f"':$.: $_" if /(?<![\{\$])\$[A-Za-z_][A-Za-z0-9_]*[^\x00-\x7f]/' "$f"
done)
assert_eq "" "$out" "no bare \$var immediately before non-ASCII (use \${var})"

# CASE: 保留出参名不能出现在出参位置
#   cli_opt VAR ... / str_trim VAR / ask VAR / ask_yn VAR / ask_choice VAR
out=$(collect_sources | while IFS= read -r f; do
  [ -f "$f" ] || continue
  grep -nE "(cli_opt|str_trim|ask|ask_yn|ask_choice) (${RESERVED})\b" "$f" 2>/dev/null || true
done)
assert_eq "" "$out" "no shellkit reserved names in out-param positions"

# CASE: 禁用 Bash 4+ 语法（macOS 自带 bash 是 3.2）
#   跳过注释与说明行（文档里本来就要写「禁用 xxx」）
out=$(collect_sources | while IFS= read -r f; do
  [ -f "$f" ] || continue
  grep -nE 'declare -A|local -n |mapfile |readarray |\[\[ -v |\$\{[A-Za-z_][A-Za-z0-9_]*\^\^\}|\$\{[A-Za-z_][A-Za-z0-9_]*,,\}' "$f" 2>/dev/null \
    | grep -vE ':[0-9]+:\s*#' \
    | grep -vE '禁|不要|forbid|banned|no bash' || true
done)
assert_eq "" "$out" "no bash4-only syntax (declare -A / local -n / mapfile / ^^ / [[ -v ]])"

# CASE: cli_opt 不能把 TAKES_ARG 传到 SHORT 位
#   cli_opt VAR LONG 1  →  1 被当成短选项，注册当场失败
out=$(grep -nE 'cli_opt [A-Za-z_]+ --[A-Za-z-]+ 1$' "$SRC_DIR"/commands/*.sh 2>/dev/null || true)
assert_eq "" "$out" "cli_opt with TAKES_ARG must have an explicit (possibly empty) short slot"

# CASE: printf 不能以 - 开头（会被当成选项，如 ----- 汇总行）
out=$(collect_sources | while IFS= read -r f; do
  [ -f "$f" ] || continue
  grep -nE "printf '" "$f" 2>/dev/null | grep -E "printf '-" || true
done)
assert_eq "" "$out" "printf format must not start with a dash (use printf '%s' \"...\")"
