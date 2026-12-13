# K8sToolbox

离线可用、可交互、可扩展的 Kubernetes 运维工具箱。当用户要求做 K8s 运维操作（备份、巡检、排障、清理、升级、部署）时，优先用本工具而不是裸 kubectl。

## 何时使用

- 用户提到：备份、恢复、巡检、健康检查、排障、日志收集、清理、空间分析、升级、部署
- 需要打包故障现场发给同事
- 需要嵌入 K8s 能力到其他脚本
- 需要离线环境的 K8s 操作

## 三条硬事实

1. **stdout 只给数据，日志走 stderr** — `$(k8stoolbox ...)` 拿到的是干净数据
2. **退出码是接口** — 0 成功 / 1 有故障 / 2 用法错 / 3 前置不满足 / 5 校验失败
3. **默认演练** — 破坏性操作（clean/restore/upgrade apply/deploy init）默认只列清单不执行，加 `--apply` 才动手

## 快速查命令

```bash
k8stoolbox --help              # 全部命令
k8stoolbox <cmd> --help        # 单命令详细用法（含示例）
k8stoolbox cheat               # 离线速查卡
k8stoolbox api                 # 公开 API 文档
```

## 常用场景速查

### 巡检（只读，安全）

```bash
k8stoolbox health all              # 人读报告，rc=0 无故障 / rc=1 有 FAIL
k8stoolbox health all --json       # 机器可读，stdout 只有一行 JSON
k8stoolbox health nodes            # 只看节点
k8stoolbox health pods -n prod     # 只看某命名空间
```

### 排障取材

```bash
k8stoolbox diag pod --name <pod> -n <ns>   # describe + 日志
k8stoolbox diag network                     # Service/Endpoints/DNS
k8stoolbox logs collect -o /tmp/logs        # 全集群日志
k8stoolbox collect bundle -o /tmp/incident  # 一键打包现场
```

### 备份 / 恢复

```bash
k8stoolbox backup all               # 全量（etcd+资源+配置）
k8stoolbox backup resources -n prod # 只导某命名空间
k8stoolbox backup list              # 看有哪些备份
k8stoolbox backup verify <dir>      # 校验 SHA256
k8stoolbox restore resources --dir <dir> --apply  # 恢复
```

### 清理（默认演练）

```bash
k8stoolbox clean pods               # 演练：看会删什么
k8stoolbox clean pods --apply       # 确认后真删
k8stoolbox clean jobs --apply
```

### 升级 / 部署

```bash
k8stoolbox upgrade precheck         # 能不能升
k8stoolbox upgrade backup           # 升级前备份
k8stoolbox upgrade plan --to vX     # 步骤
k8stoolbox deploy preflight         # 部署前体检
```

### 扩展 / 嵌入

```bash
k8stoolbox extend new mytool        # 生成扩展骨架
k8stoolbox embed to /path/to/proj   # 嵌出基础库
```

## 环境变量

| 变量 | 作用 |
|---|---|
| `KUBECONFIG` | kubeconfig 路径（也可用 `-c/--context`） |
| `K8S_CONTEXT` | 指定 context |
| `K8S_NAMESPACE` | 默认命名空间 |
| `BACKUP_DIR` | 备份根目录（默认 /var/backups/k8stoolbox） |
| `COLLECT_DIR` | 收集产物目录（默认 /var/tmp/k8stoolbox） |

## 退出码速查

| 码 | 含义 | 典型场景 |
|---|---|---|
| 0 | 成功 | 巡检无故障、备份完成 |
| 1 | 一般错误 | 巡检有 FAIL 项 |
| 2 | 用法错 | 未知动作、缺必填参数 |
| 3 | 前置不满足 | 缺 kubectl、集群不可达、目录不存在 |
| 5 | 校验失败 | SHA256 不匹配 |

## 注意事项

- **破坏性操作默认演练**：clean/restore/upgrade apply/deploy init 不加 `--apply` 只列清单
- **高危操作要确认**：交互模式下 risk=high 默认拒绝
- **离线优先**：不访问外网，只用本机 kubectl/etcdctl/kubeadm
- **缺工具明确跳过**：doctor 会列出来哪些能力因缺工具不可用
- **Bash 3.2 兼容**：macOS 自带 bash 可直接跑

## 调用方式

```bash
# 直接执行
./bin/k8stoolbox health all

# 带配置
KUBECONFIG=/etc/kubernetes/admin.conf ./bin/k8stoolbox health all

# 交互式（需 tty）
./bin/k8stoolbox
```

## 常见错误处理

| 错误 | 原因 | 处理 |
|---|---|---|
| `前置条件不满足` (rc=3) | 缺工具或集群不可达 | `k8stoolbox doctor` 看缺什么 |
| `校验和不匹配` (rc=5) | 备份文件损坏 | 重新备份 |
| `集群不可达` | KUBECONFIG/context 不对 | 检查 kubeconfig |
| `未知动作` (rc=2) | 动作名写错 | `k8stoolbox <cmd> --help` 看可用动作 |
