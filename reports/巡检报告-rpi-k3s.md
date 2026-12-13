# K8s 集群巡检报告 · rpi-k3s

| 项 | 值 |
|---|---|
| 报告时间 | 2026-12-13 12:27 (UTC+8) |
| 集群 | rpi-k3s @ https://10.10.10.20:6443 |
| 版本 | Server v1.37.2+k3s1 / Client v1.37.4 |
| 节点 | 7 台（4×Raspberry Pi 4 + 2×Raspberry Pi 5 + 1×RK3566） |
| 运行时 | containerd 2.3.7-k3s1 |
| 巡检工具 | K8sToolbox `health all` |
| 结论 | **有故障，不可升级** — 退出码 1 |

---

## 一、总览

```
ok=12  warn=35  fail=24  skip=1
```

集群整体处于**半故障**状态：控制面可用（apiserver/etcd/scheduler/controller-manager 均健康），
但 **1 个控制面节点失联**，导致约 **22 个 Pod 无法调度**、一批 Pod 卡在 Terminating。

| 维度 | 结论 |
|---|---|
| 节点 | 7/7 注册，**6/7 Ready**；`rpi5-021` NotReady |
| Pod | 123 个在跑；**22 个异常**（Pending / Failed / Terminating） |
| 存储 | PVC 全部 Bound；**10 个 PV 处于 Released**（待回收） |
| 控制面 | apiserver / etcd / scheduler / controller-manager 健康 |
| 升级前置 | **不满足**（有 NotReady 节点） |

---

## 二、故障清单

### 2.1 节点失联（根因）

| 节点 | 状态 | 说明 |
|---|---|---|
| `rpi5-021` | **NotReady** | control-plane + etcd；`Kubelet stopped posting node status` |

节点 `rpi5-021` 的详细证据：

- Node lease 最后续约：**2026-12-13 00:32 (UTC+8)**，距巡检时刻已 **~12 小时未续约**
- 状态条件全部 `Unknown`，reason 为 `NodeStatusUnknown`，消息 `Kubelet stopped posting node status`
- 被打上污点：`node.kubernetes.io/unreachable:NoExecute`、`node.kubernetes.io/unreachable:NoSchedule`、`CriticalAddonsOnly=true:NoExecute`
- **`EtcdIsVoter=True`** —— etcd 仍是投票成员，说明**节点本身没死，是 kubelet 停了**

> 详见同目录 `故障分析-rpi5-021.md`。

### 2.2 Pod 无法调度（9 个 FailedScheduling 事件）

事件内容统一为：

```
0/7 nodes are available: 1 node(s) had untolerated taint(s),
6 node(s) didn't match Pod's node affinity/selector.
```

含义：目标节点 `rpi5-021` 带 `unreachable` 污点，而其余 6 个节点**不满足这些工作负载的
nodeSelector / affinity**——即这些 Pod 被「钉」在了失联节点上。

受影响工作负载（Pending）：

| 命名空间 | Pod |
|---|---|
| argus-rpi5 | argus-86f5766cdf-pkldp / zhgnp、argus-frontend ×2、argus-pg |
| bianque | bianque-bianque-5b5b65bf4f-8qlzh |
| fuxi-monitoring | prometheus-alert-relay ×1（另 2 个 Failed） |
| fuxi | fuxi-alert-watcher、fuxi-backup、wp-oauth4 |
| kube-system | traefik-7547bc4d6c-x4z8s |

### 2.3 卡在 Terminating 的 Pod（11 个）

均位于 `rpi5-021`，因节点 unreachable 无法完成删除：

| Pod | 存活 | 重启 |
|---|---|---|
| fuxi-img | 22d | **51** |
| gitlab-f5fcc89d9-v5tcl | 30d | 4 |
| kube-vip-ds-hmpjm | 79d | 6 |
| traefik-7547bc4d6c-8ds89 | 22d | 4 |
| argus-pg-59884d788c-5n5dr | 9d | 2 |
| 其余 argus/bianque/wp-oauth4 | 11h–4d | 0–1 |

### 2.4 频繁重启（阈值 ≥5，共 11 个）

| Pod | 重启次数 |
|---|---|
| fuxi/fuxi-img | 51 |
| alert-platform/dev-pg | 37 |
| fuxi-monitoring/prometheus | 23 |
| pigeonbox/pigeonbox ×2 | 23 |
| alert-platform/api、edge | 20 / 19 |
| argus/argus-frontend | 19 |
| kuboard/kb-seed | 18 |
| cert-manager/cainjector | 15 |
| fuxi/apisix、openresty、kube-vip ×2、local-path | 5–6 |

> 说明：`fuxi-img` 51 次重启、`dev-pg` 37 次属于**持续性故障**，建议优先排查。

### 2.5 存储

- PVC 全部 **Bound** ✅
- **10 个 PV 处于 Released**（`argus-rpi5-data-pv` + 9 个 nfs-client PV），等待回收策略处理
- NFS provisioner 出现 `permission denied` 事件（`/var/lib/kubelet/pods/.../volumes/kubernetes.io~nfs/...`）

### 2.6 资源用量（真实 metrics）

| 节点 | CPU | 内存 |
|---|---|---|
| rk3566-032 | 883m (22%) | 1307Mi (33%) |
| rpi4-011 | 317m (7%) | 1269Mi (33%) |
| rpi4-012 | 341m (8%) | 3289Mi (42%) |
| rpi4-013 | 841m (21%) | 3628Mi (46%) |
| rpi5-022 | 190m (4%) | 1974Mi (24%) |
| rpi5-023 | 201m (5%) | 3015Mi (37%) |
| rpi5-021 | `<unknown>` | `<unknown>` |

Pod CPU Top：nacos 294m、redis 68m、user 28m。整体负载**不高**，资源不是瓶颈。

---

## 三、处置建议

按优先级排序：

### P0 — 恢复 rpi5-021（阻塞一切）

1. **确认节点是否还活着**：SSH 到 10.10.10.21，`systemctl status kubelet`、`journalctl -u kubelet -n 100`
2. **确认 etcd 是否正常**：`etcdctl endpoint health`（etcd 仍为 voter，可能只挂了 kubelet）
3. **重启 kubelet**：`systemctl restart kubelet`；若 kubelet 二进制损坏则重装
4. 若节点彻底不可达，按 **drain 流程摘除**（见 P1）

### P1 — 解除调度阻塞（恢复业务）

对 `rpi5-021` 做安全摘除：

```bash
# 1) 标记不可调度 + 驱逐（先确认 PDB 允许）
kubectl cordon rpi5-021
kubectl drain rpi5-021 --ignore-daemonsets --delete-emptydir-data --force

# 2) 若节点确认永久故障，删除节点对象
kubectl delete node rpi5-021
```

摘除后，钉在 `rpi5-021` 上的 Pod 需要处理 nodeSelector/affinity：
当前配置是「只允许跑在 rpi5 系列」，若 rpi5-021 是唯一可跑节点，需调整亲和性或扩容 rpi5。

### P2 — 处理积压

- **清 22 个异常 Pod**：`k8stoolbox clean pods --apply`（演练清单已生成，17 个 Succeeded/Failed）
- **回收 10 个 Released PV**：确认无数据依赖后 `kubectl delete pv <name>`
- **排查高频重启**：优先 `fuxi-img`（51 次）与 `dev-pg`（37 次），用 `k8stoolbox diag pod --name fuxi-img -n fuxi` 取材

### P3 — 观察项

- NFS provisioner 的 `permission denied`：检查 NFS 挂载与 kubelet 挂载目录权限
- 重启阈值告警较多，属长期运行集群的累计值，可改用「近 1 小时重启次数」判断

---

## 四、升级结论

`k8stoolbox upgrade precheck` 返回 **rc=1**，**不可升级**：

| 检查项 | 结果 |
|---|---|
| 集群可达 | ✅ |
| Server 版本 | v1.37.2+k3s1 |
| 节点数 | 7 |
| 未 Ready 节点 | ❌ **1 个** |
| 异常 Pod | ⚠️ 22 个 |
| PDB | ✅ 已配置 |
| 证书 / etcd | ⏭ 本机无 PKI / etcdctl（非控制面） |

先完成 P0/P1 恢复，再重新 precheck。

---

## 附：巡检产物

| 产物 | 路径 |
|---|---|
| 健康巡检 JSON | `k8stoolbox health all --json` |
| 现场包（444K） | `/tmp/k8tb-live-bundle/bundle-20261213121537.tar.gz` |
| 123 个 Pod 日志 | `/tmp/k8tb-live-logs/` |
| 68 个排障取材 | `/tmp/k8tb-live-diag/` |
| 空间分析 | `/tmp/k8tb-live-analyze/` |
| 清理演练清单 | `/tmp/k8tb-live-clean/pods-to-delete.txt` |

复现命令：

```bash
export KUBECONFIG=~/.kube/rpi-k3s.yaml
k8stoolbox health all --json          # 机器可读汇总
k8stoolbox collect bundle -o /tmp/incident   # 一键打包
```
