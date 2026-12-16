#!/usr/bin/env bash
#
# embed 子命令 —— 把 K8sToolbox 作为基础库嵌进别的工程。
#
# 嵌进去之后，对方只要一行 source 就能用上全部基础能力：
#
#     . vendor/k8stoolbox/lib/bootstrap.sh
#     k8s_need_kubectl || exit $?
#     k8s_kubectl get nodes
#
# 拷过去的东西：lib/（bootstrap + find_shellkit + k8s + registry）+ VERSION + API.md。
# shellkit 落共享槽 DEST/vendor/shellkit（嵌 N 个 toolbox 也只留一份，查找链
# 从 DEST/vendor/<toolbox> 天然命中）；没有自带也能嵌 —— 查找链会从组装根 /
# SHELLKIT_DIR / 系统安装找到共用的 shellkit。
# 不拷 commands/、tests/、ext/ —— 那是「应用」层，对方自己长。

cmd_embed() {
  local __to="" __force="" __action=""
  cli_opt_init
  cli_opt __to --to -t 1
  cli_opt __force --force -f
  cli_opts "$@" || return $?

  __action=${SK_OPTS_LEFT[0]:-to}

  case "$__action" in
    to)
      if [ -z "$__to" ]; then
        __to=${SK_OPTS_LEFT[1]:-}
      fi
      embed_to "$__to" "$__force" || return $?
      ;;
    api | doc)
      embed_api_doc || return $?
      ;;
    *)
      log_error "未知动作: ${__action}（可用: to <DIR> | api）"
      return "$SK_USAGE"
      ;;
  esac
  return 0
}

# embed_to DEST [FORCE] —— 落盘到 DEST/vendor/k8stoolbox
embed_to() {
  local __dest=${1:-} __force=${2:-} __target="" __src="" __f="" __shared=""
  if [ -z "$__dest" ]; then
    log_error "用法: k8stoolbox embed to <目标工程目录>"
    return "$SK_USAGE"
  fi
  if [ ! -d "$__dest" ]; then
    log_error "目标不是目录: $__dest"
    return "$SK_PRECOND"
  fi

  # 路径占用检查：同名普通文件/符号链接不能交给 mkdir，给明确报错
  if [ -e "$__dest/vendor" ] && [ ! -d "$__dest/vendor" ]; then
    log_error "vendor 路径已存在且不是目录: ${__dest}/vendor"
    return "$SK_PRECOND"
  fi
  __target="$__dest/vendor/k8stoolbox"
  if [ -e "$__target" ] && [ ! -d "$__target" ]; then
    log_error "目标路径已存在且不是目录: ${__target}"
    return "$SK_PRECOND"
  fi
  if [ -d "$__target" ] && [ -z "$__force" ]; then
    log_error "目标已存在: ${__target}（加 --force 覆盖）"
    return "$SK_PRECOND"
  fi

  fs_ensure_dir "$__target" 755 || return "$SK_ERR"

  # 1. 基础层源码
  fs_ensure_dir "$__target/lib" 755 || return "$SK_ERR"
  for __f in bootstrap.sh find_shellkit.sh k8s.sh registry.sh; do
    __src="$K8TB_HOME/lib/$__f"
    if [ ! -f "$__src" ]; then
      log_error "缺源文件: $__src"
      return "$SK_PRECOND"
    fi
    fs_atomic_copy "$__src" "$__target/lib/$__f" || return "$SK_ERR"
    log_debug "copied lib/$__f"
  done

  # 2. shellkit 依赖 —— 落共享槽 DEST/vendor/shellkit：嵌 N 个 toolbox 也只留一份，
  #    DEST/vendor/<toolbox> 靠查找链（../vendor/shellkit）天然命中。
  #    已有就跳过（--force 刷新）；老布局「target 自带 vendor」的残留顺手清掉。
  if [ -d "$__target/vendor" ]; then
    run --no-die rm -rf "$__target/vendor" || true
  fi
  __shared="$__dest/vendor/shellkit"
  if [ -e "$__shared" ] && [ ! -d "$__shared" ]; then
    log_error "共享槽路径已存在且不是目录: ${__shared}"
    return "$SK_PRECOND"
  fi
  if [ -d "$__shared" ] && [ -z "$__force" ]; then
    log_info "共享槽已有 shellkit，跳过: ${__shared}（--force 可刷新）"
  elif [ -d "$K8TB_HOME/vendor/shellkit" ]; then
    if [ -d "$__shared" ]; then
      run --no-die rm -rf "$__shared" || true
    fi
    fs_ensure_dir "$__dest/vendor" 755 || return "$SK_ERR"
    run --no-die cp -R "$K8TB_HOME/vendor/shellkit" "$__shared" || return "$SK_ERR"
    log_ok "shellkit 已落共享槽: $__shared"
  else
    log_warn "本工程未自带 vendor/shellkit，嵌出的副本靠查找链用共享 shellkit"
  fi

  # 3. 版本与 API 文档
  if [ -f "$K8TB_HOME/VERSION" ]; then
    fs_atomic_copy "$K8TB_HOME/VERSION" "$__target/VERSION" || true
  fi
  embed_api_doc >"$__target/API.md" 2>/dev/null || true

  # 4. 一行接入示例
  fs_atomic_write "$__target/README.embed.md" "K8sToolbox 基础库（API v${K8TB_API_VERSION}）

接入一行：

    . \"\$(dirname \"\$0\")/vendor/k8stoolbox/lib/bootstrap.sh\"

之后可用 k8s_* / k8tb_* 与 shellkit 的 log_* conf_* fs_* run …
完整 API 见 API.md；交互/命令层没拷过来，只装能力。
shellkit 在 ../shellkit 共享槽（vendor/shellkit）：多个 toolbox 嵌进来只留一份。
要借别的 toolbox 的能力（如 lin_*），用 use_toolbox（见 API.md「组合复用」）。

升级：在有网机器上更新 K8sToolbox 后重新执行
    k8stoolbox embed to <你的工程> --force
（--force 连共享槽的 shellkit 一起刷新）
" 644 || true

  log_ok "已嵌入: $__target"
  printf '%s\n' "$__target"
  printf '%s\n' "接入: . \"\$PWD/vendor/k8stoolbox/lib/bootstrap.sh\"" >&2
  return 0
}

# embed_api_doc —— 把公开 API 打出来（供 API.md 与 `embed api` 用）
embed_api_doc() {
  cat <<EOF
# K8sToolbox 公开 API

API 版本: ${K8TB_API_VERSION}
入口: \`lib/bootstrap.sh\`（只 source 这一个文件）

    . /path/to/k8stoolbox/lib/bootstrap.sh

## 组合复用（借别的 toolbox 的能力）

    use_toolbox <NAME> [BASE_DIR]   # source 它的 lib/bootstrap.sh，API 即可用

解析: ../<NAME> → vendor/<NAME> → ~/.local/share/<NAME> → /usr/local/share/<NAME>。
shellkit 只用调用方已加载的那一份，目标自带的 vendor/shellkit 不会被引用。

## 稳定性约定

- \`k8s_*\` / \`k8tb_*\` 公开函数名与退出码语义视为稳定，破坏性改动会升 API_VERSION。
- \`log_*\` \`conf_*\` \`fs_*\` \`run\` \`retry\` \`lock_*\` \`ask_*\` 来自 shellkit，按 shellkit 的兼容性政策走。
- 带 \`_\` 前缀的（\`_k8tb_*\` \`_sk_*\`）是内部实现，不承诺兼容。

## 命令注册（扩展用）

| 函数 | 说明 | 退出码 |
|---|---|---|
| \`k8tb_cmd NAME DESC [USAGE] [--group G] [--requires T1,T2] [--risk R] [--handler FN]\` | 注册命令（进 CLI 分发表 + 元数据表） | 0 / 2 |
| \`k8tb_cmd_get NAME FIELD\` | 读元数据：name/desc/usage/group/requires/risk/handler/origin | 0 / 2 / 3 |
| \`k8tb_cmd_list [GROUP]\` | 列命令名 | 0 |
| \`k8tb_group_list\` | 按显示顺序列分组 | 0 |
| \`k8tb_group_has GROUP\` | 分组下有没有命令 | 0 / 1 |
| \`k8tb_cmd_ready NAME\` | 依赖工具齐不齐 | 0 / 2 / 3 |

## K8s 领域

| 函数 | 说明 |
|---|---|
| \`k8s_kubectl ARGS...\` | 带 context/kubeconfig 的 kubectl |
| \`k8s_conf KEY [DEFAULT]\` | 取配置并 trim（显式 > 环境 > config > 默认） |
| \`k8s_context_args OUTVAR\` | kubectl 全局参数串 |
| \`k8s_ns_flag OUTVAR\` | \`-n NS\` 参数串（未配置则空） |
| \`k8s_need_tools TOOL...\` | 缺工具返回 3 |
| \`k8s_need_kubectl\` | 同上，只要 kubectl |
| \`k8s_cluster_reachable\` | apiserver 可达性 |
| \`k8s_ts\` | 时间戳（备份目录名用） |
| \`k8s_backup_root OUTVAR\` | 备份根目录 |
| \`k8s_collect_root OUTVAR\` | 收集产物根目录 |
| \`k8s_new_backup_dir OUTVAR [TAG]\` | 新建备份目录并回填路径 |
| \`k8s_check_begin TITLE\` | 开一轮巡检记账 |
| \`k8s_check_ok/_warn/_fail/_skip TEXT\` | 记一条并打印到 stdout |
| \`k8s_check_end\` | 打印汇总；有 FAIL 返回 1 |
| \`k8s_check_summary_json\` | 单行 JSON 汇总 |
| \`k8s_json_escape STR\` | JSON 字符串转义 |
| \`k8s_count_lines\` | stdin 行数 |
| \`k8s_have_line TEXT\` | stdin 里有没有这行 |
| \`k8s_is_number V\` | 十进制数字判断 |
| \`k8s_tool_version CMD\` | 工具版本号（各家参数不一致，逐个试） |
| \`k8s_human_size BYTES\` | 人类可读大小 |
| \`k8s_percent_used MOUNT\` | 磁盘已用百分比 |

## 退出码（全工具箱统一）

| 码 | 宏 | 含义 |
|---|---|---|
| 0 | \`SK_OK\` | 成功 |
| 1 | \`SK_ERR\` | 一般错误（巡检命令：有 FAIL） |
| 2 | \`SK_USAGE\` | 用法错 |
| 3 | \`SK_PRECOND\` | 前置不满足（缺工具/不可达/目录不存在） |
| 4 | \`SK_NET\` | 网络失败 |
| 5 | \`SK_VERIFY\` | 校验失败 |

## 环境变量

| 变量 | 作用 |
|---|---|
| \`K8TB_HOME\` | 工具箱根目录（嵌入时由装配方设置） |
| \`K8TB_EXT_DIR\` | 额外的扩展目录 |
| \`K8TB_API_VERSION\` | 公开 API 版本（只读） |
| \`APP_CONF\` | 配置文件路径（默认 \$K8TB_HOME/config） |
EOF
  return 0
}

k8tb_cmd embed "嵌出基础库到别的工程（to DIR | api）" "embed [to <DIR>|api] [--force]" \
  --group "扩展与基础" --risk low

help_embed() {
  cat <<'EOF'
k8stoolbox embed — 嵌出基础库到别的工程

用法:
  k8stoolbox embed <动作> [选项]

动作:
  to DIR      拷贝基础层到 DIR/vendor/k8stoolbox/（shellkit 落 DIR/vendor/shellkit 共享槽）
  api         打印公开 API 文档

选项:
  -t, --to DIR            目标工程目录
  -f, --force             覆盖已存在的

示例:
  k8stoolbox embed to /path/to/your-project
  k8stoolbox embed api > API.md

对方接入一行:
  . vendor/k8stoolbox/lib/bootstrap.sh

退出码: 0=成功  3=目标已存在（需 --force）
EOF
}
