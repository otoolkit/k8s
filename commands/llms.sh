#!/usr/bin/env bash
#
# llms 子命令：打印 AI 参考文档（docs/llms.txt）。
# 离线环境里 AI 拿不到网页，这条命令就是本地的 llms.txt 入口。

cmd_llms() {
  local __f="$APP_ROOT/docs/llms.txt"
  cli_opt_init
  cli_opts "$@" || return $?
  if [ ! -f "$__f" ]; then
    log_error "llms.txt 不存在: $__f"
    return "$SK_PRECOND"
  fi
  cat "$__f"
  return 0
}

cli_cmd llms "打印 AI 参考文档（同 docs/llms.txt）" "llms"
