# 运维报告索引

基于 **2026-12-13** 对两个真实集群的 K8sToolbox 实测数据生成。

| 集群 | 形态 | 结论 |
|---|---|---|
| rpi-k3s | 7 节点真机 k3s v1.37.2 | **有故障**（rc=1），1 节点失联 + 22 Pod 调度不上 |
| kind-pb-drill | 1 节点本地 v1.31.0 | **健康**（rc=0），可作基线 |

## 报告清单

| 文件 | 内容 |
|---|---|
| [巡检报告-rpi-k3s.md](巡检报告-rpi-k3s.md) | 总览 + 故障清单 + 处置建议 + 升级结论 |
| [故障分析-rpi5-021.md](故障分析-rpi5-021.md) | 失联节点根因分析（证据链 + 处置步骤 + 预防） |
| [健康基线-kind-pb-drill.md](健康基线-kind-pb-drill.md) | 健康集群基线 + 与故障集群对照 |
| [健康汇总-rpi-k3s.json](健康汇总-rpi-k3s.json) | 机器可读巡检汇总 |
| [健康汇总-kind.json](健康汇总-kind.json) | 机器可读巡检汇总 |

## 一句话结论

**rpi-k3s 的 `rpi5-021`（control-plane+etcd）kubelet 已停 12 小时未续约 node lease**，
etcd 仍存活（`EtcdIsVoter=True`），节点被打上 `unreachable` 污点，
导致 argus-rpi5 / bianque / fuxi 等一批业务 Pod 无法调度、11 个 Pod 卡在 Terminating（最长 30 天）。

**优先级**：P0 SSH 到 10.10.10.21 查 kubelet → 恢复或 drain 摘除 → 清积压 → 再谈升级。

## 复现

```bash
# 巡检
export KUBECONFIG=~/.kube/rpi-k3s.yaml
k8stoolbox health all              # 人读报告
k8stoolbox health all --json       # 机器可读（stdout 只有一行 JSON）

# 打包现场
k8stoolbox collect bundle -o /tmp/incident

# 排障取材
k8stoolbox diag pod -o /tmp/diag
k8stoolbox logs collect -o /tmp/logs
```

## 实测中修掉的工具箱 bug

1. 节点压力判定误报（`Ready=True` 被当成压力）→ 只认 `XxxPressure=True`
2. `clean pods` 过滤失效（表格显示 `Completed` vs phase `Succeeded`）→ 改 jsonpath 取真实 phase
3. `--json` 模式 stdout 被明细行污染 → 明细走 stderr，stdout 只留 JSON
