---
name: 'GCP / K8s 资源文件规范'
description: '涉及 GCP 或 Kubernetes 资源清单时的编辑与操作规范'
applyTo: '**/*.tf,**/*.yaml,**/*.yml,**/k8s/**,**/deploy/**'
---

# GCP / Kubernetes 资源文件规范

- 修改任何 GCP 或 K8s 清单前，先用 `gcloud help <leaf-command>` 或 `kubectl explain`
  校验字段与语法，不要凭记忆写 flag。
- 只读优先：能用 `gcloud ... list/describe` 或 `kubectl get/describe` 得到的结论，
  不要用变更命令去验证。
- 改动必须最小化：一次只改一件事，改完给出可回滚的说明。
- 不要在文件里写入凭据、账号邮箱、内网地址等敏感信息。
- 任何 apply / delete / exec 类命令先给计划，等用户确认后再执行。
- 生成的清单提交前至少跑一次：`kubectl apply --dry-run=client -f <file>` 或 `terraform validate`。
