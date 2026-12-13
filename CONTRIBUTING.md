# 贡献指南

感谢你对 K8sToolbox 的关注！本项目遵循 shellkit 的约定，贡献前请先读 [AGENTS.md](AGENTS.md)。

## 开发环境

```bash
git clone https://github.com/yi-nology/k8stoolbox.git
cd k8stoolbox
make test      # 必须绿
make lint      # shellcheck
```

需要：Bash 3.2+、shellcheck（可选）。不需要先装 shellkit——`vendor/shellkit` 随工程走。

## 加一个子命令

1. 复制 `commands/backup.sh` 改名，改 `cmd_<name>` 函数
2. 写 `help_<name>()` 函数（`--help` 用）
3. 末尾用 `k8tb_cmd` 注册（带元数据）
4. 加测试到 `tests/test_commands.sh`
5. `make test && make lint`

```bash
# 最小骨架
cmd_mycommand() {
  cli_opt_init
  cli_opts "$@" || return $?
  app_conf_load || return $?
  printf 'hello\n'
  return "$SK_OK"
}

k8tb_cmd mycommand "描述" "mycommand [选项]" \
  --group "其它" --requires "kubectl" --risk low

help_mycommand() {
  cat <<'EOF'
k8stoolbox mycommand — 一句话说明
...
EOF
}
```

## 加一个扩展

放一个 `.sh` 进 `ext/` 目录即可，用 `k8tb_cmd` 注册。示例见 `ext/example-hello.sh`。

## 硬约定（违反会被测试拦下）

1. **stdout 只给数据**，日志一律 `log_*`（stderr）
2. **出参用 `printf -v`**，别用保留名（`__out` `__v` `__n` …）
3. **Bash 3.2 兼容**：禁 `declare -A` `local -n` `mapfile` `${v^^}` `[[ -v ]]`
4. **`$var` 后跟中文全角字符必须写 `${var}`**
5. **`cli_opt VAR LONG 1` 是错的**——写 `cli_opt VAR LONG "" 1`
6. **破坏性操作默认演练**，加 `--apply` 才执行
7. **退出码按语义**：0 成功 / 1 有故障 / 2 用法错 / 3 前置不满足 / 5 校验失败

## 提交前自检

```bash
bash -n 改过的脚本
shellcheck -S warning -x 改过的脚本
make test        # 退出码 0 + 无 FAIL 行
make lint
```

三条判据同时成立才算过：**退出码 0**、**没有 FAIL 行**、**你自己看过输出**。

## 提 PR

- 一个 PR 一件事，别混
- 描述里写清楚动机和验证方式
- CI 会跑 macOS + Ubuntu 双矩阵，全绿才能合
- 破坏性改动（改名/删函数/改退出码语义）需要升 `K8TB_API_VERSION` 并在 `CHANGELOG.md` 记录

## 报 Bug

用 [GitHub Issues](https://github.com/yi-nology/k8stoolbox/issues)，附上：

```bash
k8stoolbox doctor --json    # 环境信息
k8stoolbox version --json   # 版本信息
```

以及复现步骤和期望/实际行为。
