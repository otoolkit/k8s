#!/usr/bin/env bash
#
# api 子命令 —— 打印公开 API（给写扩展/嵌入的人）。
# 就是 embed api 的别名，好找。

cmd_api() {
  cli_opt_init
  cli_opts "$@" || return $?
  embed_api_doc
  return 0
}

k8tb_cmd api "打印公开 API 文档" "api" \
  --group "扩展与基础" --risk low

help_api() {
  cat <<'EOF'
k8stoolbox api — 打印公开 API 文档

用法:
  k8stoolbox api

输出:
  K8sToolbox 公开 API 完整清单，含:
  - 命令注册（k8tb_cmd 等）
  - K8s 领域（k8s_kubectl / k8s_conf / k8s_check_* 等）
  - 退出码语义
  - 环境变量

等价于: k8stoolbox embed api
EOF
}
