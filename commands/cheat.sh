#!/usr/bin/env bash
#
# cheat 子命令：离线速查卡。按主题打印常用命令，不连集群、不改任何东西。

cmd_cheat() {
  local __topic=""
  cli_opt_init
  cli_opts "$@" || return $?

  __topic=${SK_OPTS_LEFT[0]:-all}

  case "$__topic" in
    all | backup | upgrade | deploy | health | diag | logs | clean | kubectl | etcd) ;;
    *)
      log_error "未知主题: ${__topic}（可用: all|backup|upgrade|deploy|health|diag|logs|clean|kubectl|etcd）"
      return "$SK_USAGE"
      ;;
  esac

  # 长输出分页（仅终端生效；脚本/管道直通，见 lib/app.sh 的 app_pager）
  {
    case "$__topic" in
      all)
        cheat_backup
        cheat_upgrade
        cheat_deploy
        cheat_health
        cheat_diag
        cheat_logs
        cheat_clean
        cheat_kubectl
        cheat_etcd
        ;;
      backup) cheat_backup ;;
      upgrade) cheat_upgrade ;;
      deploy) cheat_deploy ;;
      health) cheat_health ;;
      diag) cheat_diag ;;
      logs) cheat_logs ;;
      clean) cheat_clean ;;
      kubectl) cheat_kubectl ;;
      etcd) cheat_etcd ;;
    esac
  } | app_pager
  return 0
}

cheat_backup() {
  cat <<'EOF'
## 备份 / 恢复
k8stoolbox backup all                        # etcd + 资源 + 配置 一键备份
k8stoolbox backup etcd                       # 只要 etcd 快照
k8stoolbox backup resources -n prod          # 只导出某命名空间
k8stoolbox backup list                       # 看有哪些备份
k8stoolbox backup verify /var/backups/...    # 校验 SHA256
k8stoolbox restore resources --dir DIR --apply
k8stoolbox restore etcd --dir DIR            # 默认只打印恢复步骤

# 手工 etcd（kubeadm 路径；k3s 证书在 /var/lib/rancher/k3s/server/tls/etcd/）
etcdctl --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key \
  snapshot save /tmp/etcd.snapshot
etcdctl snapshot status /tmp/etcd.snapshot
EOF
}

cheat_upgrade() {
  cat <<'EOF'
## 升级
k8stoolbox upgrade precheck                  # 只读检查能不能升
k8stoolbox upgrade plan --to v1.30.0         # 打印离线升级步骤
k8stoolbox backup all                        # 升级前必须有备份
k8stoolbox upgrade apply --to v1.30.0        # 控制面执行升级（k3s 环境会拒绝并给对应指引）
k8stoolbox upgrade status                    # 各节点 kubelet 版本对齐情况

# 手工 kubeadm
kubeadm upgrade plan
kubeadm upgrade apply v1.30.0 --yes
kubectl drain <node> --ignore-daemonsets --delete-emptydir-data
kubeadm upgrade node && systemctl restart kubelet
kubectl uncordon <node>

# 手工 k3s（换二进制 + 逐台重启，没有 kubeadm）
systemctl stop k3s
install -m755 k3s /usr/local/bin/k3s
systemctl start k3s
kubectl get nodes                              # Ready 后再下一台
EOF
}

cheat_deploy() {
  cat <<'EOF'
## 部署
k8stoolbox deploy preflight                  # 部署前体检
k8stoolbox deploy init --apply               # kubeadm init
k8stoolbox deploy addon --file cni.yaml --apply
k8stoolbox deploy app --file app.yaml --apply
k8stoolbox deploy join --token xxx --apply

# 手工 kubeadm
kubeadm init --pod-network-cidr 10.244.0.0/16 --upload-certs
kubeadm token create --print-join-command

# 手工 k3s（k3s 环境没有 kubeadm：server 初始化 / agent 加入）
install -m755 k3s /usr/local/bin/k3s
k3s server --token <加入token>
k3s agent --server https://<控制面>:6443 --token <加入token>
EOF
}

cheat_health() {
  cat <<'EOF'
## 健康监控
k8stoolbox health all                        # 全量巡检
k8stoolbox health nodes                      # 节点
k8stoolbox health pods -n prod               # 某命名空间 Pod
k8stoolbox health pvc                        # 存储
k8stoolbox health certs                      # 证书到期
k8stoolbox health events                     # Warning 事件
k8stoolbox health all --json                 # 机器可读汇总
# 退出码：0=无故障（可有告警），1=有 FAIL
EOF
}

cheat_diag() {
  cat <<'EOF'
## 日志排障
k8stoolbox diag pod --name nginx-xxx -n prod # 取 describe + 日志
k8stoolbox diag network                      # Service/Endpoints/DNS
k8stoolbox diag api                          # 控制面取材
k8stoolbox diag node --name node-1
k8stoolbox logs collect                      # 一键全收日志
k8stoolbox logs pod --name nginx-xxx --tail 1000
k8stoolbox logs events
EOF
}

cheat_logs() {
  cat <<'EOF'
## 日志收集
k8stoolbox logs collect -o /tmp/logs         # 全集群 Pod 日志
k8stoolbox logs pod --name web-0 -n prod     # 单 Pod（含 previous / 多容器）
k8stoolbox logs events                       # 事件（含 Warning）
k8stoolbox logs node                         # 本机 kubelet/containerd journal
EOF
}

cheat_clean() {
  cat <<'EOF'
## 清理
k8stoolbox clean pods                        # 演练：Evicted/Failed/Succeeded
k8stoolbox clean pods --apply                # 真删
k8stoolbox clean jobs --apply                # 已完成 Job + 缩 0 的 ReplicaSet
k8stoolbox clean images --apply              # 悬空镜像
k8stoolbox clean logs --apply                # 截断超 100MB 的容器日志
k8stoolbox space report                      # 空间用量
k8stoolbox space analyze                     # 谁占了空间
k8stoolbox collect bundle                    # 打包运维现场
EOF
}

cheat_kubectl() {
  cat <<'EOF'
## kubectl 速查
kubectl get pods -A -o wide | grep -v Running
kubectl describe pod <pod> -n <ns>
kubectl logs <pod> -n <ns> --previous --tail 200
kubectl logs <pod> -n <ns> -c <container>
kubectl get events -n <ns> --sort-by=.lastTimestamp
kubectl top node && kubectl top pod -A --sort-by=memory
kubectl get deploy,sts,ds -A
kubectl rollout restart deploy/<name> -n <ns>
kubectl rollout undo deploy/<name> -n <ns>
kubectl drain <node> --ignore-daemonsets --delete-emptydir-data
kubectl explain pod.spec.containers.resources
kubectl get all -n <ns> -o yaml > backup.yaml

# 上下文 / 命名空间
kubectl config current-context
kubectl config use-context <ctx>
kubectl config set-context --current --namespace=<ns>

# 常用 alias
alias k=kubectl
alias kgp='kubectl get pods'
alias kgn='kubectl get nodes'
alias kga='kubectl get pods -A'
alias kn='kubectl config set-context --current --namespace'
EOF
}

cheat_etcd() {
  cat <<'EOF'
## etcd 速查
ETCDCTL_API=3 etcdctl --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key \
  endpoint health

etcdctl endpoint status -w table
etcdctl snapshot save /tmp/etcd.snapshot
etcdctl snapshot status /tmp/etcd.snapshot
etcdctl snapshot restore /tmp/etcd.snapshot --data-dir=/var/lib/etcd-restore

# 查 key
etcdctl get /registry --prefix --keys-only | head
EOF
}

k8tb_cmd cheat "离线命令速查卡" "cheat [all|backup|upgrade|deploy|health|diag|logs|clean|kubectl|etcd]" \
  --group "收集与工具" --risk low

help_cheat() {
  cat <<'EOF'
k8stoolbox cheat — 离线命令速查卡

用法:
  k8stoolbox cheat [主题]

主题:
  all         全部（默认）
  backup      备份/恢复
  upgrade     升级
  deploy      部署
  health      巡检
  diag        排障
  logs        日志
  clean       清理
  kubectl     kubectl 速查
  etcd        etcd 速查

示例:
  k8stoolbox cheat kubectl
  k8stoolbox cheat backup

退出码: 0=成功
EOF
}
