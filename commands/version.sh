#!/usr/bin/env bash
#
# version 子命令：打印工具箱与依赖库版本。stdout 只有版本数据。

cmd_version() {
  local __lib="" __tpl=""
  cli_opt_init
  cli_opts "$@" || return $?

  __lib=$(tr -d '[:space:]' <"$APP_ROOT/vendor/shellkit/VERSION" 2>/dev/null || echo "none")
  __tpl=$(sed -n 's/^template_version=//p' "$APP_ROOT/.shellkit-manifest" 2>/dev/null | tr -d '[:space:]')

  printf 'k8stoolbox %s\n' "$(tr -d '[:space:]' <"$APP_ROOT/VERSION" 2>/dev/null || echo "dev")"
  printf 'shellkit %s\n' "$__lib"
  if [ -n "$__tpl" ]; then
    printf 'template %s\n' "$__tpl"
  fi
  printf 'bash %s\n' "${BASH_VERSION:-unknown}"
  return 0
}

k8tb_cmd version "打印版本" "version" \
  --group "收集与工具" --risk low
