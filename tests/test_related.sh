#!/usr/bin/env bash
# related 命令测试：验证人类输出与 JSON 契约（离线）。
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

ENTRY="$TEST_ROOT/bin/k8stoolbox"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/otoolkit-related.XXXXXX")
trap 'rm -rf "$WORK"' EXIT HUP INT TERM
export HOME="$WORK/home"
mkdir -p "$HOME"

out=$("$ENTRY" related 2>/dev/null)
assert_contains "$out" "相关工具箱" "related human output"

out=$("$ENTRY" related --json 2>/dev/null)
assert_contains "$out" '"toolbox":"k8stoolbox"' "related json toolbox"
assert_contains "$out" '"related":[' "related json array"
assert_contains "$out" '"cli":"etcdtoolbox"' "related json contains expected cli"
