# appset-any-namespace · Application / ApplicationSet 放在 GCP Project 命名空间

> 配套文档：[`../../app-appset-any-namespace.md`](../../app-appset-any-namespace.md)

把 Argo CD 的 `Application` / `ApplicationSet` 从控制面命名空间（`argocd`）挪出去，
按 **一个 GCP Project 一个命名空间** 隔离。

---

## 文件清单

| 文件 | 作用 | 对应阶段 |
|---|---|---|
| `00-argocd-cmd-params-cm.yaml` | 打开两份全局白名单 + SCM / tokenRef 加固 | 阶段 1 |
| `01-namespace-and-appproject.yaml` | `ucp-<project>` 命名空间 + `prj-<project>` AppProject | 阶段 3 / 4 |
| `02-appset-cluster-prefix.yaml` | 两个集群的 ApplicationSet（名字带集群前缀） | 阶段 6 |
| `03-argocd-rbac-cm-policies.yaml` | 三段式 RBAC 策略片段 | 阶段 5 |

---

## 应用顺序

```bash
kubectl apply -f 00-argocd-cmd-params-cm.yaml

# ★ 这些是启动参数，不重启不生效
kubectl rollout restart -n argocd deployment argocd-server
kubectl rollout restart -n argocd statefulset argocd-application-controller
kubectl rollout restart -n argocd deployment argocd-applicationset-controller

kubectl apply -f 01-namespace-and-appproject.yaml
# ★ 03 是片段，合并进已有的 argocd-rbac-cm，别整份覆盖
kubectl apply -f 02-appset-cluster-prefix.yaml
```

---

## 命名规范速查

| 对象 | 规则 | 示例 |
|---|---|---|
| Namespace | `ucp-<gcp-project-id>` | `ucp-example-project` |
| AppProject | `prj-<gcp-project-id>` | `prj-example-project` |
| ApplicationSet | `<cluster-name>-<scope>` | `gke-cluster-a-apps` |
| Application | `<cluster-name>-<app-name>` | `gke-cluster-a-nginx` |
| 白名单 | `ucp-*` | `application.namespaces: ucp-*` |

---

## 三条最容易踩的

1. **两份白名单必须一致** —— `application.namespaces` 与
   `applicationsetcontroller.namespaces` 少开一个，就会出现
   "AppSet 能建、Application 不 reconcile" 的静默失败。
2. **改完 ConfigMap 必须重启三个组件** —— 参数是启动参数，不热加载。
3. **RBAC 必须写三段式** —— `<project>/<namespace>/<app>`；
   两段式的通配符**不区分命名空间**，等于跨命名空间放行。

---

## 本地校验

```bash
python3 ../validate-examples.py --path .
```
