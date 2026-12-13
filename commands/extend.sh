#!/usr/bin/env bash
#
# extend 子命令 —— 扩展管理。
# 动作：list | path | new | doc
#
# 扩展就是「放进扩展目录的一个 .sh」：
#   - 会被自动 source，用 k8tb_cmd 注册命令，就出现在帮助、补全、交互菜单里
#   - 能用基础层全部 API（k8s_* / k8tb_* / shellkit 的 log_* conf_* fs_* …）
#   - 与内置命令同权，不是二等公民
#
# 扩展查找顺序：
#   1. $K8TB_HOME/ext/*.sh            工程自带
#   2. $K8TB_EXT_DIR/*.sh             环境变量指定
#   3. $HOME/.k8stoolbox/ext/*.sh     用户级

cmd_extend() {
  local __action=""
  cli_opt_init
  cli_opts "$@" || return $?

  __action=${SK_OPTS_LEFT[0]:-list}

  case "$__action" in
    list) extend_list || return $? ;;
    path) extend_path || return $? ;;
    new) extend_new "${SK_OPTS_LEFT[1]:-}" || return $? ;;
    doc) extend_doc || return $? ;;
    *)
      log_error "未知动作: ${__action}（可用: list|path|new|doc）"
      return "$SK_USAGE"
      ;;
  esac
  return 0
}

# extend_list —— 列出扩展与由扩展提供的命令
extend_list() {
  local __i=0 __n=0 __ext=0
  printf '%s\n' "# 扩展来源"
  printf '%-10s %s\n' "ORIGIN" "COMMAND"
  while [ "$__i" -lt "${#K8TB_REG_NAME[@]}" ]; do
    case "${K8TB_REG_ORIGIN[$__i]}" in
      ext:*)
        __ext=$((__ext + 1))
        printf '%-10s %s\n' "${K8TB_REG_ORIGIN[$__i]}" "${K8TB_REG_NAME[$__i]}"
        ;;
    esac
    __n=$((__n + 1))
    __i=$((__i + 1))
  done
  printf 'total=%s commands, %s from extensions\n' "$__n" "$__ext"

  printf '\n%s\n' "# 扩展目录"
  extend_path
  return 0
}

# extend_path —— 打印扩展查找路径（存在的标 EXISTS）
extend_path() {
  local __d=""
  for __d in "$K8TB_HOME/ext" "${K8TB_EXT_DIR:-}" "${HOME}/.k8stoolbox/ext"; do
    [ -z "$__d" ] && continue
    if [ -d "$__d" ]; then
      printf 'EXISTS  %s\n' "$__d"
    else
      printf 'MISSING %s\n' "$__d"
    fi
  done
  return 0
}

# extend_new NAME —— 生成一个扩展骨架
extend_new() {
  local __name=${1:-} __dir="" __file=""
  if [ -z "$__name" ]; then
    log_error "用法: k8stoolbox extend new <name>"
    return "$SK_USAGE"
  fi
  case "$__name" in
    *[!A-Za-z0-9_-]* | '' | [0-9]*)
      log_error "扩展名只能是字母/数字/短横/下划线，且不能以数字开头: $__name"
      return "$SK_USAGE"
      ;;
  esac

  __dir="${K8TB_EXT_DIR:-$HOME/.k8stoolbox/ext}"
  __file="$__dir/$__name.sh"
  if [ -e "$__file" ]; then
    log_error "已存在: $__file"
    return "$SK_PRECOND"
  fi

  fs_ensure_dir "$__dir" 700 || return "$SK_ERR"
  fs_atomic_write "$__file" "$(extend_template "$__name")" 644 || return "$SK_ERR"
  log_ok "已生成扩展骨架: $__file"
  printf '%s\n' "$__file"
  printf '%s\n' "下一步：编辑它，然后运行 k8stoolbox extend list 确认已加载" >&2
  return 0
}

# extend_template NAME —— 扩展骨架内容
extend_template() {
  local __name=${1:-ext} __fn=""
  __fn=$(printf '%s' "$__name" | tr '-' '_')
  cat <<EOF
#!/usr/bin/env bash
#
# K8sToolbox 扩展: $__name
# 放进扩展目录即自动加载（见 k8stoolbox extend path）。
#
# 可用的基础层 API（挑常用的）：
#   k8tb_cmd NAME DESC [USAGE] [--group G] [--requires T1,T2] [--risk low|medium|high]
#   k8s_kubectl ...        带 context/kubeconfig 的 kubectl
#   k8s_conf KEY DEFAULT   取配置（显式 > 环境 > config 文件 > 默认）
#   k8s_check_begin/_ok/_warn/_fail/_skip/_end   巡检记账
#   log_info/log_ok/log_warn/log_error            日志（走 stderr）
#   run / run --no-die     跑命令（失败即停 / 只返回码）
#   fs_ensure_dir / fs_atomic_write                目录与原子写
#
# 约定：stdout 只给数据；出参用 printf -v；Bash 3.2 兼容。

cmd_${__fn}() {
  local __who=""
  cli_opt_init
  cli_opt __who --who -w 1
  cli_opts "\$@" || return \$?

  app_conf_load || return \$?
  if [ -z "\$__who" ]; then
    __who=\$(k8s_conf USER_NAME "world")
  fi

  # 这里写你的逻辑。示例：只打印一行数据
  printf 'hello %s from ${__name}\\n' "\$__who"
  return "\$SK_OK"
}

# 注册：名字、描述、用法、元数据。写在文件末尾。
k8tb_cmd ${__name} "${__name} 扩展示例" "${__name} [--who NAME]" \\
  --group "其它" --requires "" --risk low
EOF
}

# extend_doc —— 打印扩展开发要点
extend_doc() {
  cat <<'EOF'
## 扩展开发要点

放一个 .sh 进扩展目录即可，自动被加载：

    $K8TB_HOME/ext/            工程自带
    $K8TB_EXT_DIR/             环境变量指定
    $HOME/.k8stoolbox/ext/     用户级

骨架用 `k8stoolbox extend new <name>` 生成。

### 注册命令

    cmd_mycmd() { ...; return "$SK_OK"; }
    k8tb_cmd mycmd "描述" "mycmd [--foo]" \
      --group "其它" --requires "kubectl" --risk low

字段：
  --group      菜单分组（新名字自动进分组顺序末尾）
  --requires   逗号分隔的依赖工具，缺了 doctor/交互会提示
  --risk       low|medium|high；high 在交互里默认拒绝确认
  --handler    处理函数名，默认 cmd_<name>（短横转下划线）

### 能用的 API

基础层（source lib/bootstrap.sh 即得）：
  k8tb_cmd / k8tb_cmd_get / k8tb_cmd_list / k8tb_group_list / k8tb_cmd_ready
  k8s_kubectl / k8s_conf / k8s_check_* / k8s_backup_root / k8s_collect_root
  k8s_need_tools / k8s_cluster_reachable / k8s_ts / k8s_json_escape

shellkit（已随工程带上）：
  log_info/log_ok/log_warn/log_error/log_debug
  die/fail/require_cmd/require_file
  conf_init/conf_get/conf_get_any/conf_set
  fs_ensure_dir/fs_atomic_write/fs_atomic_copy/fs_backup
  run/run --no-die/run_timeout/retry/lock_acquire
  ask/ask_yn/ask_choice/confirm

### 硬约定（违反会在别处炸）

  1. stdout 只给数据，日志一律 log_*
  2. 出参用 printf -v，别用保留名（__out __v __n __var ...）
  3. Bash 3.2：禁 declare -A / local -n / mapfile / ${v^^} / [[ -v ]]
  4. $var 后面紧跟中文全角字符时必须写 ${var}
  5. 空数组遍历写 ${arr[@]+"${arr[@]}"}

### 交付前

    bash -n 你的扩展.sh
    shellcheck -S warning -x 你的扩展.sh
    k8stoolbox extend list     # 确认已加载
EOF
  return 0
}

k8tb_cmd extend "扩展管理（list/path/new/doc）" "extend [list|path|new|doc]" \
  --group "扩展与基础" --risk low

help_extend() {
  cat <<'EOF'
k8stoolbox extend — 扩展管理

用法:
  k8stoolbox extend <动作> [参数]

动作:
  list        列出已加载的扩展与来源
  path        显示扩展查找路径
  new NAME    生成扩展骨架（默认 ~/.k8stoolbox/ext/NAME.sh）
  doc         扩展开发要点

示例:
  k8stoolbox extend new mytool
  k8stoolbox extend list
  k8stoolbox extend doc

扩展查找顺序:
  $K8TB_HOME/ext → $K8TB_EXT_DIR → ~/.k8stoolbox/ext

退出码: 0=成功  2=名字非法  3=已存在
EOF
}
