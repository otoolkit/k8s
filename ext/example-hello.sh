#!/usr/bin/env bash
#
# 示例扩展：注册一条 `hello` 命令。
# 放进 ext/ 即自动加载 —— 这个文件就是最小可用模板。

cmd_hello() {
  local __who=""
  cli_opt_init
  cli_opt __who --who -w 1
  cli_opts "$@" || return $?

  app_conf_load || return $?
  if [ -z "$__who" ]; then
    __who=$(k8s_conf USER_NAME "world")
  fi

  # stdout 只给数据，日志走 stderr
  printf 'hello %s (api v%s)\n' "$__who" "$K8TB_API_VERSION"
  return "$SK_OK"
}

k8tb_cmd hello "示例扩展：打个招呼" "hello [--who NAME]" \
  --group "其它" --risk low
