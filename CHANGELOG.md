# Changelog

本项目遵循 [Semantic Versioning](https://semver.org/lang/zh-CN/)。

## [0.1.8] - 2026-12-28

### Fixed
- **GNU `stat -f` 兼容**：`backup status`、`backup diff`、`restore preflight` 不再受 GNU coreutils `stat -f` 输出污染影响。
- **`backup preflight`**：修复缺少 return 导致误建 `preflight-*` 目录与 `mkdir ''` 的问题。
- **恢复演练**：`restore resources/etcd` 演练模式不再被确认弹窗拦截，并正常展示演练计划。
- **测试**：修复 `test_regressions` 在 kubectl 与 coreutils 同目录时的误判，新增 `test_backup_stat.sh`。

## [0.1.7] - 2026-12-15

### Fixed
- **文档**：CHANGELOG 0.1.5 的 shellkit 上报措辞对齐实现——`doctor` 报实际用的那份
  shellkit（带路径），`version` 报其版本号（两者都读 `SHELLKIT_ROOT`，不写死 vendor）。

## [0.1.6] - 2026-12-15

### Added
- **组合复用 `use_toolbox NAME [BASE]`**（`lib/find_shellkit.sh`，四个 toolbox
  通用）：借同族其它 toolbox 的公开 API，如 `use_toolbox linuxtoolbox "$PWD"`
  拿到 `lin_*`。只 source 目标的 `lib/bootstrap.sh`（基础层）；shellkit 一律用
  调用方已加载的那一份 —— 加载守卫保证目标自带的 `vendor/shellkit` 不会被引用。
  解析链 `../<NAME>` → `vendor/<NAME>` → `~/.local/share/<NAME>` →
  `/usr/local/share/<NAME>`；幂等（`SK_TOOLBOX_LOADED`），出参 `TOOLBOX_ROOT`。
  退出码 0 成功（含已借过）/ 2 借不到 / 3 找不到。
- README 新增「组合复用」章节，AGENTS / llms.txt 同步提及。

### Changed
- **`embed` 的 shellkit 改落共享槽 `DEST/vendor/shellkit`**：嵌 N 个 toolbox
  也只留一份（原来每个 `vendor/<toolbox>/vendor/shellkit` 各一份），
  `DEST/vendor/<toolbox>` 靠查找链天然命中。已有就跳过，`--force` 连共享槽
  一起刷新；老布局的自带 vendor 残留顺手清掉。

## [0.1.5] - 2026-12-14

### Added
- **shellkit 可剥离 + 组装共用一份库**：多个工具箱可组装进同一个新工程，
  只留一份 shellkit。`lib/find_shellkit.sh` 查找链（先命中先用）：
  `$SHELLKIT_DIR` → `../vendor/shellkit`（组装根共享副本）→ `../shellkit`
  （同级检出）→ `vendor/shellkit`（自带）→ `$PROJECT_HOME/vendor/shellkit`
  → `~/.local/share/shellkit` → `/usr/local/share/shellkit`。
  独立发布没有同级/上级候选时仍用自带 vendor，离线克隆即用不变。
  出参 `SHELLKIT_ROOT` / `SHELLKIT_LIB` / `SHELLKIT_LOADED`。
- **加载守卫**：`load_shellkit` 进程内只 source 一次 shellkit。
  同一 bash 里 source 多个工程的 bootstrap 不会再重置 `SK_CLI_NAMES` 等全局，
  先注册的子命令不会被冲掉。
- `doctor` 报**实际用的那份** shellkit（带路径），`version` 报其版本号——都读
  `SHELLKIT_ROOT`，不再写死 vendor。

### Fixed
- **`embed` 漏拷 `find_shellkit.sh`**：嵌出的库直接挂（缺文件）。
- `version` 的 vendor 兜底路径写成 `/vendor/shellkit`（少了 `APP_ROOT`）。

### Changed
- `embed` 不再强制自带 `vendor/shellkit`：有就镜像一份，没有也能嵌出，
  对方靠查找链用共享 shellkit。

## [0.1.4] - 2026-12-14

### Added
- **备份恢复链路补全**：`restore full`、`restore preflight`、`deploy from-backup`
  ——恢复前可预检、可从备份直接拉起部署。
- **长输出分页**：`llms` 与 `cheat` 在终端下走 `PAGER`（默认 `less -R`）；
  `NO_PAGER=1` 关闭，管道/重定向自动直通（`app_pager`）。
- **`health all` 分级进度**：7 项检查逐项打 `[n/7] <项名>`（stderr），长巡检不再像卡住。
- **文档一致性 CI 守卫**：站点版本徽章 == `VERSION`、llms 命令数 == `--help` 实际数。

### Fixed
- **`backup verify` 的 SHA256SUMS 改相对路径**：备份目录拷走后仍校验拷贝本身，
  不再指向原位置文件（原处被改/被删时误报）。
- **`llms` 补进交互菜单注册表**：此前只进 `--help`，菜单数量少 1、分组没有入口（#13）。
- **黑洞 kubeconfig 下命令慢性挂死**：`k8s_kubectl` 默认注入
  `--request-timeout=10s`（`K8S_CMD_TIMEOUT` 可覆盖），可达性探测做进程内缓存（#14）。
- **菜单 Ctrl-C**：提示符处 ^C 回显「已取消」并按 130 退出；命令执行中 ^C 只中止
  当前命令回菜单（Bash 3.2 `read`+trap 会重启读循环，无法停留提示符）（#15）。

### Changed
- 菜单分组计数文案「N 条」→「N 个」。
- `vendor/shellkit` 升级（`lock_pid`、`ver_cmp` 换行、`conf_set` 可写检查）。
- 文档补 imgtoolbox 互链。

## [0.1.3] - 2026-12-14

### Changed
- **终端视觉重做（去 AI 味）**：绿单色、去渐变/emoji/编号眉题、紧凑排版，首页与文档同步换装。
- README 与站点补同族三件套互链（K8sToolbox / LinuxToolbox / vmToolbox）。

### Fixed
- **Pages 内链检查改按页面实际引用推导**：硬编码锚点清单会随改版漂移——`features`
  锚点随重做下线后清单没同步，main 被假红。现在以 `href="#..."` 为准逐个校验：
  删引用不误报、留坏引用必报。

## [0.1.2] - 2026-12-13

### Fixed
- **用法错（未知动作）优先于环境前置条件**：作用域校验前移到 kubectl 前置条件之前
  ⇒ 没装 kubectl 的机器上 `health nosuchsub` 也退 2（用法错）而不是 3（前置不满足），
  消息指向「动作名写错」而不是「你少装了 kubectl」（macos-latest CI 实测过这个形态）。
- **作用域清单收成单一事实源**（`_k8s_health_scope_ok`）：cmd_health 的前置校验与 dispatch
  的兜底共用一份清单 ⇒ 新增作用域不会只改一处而让两边漂。

### Added
- **机器无关的回归用例**：把 kubectl 从 PATH 里摘掉再跑未知动作 ⇒ 这条次序规则在
  任何平台都能复现（原先只有「没装 kubectl 的机器」才咬得住 ⇒ 缺陷能溜过有 kubectl 的平台）。

## [0.1.1] - 2026-12-13

### Added
- 一键安装 `install.sh`（在线拉 Release + SHA256 校验 / 离线本地安装 / 卸载）
- per-command `--help`（16 个子命令，含用法、动作、选项、示例、退出码）
- `llms` 命令：打印 AI 参考文档（同 `docs/llms.txt`）
- JSON 输出：`version` / `doctor` / `backup list` / `space report` / `upgrade precheck` / `health`
- `.mimocode/skills/k8stoolbox/SKILL.md`：AI 调用指南
- 错误建议：未知动作时用 `str_suggest` 提示「你是想输入 X 吗？」

### Fixed
- `install.sh` 软链循环（`--link-dir` 在 `--prefix` 内部时链接指向自己）
- `install.sh` Bash 3.2 变量名问题（`$SRC_DIR` 后跟全角字符）
- `install.sh` 毁灭性清理 bug（会误删源码目录）
- 节点压力判定误报（`Ready=True` 被当成压力条件）
- `clean pods` 过滤失效（表格显示 `Completed` vs phase `Succeeded`）
- `health --json` stdout 被明细行污染
- k3s 发行版适配（证书/etcd/kubeconfig 默认路径）

## [0.1.0] - 2026-12-13

### Added
- 初始发布：17 个子命令
  - 备份与恢复：`backup` / `restore`
  - 升级与部署：`upgrade` / `deploy`
  - 健康与排障：`health` / `diag` / `logs`
  - 清理与空间：`clean` / `space`
  - 收集与工具：`collect` / `cheat` / `doctor` / `version`
  - 扩展与基础：`extend` / `embed` / `api` / `hello`（示例扩展）
- 四层架构：`lib/bootstrap.sh`（基础层）→ `lib/k8s.sh` + `lib/registry.sh` → `lib/app.sh` + `lib/interactive.sh` → `bin/k8stoolbox`
- 交互式菜单（分组导航、风险确认、非 TTY 拒绝）
- 扩展机制（`ext/` 自动发现，与内置命令同权）
- 基础库嵌入（`embed to DIR`）
- GitHub Pages 使用网站 + 实测截图
- GitHub Actions：CI（macOS + Ubuntu）/ Pages 部署 / Release 自动出包
- Bash 3.2 兼容守卫测试
