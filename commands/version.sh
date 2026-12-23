#!/usr/bin/env bash
#
# version 子命令：打印工具箱与依赖库版本。stdout 只有版本数据。

cmd_version() {
  local __lib="" __tpl="" __json="" __ver=""
  cli_opt_init
  cli_opt __json --json -j
  cli_opts "$@" || return $?

  __lib=$(tr -d '[:space:]' <"${SHELLKIT_ROOT:-$APP_ROOT/vendor/shellkit}/VERSION" 2>/dev/null || echo "none")
  __tpl=$(sed -n 's/^template_version=//p' "$APP_ROOT/.shellkit-manifest" 2>/dev/null | tr -d '[:space:]')
  __ver=$(tr -d '[:space:]' <"$APP_ROOT/VERSION" 2>/dev/null || echo "dev")

  if [ -n "$__json" ]; then
    printf '{"k8stoolbox":"%s","shellkit":"%s","template":"%s","bash":"%s","api_version":%s}\n' \
      "$__ver" "$__lib" "${__tpl:-none}" "${BASH_VERSION:-unknown}" "${K8TB_API_VERSION:-0}"
    return 0
  fi

  printf 'k8stoolbox %s\n' "$__ver"
  printf 'shellkit %s\n' "$__lib"
  if [ -n "$__tpl" ]; then
    printf 'template %s\n' "$__tpl"
  fi
  printf 'bash %s\n' "${BASH_VERSION:-unknown}"
  return 0
}

k8tb_cmd version "打印版本" "version" \
  --group "收集与工具" --risk low

help_version() {
  cat <<'EOF'
k8stoolbox version — 打印版本信息

用法:
  k8stoolbox version

输出:
  k8stoolbox <版本>
  shellkit <版本>
  template <版本>
  bash <版本>
退出码: 0 成功
EOF
}

help_version_json() { :; }  # placeholder

# 在 cmd_version 里加 --json
