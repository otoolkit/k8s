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
  # 长文档分页（仅终端生效；脚本/管道直通，见 app_pager）
  cat "$__f" | app_pager
  return 0
}

# 必须走 k8tb_cmd 而不是裸 cli_cmd（issue#13）：裸 cli_cmd 只进 CLI 清单，
# 不进 K8TB_REG_* 菜单注册表 ⇒ banner/菜单少数 1、分组没有入口、
# c) 直接输入 llms 派发 rc=3。k8tb_cmd 内部会再调 cli_cmd，CLI 行为不变。
k8tb_cmd llms "打印 AI 参考文档（同 docs/llms.txt）" "llms" \
  --group "收集与工具" --risk low
