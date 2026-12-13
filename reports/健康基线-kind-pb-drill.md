# 集群健康基线报告 · kind-pb-drill

| 项 | 值 |
|---|---|
| 报告时间 | 2026-12-13 12:27 (UTC+8) |
| 集群 | kind-pb-drill @ https://127.0.0.1:52442 |
| 版本 | Server v1.31.0 / Client v1.37.4 |
| 节点 | 1 台（pb-drill-control-plane） |
| 运行时 | containerd 1.7.18 |
| 巡检工具 | K8sToolbox `health all` |
| 结论 | **健康** — 退出码 0（无故障，仅告警） |

---

## 一、总览

```
ok=10  warn=12  fail=0  skip=2
```

集群整体**健康**：无故障项，12 条告警全部是「Pod 累计重启次数 ≥5」，
属于长期运行集群的正常累计值，**不构成当前风险**。

| 维度 | 结论 |
|---|---|
| 节点 | 1/1 Ready ✅ |
| Pod | 全部 Running，无 Pending/Failed ✅ |
| 存储 | PVC 全部 Bound ✅ |
| 事件 | 无 Warning 事件 ✅ |
| 控制面 | apiserver / etcd / scheduler / controller-manager 健康 ✅ |
| 配额 | 资源配额使用率正常 ✅ |

---

## 二、告警明细（均为累计重启）

| Pod | 重启次数 | 说明 |
|---|---|---|
| fcb-ci/fcb-pigeonbox-frontend-bd6c6ff-92k84 | 15 | 27 天累计 |
| fcb-upg/fcb-upg-pigeonbox-frontend-55f9c68d55-ltzfb | 15 | 27 天累计 |
| local-path-storage/local-path-provisioner-57c5987fd4-gtczg | 10 | |
| kube-system/kube-controller-manager-… | 9 | 控制面组件 |
| kube-system/kube-scheduler-… | 9 | 控制面组件 |
| fcb-ci/fcb-pigeonbox-redis-66d8886d89-6dwm4 | 5 | |
| kube-system/coredns ×2 | 5 | |
| kube-system/etcd-… | 5 | |
| kube-system/kindnet-… | 5 | |
| kube-system/kube-apiserver-… | 5 | |
| kube-system/kube-proxy-… | 5 | |

> 说明：集群已运行 **27 天**，5–15 次累计重启属于正常量级。
> 本次巡检默认阈值 `HEALTH_RESTART_THRESHOLD=5` 偏敏感，
> 建议生产环境改用「近 1 小时/24 小时内重启次数」判定。

---

## 三、作为基线的意义

| 对比项 | kind-pb-drill | rpi-k3s |
|---|---|---|
| 退出码 | **0**（健康） | **1**（有故障） |
| FAIL 项 | 0 | 24 |
| NotReady 节点 | 0 | 1 |
| 异常 Pod | 0 | 22 |
| Released PV | 0 | 10 |
| Warning 事件 | 0 | 10 |

两组对照说明巡检工具的**判定语义正确**：
- 健康集群 → rc=0（可放心进 cron）
- 故障集群 → rc=1（FAIL 项逐一列出）

---

## 四、业务负载

| 命名空间 | 工作负载 | 状态 |
|---|---|---|
| fcb-ci | fcb-pigeonbox（api / frontend / redis） | Running |
| fcb-upg | fcb-upg-pigeonbox（api / frontend / redis） | Running |
| kube-system | coredns ×2、etcd、kindnet、kube-apiserver、kube-controller-manager、kube-proxy、kube-scheduler | Running |
| local-path-storage | local-path-provisioner | Running |

---

## 五、建议

1. **可作为日常回归基线**：把 `k8stoolbox health all` 挂在这台机器上，
   对 rpi-k3s 与 kind 双集群同时巡检，rc≠0 即告警。
2. **调整重启阈值**：长期集群建议 `HEALTH_RESTART_THRESHOLD` 提高到 20，
   或改成时间窗内计数。
3. **kind 集群可定期重建**：27 天累计重启属正常，但 kind 集群本就不该长期跑生产。

---

## 附：复现命令

```bash
export KUBECONFIG=~/.kube/config K8S_CONTEXT=kind-pb-drill
k8stoolbox health all              # rc=0
k8stoolbox health all --json       # 机器可读
k8stoolbox backup resources -o /tmp/kind-bak   # 全量资源导出
```
