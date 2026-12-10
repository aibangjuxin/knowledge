---
name: gke-cluster-ops
description: >
  Discover GKE clusters, fetch kubeconfig credentials, and run read-only kubectl
  diagnostics (pods, events, logs, describe, node status). Use when the user mentions
  GKE, kubectl, cluster login, get-credentials, pod status, or cluster troubleshooting
  (集群/节点/pod 排查). Never deletes or mutates cluster resources without explicit
  user confirmation.
argument-hint: "[cluster] [namespace]"
---

# GKE 集群访问与只读排障

## 何时使用

- “连上集群”“看下 pod 状态”“这个 namespace 的事件”“集群节点有问题吗”。
- 任何 kubectl 排障之前，先确认 project / cluster / context。

## 安全约束（不可绕过）

1. **默认只读**。只允许执行下方“白名单”里的命令。
2. **变更类命令必须先给计划并等确认**：
   apply / patch / replace / edit / delete / exec / cp / port-forward /
   drain / cordon / rollout undo|restart；
   以及 gcloud container clusters delete 与所有 gcloud 的 create|update|delete。
3. **不取长期凭据**：不执行 `gcloud iam service-accounts keys create`。
4. **不打印敏感内容**：secret 的 yaml、describe 输出里的 token、kubeconfig 内容都不回显。
5. **不代替用户登录**：需要 OAuth 或新凭据时，输出命令让用户执行。
6. **每次先报上下文**：account / project / cluster / context / namespace。

## 流程

### Step 1 · 上下文自检

```bash
gcloud config get-value project 2>/dev/null
gcloud auth list --filter=status:ACTIVE --format='value(account)' 2>/dev/null
kubectl config current-context 2>/dev/null
kubectl config get-contexts 2>/dev/null
```

### Step 2 · 发现集群

```bash
gcloud container clusters list --project <PROJECT_ID>
gcloud container clusters describe <CLUSTER> --region <REGION> --project <PROJECT_ID>
```

### Step 3 · 取凭据（只写本机 kubeconfig，不改集群）

```bash
gcloud container clusters get-credentials <CLUSTER> --region <REGION> --project <PROJECT_ID>
kubectl config get-contexts
```

- 若集群是 private（无公网 endpoint）：需要 IAP 隧道 / 跳板机 / VPN。
  把前置条件告诉用户，不要反复重试。

### Step 4 · 只读命令白名单

```bash
kubectl version --client
kubectl get nodes
kubectl get ns
kubectl get all -n <NS>
kubectl get pods -n <NS> -o wide
kubectl describe pod <POD> -n <NS>
kubectl logs <POD> -n <NS> --tail=200
kubectl get events -n <NS> --sort-by=.lastTimestamp
kubectl explain deployment.spec
```

### Step 5 · 汇报格式

```
上下文：account=<...> project=<...> cluster=<...> context=<...> ns=<...>
现象：<观察到的>
证据：<命令 + 关键输出>
判断：<结论 + 置信度>
建议：<下一步动作；若为变更类，说明需人工确认>
```

## 排障指引

| 症状 | 常见原因 | 下一步 |
| --- | --- | --- |
| Pod Pending | 资源不足 / 亲和性不满足 | kubectl describe pod 看 Events |
| Pod CrashLoopBackOff | 启动命令 / 配置 / 密钥 | kubectl logs --previous |
| ImagePullBackOff | 私有仓库凭据 / 网络 | kubectl describe pod 看拉取错误 |
| 节点 NotReady | 磁盘 / 网络 / 授权 | kubectl describe node |
| 连不上 API | 私有 endpoint / 代理 / 证书 | 确认 VPN、IAP 与 kubeconfig CA |
| 权限不足 | RBAC | kubectl auth can-i --list -n <NS> |

## 不做什么

- 不执行 kubectl delete 来“清理一下”。
- 不执行 kubectl exec 进入生产 Pod 改文件。
- 不做 kubectl port-forward 到非本机地址。
