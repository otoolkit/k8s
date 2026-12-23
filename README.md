# k8stoolbox

[![OToolkit 官网](https://img.shields.io/badge/🌐-OToolkit%20官网-0d7a5f)](https://otoolkit.github.io/)

[![CI](https://github.com/otoolkit/k8s/actions/workflows/ci.yml/badge.svg)](https://github.com/otoolkit/k8s/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/otoolkit/k8s)](https://github.com/otoolkit/k8s/releases)
[![Pages](https://img.shields.io/badge/🌐-使用网站-otoolkit.github.io/k8s-3fb950)](https://otoolkit.github.io/k8s/)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue)](https://github.com/otoolkit/k8s/blob/main/LICENSE)
[![Bash](https://img.shields.io/badge/bash-3.2%2B-4EAA25)](https://github.com/yi-nology/shellkit)
[![shellkit](https://img.shields.io/badge/built%20on-shellkit-8A8A8A)](https://github.com/yi-nology/shellkit)

> **🌐 [使用网站](https://otoolkit.github.io/k8s/)** · 快速开始 · 截图 · 命令表 · 扩展指南

**OToolkit 家族**（同一套 ShellKit 架构的离线运维工具，覆盖操作系统 / 集群 / 虚拟机 / 镜像 / 数据库 / 中间件 / 可观测性）：

[统一官网](https://otoolkit.github.io/toolboxes/) · [K8sToolbox](https://otoolkit.github.io/k8s/) · [LinuxToolbox](https://otoolkit.github.io/linux/) · [vmToolbox](https://otoolkit.github.io/vm/) · [imgToolbox](https://otoolkit.github.io/img/) · [离线使用指南](https://otoolkit.github.io/usage/) · [AI 使用指南（可选）](https://otoolkit.github.io/ai-guide/) · [站点 llms.txt](https://otoolkit.github.io/llms.txt)

> 离线、无 AI 也能完整使用：直接运行 `k8stoolbox` 进入交互菜单，`k8stoolbox --help` / `doctor` / `cheat` 均随包提供。

离线可用、可交互、可扩展的 Kubernetes 运维工具箱 —— 也可以被别的工程**当基础库引用**。

一套 shell 覆盖**备份、恢复、升级、部署、健康巡检、日志排障、清理、空间分析、现场打包**，
面向没有外网的机房与堡垒机环境。用 [shellkit](https://github.com/yi-nology/shellkit) 装配：
日志走 stderr、失败有固定退出码、写文件原子、Bash 3.2+ 兼容（macOS 自带 bash 直接跑）。

## 安装（一键）

```bash
# 在线：拉最新 Release，校验 SHA256 后装到 ~/.local/share/k8stoolbox
curl -fsSL https://raw.githubusercontent.com/otoolkit/k8s/main/install.sh | bash

# 离线：克隆/拷贝仓库后本地装（不联网）
./install.sh

# 卸载
./install.sh --uninstall --yes
```

软链默认落在 `~/.local/bin/k8stoolbox`；`--prefix` / `--link-dir` 可改位置；
已有 `config` 不会被覆盖。装完自检：`k8stoolbox doctor`。

## 三种用法

```bash
k8stoolbox                     # 无参数 → 交互式菜单（分组/向导/风险确认）
k8stoolbox --interactive       # 同上
k8stoolbox health all          # 直接执行（可脚本化、可接 cron）
```

```bash
. vendor/k8stoolbox/lib/bootstrap.sh   # 别的工程引用它 → 只拿能力，不带界面
k8s_kubectl get nodes
```

## 架构

分层自下而上，每层只认下一层的接口：

```
shellkit               通用 Bash 能力（日志/配置/原子写/重试/锁/CLI 框架）
   ↑ 落点由 lib/find_shellkit.sh 查找（见下「共享一份 shellkit」）
lib/bootstrap.sh       ★ 基础层入口（别人引用的就是这层）
  ├─ lib/k8s.sh          K8s 领域 API（kubectl 包装、备份路径、巡检记账）
  └─ lib/registry.sh     命令元数据（分组 / 依赖工具 / 风险等级 / 来源）
   ↑
lib/app.sh             应用装配：配置 + 内置命令 + ext/ 扩展发现
lib/interactive.sh     交互式前端（菜单 → 命令页 → 确认 → 派发）
   ↑
bin/k8stoolbox         入口：直接执行 / 交互 / embed
commands/*.sh          内置命令（走同一套 k8tb_cmd 注册）
ext/*.sh               扩展（自动发现，与内置同权）
```

**稳定性边界**：`k8s_*` / `k8tb_*` 是公开 API（`k8stoolbox api` 查完整清单），
破坏性改动会升 `K8TB_API_VERSION`；`_k8tb_*` / `_sk_*` 是内部实现，不承诺兼容。

## 共享一份 shellkit（多工程组装）

同族多个 toolbox 可以组装进同一个新工程，**只需要一份 shellkit**。
查找链（先命中先用，见 `lib/find_shellkit.sh`）：

1. `$SHELLKIT_DIR` —— 显式指定
2. `<项目>/../vendor/shellkit` —— 组装根共享副本
3. `<项目>/../shellkit` —— 开发时同级检出
4. `<项目>/vendor/shellkit` —— 工程自带副本（独立发布 / 离线）
5. `$PROJECT_HOME/vendor/shellkit` / `~/.local/share/shellkit` / `/usr/local/share/shellkit`

组装布局：

```
newproject/
  vendor/shellkit/      ← 全局只留这一份
  k8stoolbox/           ← 可以剥掉自带的 vendor/
  linuxtoolbox/
  vmtoolbox/
```

同一 bash 进程里 source 多个工程的 `bootstrap.sh` 是安全的：`load_shellkit`
有加载守卫，第二次不会再 source shellkit，也就不会冲掉先注册的子命令。

## 组合复用（借同族其它 toolbox）

`use_toolbox` 是借同族其它 toolbox 能力的标准入口（`lib/find_shellkit.sh` 里，
四个 toolbox 通用）：

```bash
. /path/to/k8stoolbox/lib/bootstrap.sh       # 先装好 shellkit 与 k8s_*
use_toolbox linuxtoolbox "$PWD" || exit $?   # 借来 lin_*
use_toolbox vmtoolbox "$PWD" || exit $?      # 借来 vm_*
k8s_kubectl get nodes && lin_need_tools tar  # 多套 API 同时可用
```

解析顺序：`../<NAME>` → `vendor/<NAME>` → `~/.local/share/<NAME>` → `/usr/local/share/<NAME>`。
只 source 目标的 `lib/bootstrap.sh`（基础层，不带它的命令与界面）；
shellkit 只用调用方已加载的那一份 —— 目标自带的 `vendor/shellkit` **不会被引用**。
同一 NAME 一个进程只加载一次（记在 `SK_TOOLBOX_LOADED`），出参 `TOOLBOX_ROOT`。
退出码：0 成功（含已借过）/ 2 借不到 / 3 找不到。

同级检出、上面的组装布局、`embed` 出的 `vendor/<toolbox>` 布局都在第一级
`../<NAME>` 命中；独立安装走 `~/.local/share/<NAME>`。

### etcd 能力委托（etcd 工具箱）

etcd 引擎/客户端能力（连接与证书参数、endpoint health/status、member list、db size、
snapshot save/status/verify/restore）由独立的 etcd 工具箱提供：目录名 `etcd`、CLI
`etcdtoolbox`、领域 API `etcd_*`、配置前缀 `ETTB_*`。

`k8stoolbox` 只保留 Kubernetes 编排层与现场约定：k3s/kubeadm 默认证书路径、备份目录与
manifest 契约、恢复时停控制面/切换数据目录/重启 kubelet 或 k3s、巡检上下文。
需要 etcd 能力时在 `backup` / `restore` / `upgrade` / `space` 里按需
`use_toolbox etcd`（不放进 bootstrap 强加载），并把 k8s 解析出的连接参数显式传给
`etcd_*` API —— etcd 工具箱不读取 `K8S_*` / `ETCD_*` 配置。

未安装 etcd 工具箱时，非 etcd 功能（resources/config 备份、集群巡检、部署升级等）照常可用；
`backup all` 会跳过 etcd 部分并给出安装提示，不会整体失败。

## 命令一览

| 组 | 命令 | 作用 |
|---|---|---|
| 备份与恢复 | `backup` | `all/etcd/resources/config/list/verify/diff/status/preflight/schedule/prune`，产物带 SHA256SUMS（etcd 快照委托 etcd 工具箱） |
| | `restore` | `etcd/resources/config`，默认演练，`--apply` 才动手（etcd 快照恢复委托 etcd 工具箱，kubeadm/k3s 编排留在 k8s） |
| | `export` | 集群状态导出（YAML 清单，适合 git 管理） |
| 升级与部署 | `upgrade` | `precheck/plan/backup/apply/status` |
| | `deploy` | `preflight/init/join/addon/app` |
| 健康与排障 | `health` | `all/nodes/pods/pvc/certs/events/quota/api`，`--json` 机器可读 |
| | `watch` | 持续监控（间隔巡检 + 状态变化告警 + `--json-lines`） |
| | `diag` | `pod/node/network/api/all` |
| | `logs` | `collect/pod/events/node` |
| | `audit` | 安全基线审计（`all/rbac/network/pod/secret/node`） |
| 清理与空间 | `clean` | `pods/jobs/images/logs`，默认演练 |
| | `space` | `report/analyze` |
| 收集与工具 | `collect` | `bundle/list` 一键打包运维现场 |
| | `related` | OToolkit 生态相关工具箱与联动提示（`--json`） |
| | `cheat` `doctor` `version` | 速查卡 / 自检 / 版本 |
| | `llms` | 打印 AI 参考（同 `docs/llms.txt`） |
| 扩展与基础 | `extend` | `list/path/new/doc` 扩展管理 |
| | `embed` | `to DIR|api` 嵌出基础库到别的工程 |
| | `api` | 打印公开 API 文档 |
| | `hello` | 示例扩展：打个招呼 |

## 扩展：给别人留的钩子

放一个 `*.sh` 进扩展目录就自动加载，命令出现在帮助、补全和交互菜单里：

```bash
k8stoolbox extend new mytool        # 生成骨架
$EDITOR ~/.k8stoolbox/ext/mytool.sh
k8stoolbox extend list              # 确认已加载
k8stoolbox extend doc               # 开发要点
```

查找顺序：`$K8TB_HOME/ext` → `$K8TB_EXT_DIR` → `~/.k8stoolbox/ext`。

扩展文件的全部内容（最小模板）：

```bash
cmd_mytool() {
  cli_opt_init; cli_opt __who --who -w 1; cli_opts "$@" || return $?
  printf 'hello %s\n' "${__who:-world}"
  return "$SK_OK"
}
k8tb_cmd mytool "描述" "mytool [--who NAME]" \
  --group "其它" --requires "kubectl" --risk low
```

扩展能用基础层全部 API（`k8s_*` / `k8tb_*` / shellkit 的 `log_*` `conf_*` `fs_*` `run`），
与内置命令同权。

## 引用：让 K8sToolbox 成为基础

```bash
k8stoolbox embed to /path/to/your-project
```

落盘 `vendor/k8stoolbox/`（lib + API.md）与共享槽 `vendor/shellkit/`（嵌 N 个
toolbox 只留一份），对方一行接入：

```bash
. "$(dirname "$0")/vendor/k8stoolbox/lib/bootstrap.sh"
k8s_need_kubectl || exit $?
k8s_kubectl get nodes
```

升级：在有网机器上更新 K8sToolbox 后 `embed to <工程> --force`。

## 典型工作流

```bash
# 每天巡检
k8stoolbox health all            # 0=无故障，1=有 FAIL
k8stoolbox space report

# 出事了先取材
k8stoolbox collect bundle -o /tmp/incident

# 升级
k8stoolbox upgrade precheck
k8stoolbox backup all
k8stoolbox upgrade plan --to v1.30.0

# 清理（先演练）
k8stoolbox clean pods
k8stoolbox clean pods --apply
```

## 配置

`cp config.example config`。取值优先级（硬约定）：**显式参数 > 环境变量 > config > 默认值**。

## 给 AI 用

AI / 脚本接入从这三处进入，都不需要联网：

```bash
./bin/k8stoolbox llms          # 打印 AI 参考文档（同 docs/llms.txt，站点也有）
./bin/k8stoolbox <cmd> -h      # 单命令用法（= help <cmd>，含动作与选项）
./bin/k8stoolbox --help        # 全部命令
```

`docs/llms.txt` 是自包含的：退出码语义、stdout/stderr 约定、危险动作演练默认、
命令速览、常见任务→命令映射、配置键、已知坑。站点镜像：
https://otoolkit.github.io/k8s/llms.txt

## 退出码（全工具箱统一）

| 码 | 含义 | 码 | 含义 |
|---|---|---|---|
| 0 | 成功（巡检：无故障） | 3 | 前置不满足（缺工具/不可达） |
| 1 | 一般错误（巡检：有 FAIL） | 4 | 网络失败 |
| 2 | 用法错 | 5 | 校验失败（SHA256） |

## 开发

```bash
make test        # 6 个测试文件
make lint        # shellcheck
make completion  # bash 补全（含扩展命令）
```

加内置命令：复制 `commands/backup.sh`，改 `cmd_<name>` 与末尾 `k8tb_cmd`。
改行为前先看 [AGENTS.md](AGENTS.md)，贡献流程见 [CONTRIBUTING.md](CONTRIBUTING.md)，
版本变更见 [CHANGELOG.md](CHANGELOG.md)。

## 硬约定（测试里有守卫，违反会红）

1. stdout 只给数据，日志一律 `log_*`（stderr）。
2. 出参用 `printf -v`，别用保留名（`__out` `__v` `__n` …）。
3. 取值统一走 `conf_get_any`；写文件用 `fs_atomic_*`。
4. Bash 3.2：禁 `declare -A` `local -n` `mapfile` `${v^^}` `[[ -v ]]`；
   空数组写 `${arr[@]+"${arr[@]}"}`；`$var` 后面紧跟中文时必须写 `${var}`。
5. `cli_opt VAR LONG 1` 是错的（`1` 会当短选项）——写 `cli_opt VAR LONG "" 1`。
