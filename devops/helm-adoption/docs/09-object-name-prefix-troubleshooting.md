# 09 —— ServiceAccount（KSA）名字被加了前缀：定位、debug 与处置

> 场景：chart 里定义了一个 ServiceAccount（KSA），用 Helm 部署后发现
> **SA 名字前面多了一个前缀**（期望 `myapp-sa`，实际变成 `myapp-mychart-myapp-sa`），
> 而"我的模板里并没有定义这个前缀"。
> 更糟的是随之而来的连锁反应：**Pod 起不来**，或者**起来了却拉不到镜像 / 拿不到云上身份**。

---

## 0. 结论先行

**Helm 从来不会给任何资源改名字。**

Helm 只是把 chart 模板渲染出来的 YAML 原样提交给 API Server；
`metadata.name` 里有什么前缀，**在渲染那一步就已经有了**。

所以不是"Helm 加的"，而是**模板里拼出来的名字里带了 release 名**，
而你没意识到——最常见的原因是用了 `fullname` helper，
而 `fullname` 的标准定义里**本来就包含 `.Release.Name`**。

> 30 秒判定：
> `helm template` **离线渲染**出来的 SA 名里已经带前缀 → 模板问题；
> 离线渲染没有前缀、集群里却有 → 不是模板问题，是**集群里存在另一份 SA**（§2.4）。
>
> **一键排查**：`scripts/helm-sa-debug.sh -r <release> -c <chart> -n <ns>`（把下面的 §2 分层检查全跑一遍）。

### 0.1 为什么 SA（KSA）特别值得警惕

普通资源改名 → 顶多"多了一份旧对象"；
**SA 改名 → 身份断裂**，因为 SA 是被**引用**的：

| 引用方 | 断裂后的症状 |
|---|---|
| Deployment / StatefulSet / Job 的 `spec.template.spec.serviceAccountName` | Pod 创建失败：`FailedCreate ... serviceaccount "xxx" not found` |
| SA 上的 `imagePullSecrets` | Pod 起来了但 `ErrImagePull` / registry 返回 403（私有镜像仓库） |
| SA 上的云身份注解（GKE Workload Identity 的 `iam.gke.io/gcp-service-account`、ACK/云的 RAM 角色绑定、IRSA 的 `eks.amazonaws.com/role-arn`） | 拿不到临时凭证 → 403 / `AssumeRole` 失败 |
| Istio / ASM 等 sidecar 注入注解（`sidecar.istio.io/inject`） | sidecar 没被注入，或注入到了旧的 SA 上 |
| 集群里的 RBAC 绑定（RoleBinding / ClusterRoleBinding 的 `subjects`） | **权限悄悄绑到了旧 SA** → 新 SA 没有权限（最隐蔽） |
| 云厂商侧的 SA↔角色映射（控制台 / RAM 绑定） | 云上关系还指向旧 SA，删了 SA 可能被自动重建 |

**一句话**：SA 的名字变了，等于**换了一个身份**，而引用还停在原地。

---

## 1. 名字是从哪儿来的

### 1.1 根因 1：`fullname` helper（占绝大多数案例）

`helm create` 生成的 chart 骨架里，`templates/_helpers.tpl` 有这么一段：

```gotemplate
{{- define "mychart.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}
```

而 SA 模板里写的是：

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: {{ include "mychart.fullname" . }}-sa
```

于是：

| release 名 | chart 名 | 渲染出的 SA 名 |
|---|---|---|
| `myapp` | `mychart` | `myapp-mychart-sa` |
| `myapp-mychart` | `mychart` | `myapp-mychart-sa`（`contains` 命中，不重复拼 chart 名） |
| `myapp` | `mychart` + `fullnameOverride: myapp` | `myapp-sa` |

**最后一行就是官方提供的"去前缀"开关**（§3.2）。

### 1.2 根因 2：双重前缀

```yaml
# 手写模板时又拼了一次 release 名
metadata:
  name: {{ .Release.Name }}-{{ include "mychart.fullname" . }}-sa
```

渲染结果：`myapp-myapp-mychart-sa`。

### 1.3 根因 3：release 名本身变了

```bash
helm install --generate-name ./mychart      # release 名随机：mychart-2024-8-x7k
helm install feature-abc ./mychart          # CI 里拿分支名当 release 名
```

此时 SA 名 = `feature-abc-mychart-sa`——**同一个 chart 在不同环境名字完全不同**。

**经验法则**：release 名要稳定、与业务名解耦（如 `myapp-prod`），
不要用分支名 / 时间戳 / 随机串。

### 1.4 根因 4：`nameOverride` / `fullnameOverride` 没设或设错

```yaml
# values.yaml
nameOverride: ""            # 默认空 → fullname 走 <release>-<chart> 分支
fullnameOverride: ""        # 默认空 → 不覆盖
```

这两个开关是**唯一官方提供的"去掉前缀"的手段**（§3.2）。

### 1.5 SA 特有陷阱：SA 名和引用名必须一致

chart 里 SA 名和 Deployment 的引用**通常写在两处**，很容易只改一处：

```yaml
# templates/serviceaccount.yaml
kind: ServiceAccount
metadata:
  name: {{ include "mychart.fullname" . }}-sa        # ← 名字 A
---
# templates/deployment.yaml
spec:
  template:
    spec:
      serviceAccountName: {{ include "mychart.fullname" . }}-sa   # ← 名字 B（必须与 A 相同）
```

**两处只要有一处不一致**，就会出现：

- SA 建出来了，但 Deployment 引用的是另一个名字 → `serviceaccount not found`；
- 或者 chart 里 `serviceAccount.create=false`（不建 SA），但 Deployment 仍引用一个带前缀的名字 →
  Pod 直接创建失败。

> **最佳实践**：把名字收敛到**一个** values 变量，两处都引用它（§3.2 的 A2）。

### 1.6 同样的坑对其它资源一样成立

| 资源 | 加前缀后的典型后果 |
|---|---|
| ConfigMap / Secret | 挂载路径变 → 容器起不来 / 配置读不到 |
| Service | selector 或外部 DNS 记录对不上 |
| Ingress / Gateway | host 规则绑到不同 Service |
| CRD | **名字非法** → API Server 拒绝：`metadata.name must be spec.names.plural+"."+spec.group` |
| CR（自定义资源实例） | `spec` 里引用的 Deployment/ConfigMap 名断裂 → 状态永远 NotReady |

**通用结论**：Helm 的命名规范（`<release>-<chart>-<suffix>`）本身没错，
错的是**让名字参与了不该参与的引用关系**。

---

## 2. Debug：分层定位法

排查顺序固定为**渲染层 → 记录层 → 集群层**，每层都有决定性的一问。

### 2.1 第 1 步：渲染层——离线渲染出来的 SA 名是什么

```bash
# 渲染出所有 ServiceAccount 的名字
helm template myapp ./mychart -n <ns> | yq -r 'select(.kind == "ServiceAccount") | .metadata.name'

# 渲染出所有对象引用的 serviceAccountName
helm template myapp ./mychart -n <ns> | yq -r 'select(.spec.template.spec.serviceAccountName != null) | .kind + " -> " + .spec.template.spec.serviceAccountName'

# 只看 SA 那一个模板
helm template myapp ./mychart -n <ns> --show-only templates/serviceaccount.yaml | yq '.metadata.name'

# 决定性测试：换一个 release 名再渲染一次
helm template rel-a ./mychart | yq -r '.metadata.name' | sort -u > /tmp/names-a.txt
helm template rel-b ./mychart | yq -r '.metadata.name' | sort -u > /tmp/names-b.txt
diff /tmp/names-a.txt /tmp/names-b.txt
```

**读法**：

| 现象 | 结论 |
|---|---|
| 两个 release 名渲染结果**不同** | 名字里含 `.Release.Name` → 模板问题（§1.1~§1.4） |
| 两个渲染结果**相同** | 名字与 release 名无关 → 前缀来自别处（§2.4） |
| 渲染里**没有**前缀，集群里**有**前缀 | 不是模板问题 → 集群里有第二份 SA（§2.4） |
| 渲染里 SA 名 ≠ Deployment 的 `serviceAccountName` | 模板内部不一致（§1.5） |

### 2.2 第 2 步：定位前缀是在哪一段模板里产生的

```bash
# 找出所有 fullname 定义
grep -rn 'define ".*fullname"' ./mychart/templates/

# 找出所有用了 release 名的地方
grep -rn "Release.Name" ./mychart/templates/

# 找出所有 serviceAccountName 引用点（必须与 SA 名一致）
grep -rn -B2 "serviceAccountName" ./mychart/templates/

# override 开关有没有生效
helm get values myapp -n <ns>
grep -rn "fullnameOverride\|nameOverride\|serviceAccount" ./mychart/values.yaml
```

**三个必查点**：

1. `templates/_helpers.tpl` 里 `fullname` 的定义（§1.1 那段）。
2. `values.yaml` 里 `fullnameOverride` / `nameOverride` / `serviceAccount.name` 的默认值。
3. **SA 的 `metadata.name` 与所有 `serviceAccountName` 是否同源**。

### 2.3 第 3 步：记录层——Helm 记录里的名字是什么

```bash
helm list -n <ns>                        # 有几个 release、有没有同名残留（Helm 4 默认所有状态；Helm 3 加 -a）
helm get manifest myapp -n <ns> | yq -r 'select(.kind == "ServiceAccount") | .metadata.name'
helm get values myapp -n <ns> -a         # 生效的 values（含命令行覆盖）
helm history myapp -n <ns>               # 几次 revision、每次改了什么
```

`helm get manifest` 里是**上一次 release 时的渲染结果**：
它和当前 chart 的渲染结果不一致 → **名字被改过**，这就是"发生变化"的直接证据。

### 2.4 第 4 步：集群层——是不是有"两份 SA"，引用指向谁

```bash
# 所有 SA + 创建时间（两份的话时间戳会明显不同）
kubectl get sa -n <ns> -o custom-columns=NAME:.metadata.name,CREATED:.metadata.creationTimestamp

# 哪些 SA 是 Helm 管的
kubectl get sa -n <ns> -l app.kubernetes.io/managed-by=Helm -o custom-columns=NAME:.metadata.name,REL:.metadata.annotations.meta\.helm\.sh/release-name

# 关键：Deployment 实际引用的 SA 名字
kubectl get deploy <deploy> -n <ns> -o jsonpath='{.spec.template.spec.serviceAccountName}'

# Pod 起不来时的直接证据
kubectl get events -n <ns> --field-selector reason=FailedCreate --sort-by=.lastTimestamp | tail -5
kubectl describe pod <pod> -n <ns> | grep -A3 -i "serviceaccount"
```

**判断"两份"的标准**：

| SA 名 | managed-by | release-name 注解 | 结论 |
|---|---|---|---|
| `myapp-sa` | 无 | 无 | kubectl 时代的老 SA，Helm 接管时**没删它** |
| `myapp-mychart-myapp-sa` | Helm | `myapp` | Helm 新建的（有前缀） |
| `myapp-sa` | Helm | `myapp` | 老 SA 已被 Helm 收编（名字没变，理想状态） |

> ⚠️ 这是**接管迁移场景下最常见的坑**：
> 老 SA `myapp-sa`（kubectl 建的，带着 imagePullSecrets 和云身份注解）
> + 新 SA `myapp-mychart-myapp-sa`（Helm 建的，光秃秃）
> → Deployment 指向新 SA → **拉不到镜像 / 拿不到云上身份**，而旧 SA 还挂着权限。

### 2.5 第 5 步：SA 的"身份属性"逐项比对（新旧各一份）

```bash
for sa in <old-sa> <new-sa>; do
  echo "===== $sa ====="
  kubectl get sa "$sa" -n <ns> -o yaml | yq '{
    name: .metadata.name,
    created: .metadata.creationTimestamp,
    annotations: .metadata.annotations,
    imagePullSecrets: .imagePullSecrets,
    automount: .automountServiceAccountToken
  }'
done
```

**必须逐项对齐的清单**：

| 项 | 丢失后的症状 |
|---|---|
| `imagePullSecrets` | `ErrImagePull` / 私有仓库 403 |
| 云身份注解（`iam.gke.io/gcp-service-account` / `eks.amazonaws.com/role-arn` / 云厂商 RAM 绑定注解） | 拿不到临时凭证，403 |
| `sidecar.istio.io/inject` 等注入注解 | sidecar 不注入 |
| `automountServiceAccountToken: false` | 多挂了一个 token（安全合规问题） |
| RBAC 绑定（RoleBinding / ClusterRoleBinding 的 `subjects`） | **权限没绑到新 SA** → 403 forbidden |

### 2.6 一键 debug 脚本（SA 专用）

```bash
#!/usr/bin/env bash
set -euo pipefail
REL="${1:?用法: debug-sa.sh <release> <chart-dir> <namespace>}"
CHART="${2:?}"
NS="${3:?}"

echo "=== 1. 渲染层：chart 渲染出的 SA 名 ==="
helm template "$REL" "$CHART" -n "$NS" | yq -r 'select(.kind == "ServiceAccount") | .metadata.name'

echo "=== 2. 渲染层：谁在引用 serviceAccountName ==="
helm template "$REL" "$CHART" -n "$NS" | yq -r 'select(.spec.template.spec.serviceAccountName != null) | .kind + " -> " + .spec.template.spec.serviceAccountName'

echo "=== 3. 决定性测试：换 release 名是否改变名字 ==="
A=$(helm template rel-a "$CHART" | yq -r '.metadata.name' | sort -u | md5)
B=$(helm template rel-b "$CHART" | yq -r '.metadata.name' | sort -u | md5)
[ "$A" = "$B" ] && echo "→ 名字与 release 名无关" || echo "→ 名字里含 .Release.Name（模板问题）"

echo "=== 4. 记录层：release 记录里的 SA 名 ==="
helm get manifest "$REL" -n "$NS" | yq -r 'select(.kind == "ServiceAccount") | .metadata.name'

echo "=== 5. 集群层：所有 SA + 归属 ==="
kubectl get sa -n "$NS" -o custom-columns=NAME:.metadata.name,CREATED:.metadata.creationTimestamp,MANAGED:.metadata.labels.app\.kubernetes\.io/managed-by

echo "=== 6. 集群层：Deployment 实际引用的 SA ==="
kubectl get deploy,sts -n "$NS" -o custom-columns=NAME:.metadata.name,SA:.spec.template.spec.serviceAccountName

echo "=== 7. 模板里的名字是怎么拼的 ==="
grep -rn 'define ".*fullname"' "$CHART/templates/" || true
grep -rn "Release.Name\|serviceAccountName" "$CHART/templates/" || true
```

---

## 3. 要不要单独定义一个资源来"忽略前缀"

### 3.1 直接回答：不需要，而且**做不到**

| 想法 | 为什么不行 |
|---|---|
| "定义一个资源来忽略前缀" | Kubernetes 里**没有别名、没有前缀匹配、没有通配引用**。名字是对象的唯一身份，不存在"两个名字指向同一个 SA" |
| "让 Helm 把前缀去掉" | Helm 不参与改名；名字来自模板 |
| "加个 annotation 声明忽略前缀" | annotation 不影响对象身份，API Server 照旧按 `metadata.name` 查找 |
| "在 chart 里 exclude 这个 SA" | `exclude` 只是让 Helm 不管它，**不会改名字**；下次 upgrade 它也不会被更新 |
| "建个新 SA 指向旧 SA" | SA 之间没有"别名/继承"关系，只有**引用**（`serviceAccountName` 只能有一个） |

**唯一接近的手段**是 `lookup`（§3.4），但它有硬限制，**不适合做命名决策**。

### 3.2 方案 A：把 SA 名字固定下来（推荐）

**A1. `fullnameOverride`（官方开关，改动最小）**

```yaml
# values.yaml
fullnameOverride: myapp        # 则 {{ include "mychart.fullname" . }}-sa -> myapp-sa
```

**A2. 把 SA 名字收敛到一个 values 变量（推荐做法）**

```yaml
# values.yaml
serviceAccount:
  create: true
  name: myapp-sa              # 唯一真源
```

```yaml
# templates/serviceaccount.yaml
kind: ServiceAccount
metadata:
  name: {{ .Values.serviceAccount.name }}
---
# templates/deployment.yaml
spec:
  template:
    spec:
      serviceAccountName: {{ .Values.serviceAccount.name }}   # 同一个变量
```

**好处**：名字只有一个来源，不可能出现"改了 A 没改 B"；
各环境可以在 values 里覆盖，又保持默认稳定。

**A3. 直接写死 `metadata.name`**（该 SA 全局唯一时）

```yaml
metadata:
  name: myapp-sa
```

> 多 release 同 namespace 部署时会撞名，仅在"该 SA 全局唯一"时使用。

### 3.3 方案 B：接受新名字，把身份迁移过去

**适用**：名字已经带前缀且外部系统已按新名字引用（例如已经完成云侧绑定更新）。
关键是**把 SA 上的身份属性完整搬过去**：

```bash
# 1. 备份旧 SA 的身份属性
kubectl get sa <old-sa> -n <ns> -o yaml > /tmp/sa-backup.yaml

# 2. 让新 SA 带上同样的 imagePullSecrets 与注解（改 chart 的 values / 模板，再 upgrade）
#    imagePullSecrets 与云身份注解必须在新 SA 上重建，不能靠 kubectl patch 长期维护

# 3. 切换引用（改 chart values 里的 serviceAccount.name -> 新名，然后 upgrade 触发滚动）
helm upgrade <rel> ./mychart -n <ns> --wait

# 4. 验证 Pod 正常、镜像拉取正常、云身份可用
kubectl get pod -n <ns> -o wide
kubectl describe pod <pod> -n <ns> | grep -i "imagepull\|serviceaccount\|forbidden"

# 5. 把 RBAC 绑定从旧 SA 改到新 SA
kubectl get rolebinding,clusterrolebinding -A -o yaml | grep -n "<old-sa>"

# 6. 最后删旧 SA（确认云侧绑定已切换、无人引用后再删）
kubectl delete sa <old-sa> -n <ns>
```

**顺序很重要**：先把新 SA 的属性配齐、引用切过去、验证通过，**再**删旧 SA；
反过来会出现"Pod 起不来"或"权限/凭证突然失效"。

### 3.4 `lookup`：唯一"动态取线上真名"的手段（但有坑）

```gotemplate
{{- $existing := lookup "v1" "ServiceAccount" .Release.Namespace "myapp-sa" -}}
metadata:
  name: {{ if $existing }}{{ $existing.metadata.name }}{{ else }}myapp-sa{{ end }}
```

| 限制 | 影响 |
|---|---|
| `helm template` / `helm install --dry-run` 时**返回空** | 离线渲染结果与真实结果不一致 |
| 首次 install（SA 还不存在）只能走 else 分支 | 名字变成条件分支 |
| 同一 chart 在不同环境渲染出不同名字 | 极难排查 |

**结论**：`lookup` 适合"读取线上已有对象的内容"，**不适合用来做命名决策**。
命名必须确定、可预测。

### 3.5 `resource-policy: keep` 能做什么、不能做什么

```yaml
metadata:
  annotations:
    helm.sh/resource-policy: keep
```

| 能 | 不能 |
|---|---|
| `helm uninstall` 时**保留**这个 SA | 改变 SA 的名字 |
| 换名时先删 SA、让 Helm 重建时保住数据 | 让 Helm 认领一个"名字不同"的老 SA |

**它是"保留"，不是"忽略"。**

### 3.6 什么时候"再加一个资源"是对的

如果真实诉求是"**别让引用方依赖这个会变的名字**"，
正确解法不是"忽略前缀"，而是**引入稳定入口 / 统一真源**：

| 诉求 | 正确做法 |
|---|---|
| Deployment 要用 SA | **一个 values 变量**同时驱动 SA 名与 `serviceAccountName`（§3.2 A2） |
| 多个 chart 要共用一个 SA | 由**平台 chart / 命名空间级 SA** 统一提供，其它 chart 用 `serviceAccount.create=false` + 传名字引用 |
| 外部系统要按名字查 SA | 名字固定（`fullnameOverride` 或 values），别让引用方各自推算 |
| 云侧角色绑定按 SA 名做 | SA 名固定 + 同步更新云侧映射；必要时**保留旧 SA**（keep）直到云侧切换完成 |
| 监控要抓 SA 相关指标 | 用 label selector，不用名字 |
| 权限审计要覆盖全部 SA | 用 label（`app.kubernetes.io/managed-by=Helm` + `meta.helm.sh/release-name`）筛选，别按名字猜 |

**"再加一个资源"唯一合理的形态**：加一个**名字固定的稳定对象**（如统一命名的 SA），
或者把名字收敛到**一个 values 变量**当唯一真源；
**不存在"忽略前缀"的资源**。

### 3.7 决策表

| 情况 | 处理 |
|---|---|
| SA 名被 Deployment / 外部系统硬引用 | 方案 A：名字固定 + 收敛到单一 values 变量 |
| SA 名被云侧 RAM 角色绑定引用 | 先固定名字；云侧映射同步更新后再删旧 SA |
| 集群里出现两份 SA | 立刻停手：把 imagePullSecrets / 注解 / RBAC 补到新 SA，切引用，验完再删旧 |
| Pod 报 `serviceaccount not found` | 模板两处名字不一致（§1.5）→ 统一到同一变量 |
| 集群里有 SA，但 chart 里 `serviceAccount.create=false` | 确认该名字的 SA 确实存在；不存在就补建或改引用 |
| 只是"看着不顺眼" | 记住 release 名 → 资源名的映射规则；**不要为了好看改名字**，改名成本远高于收益 |

---

## 4. Checklist

- [ ] `helm template` 渲染出的 SA 名里是否已带前缀？（决定性第一步）
- [ ] 名字是否随 `.Release.Name` 变化？（`rel-a` vs `rel-b` 对比）
- [ ] `templates/_helpers.tpl` 的 `fullname` 定义是什么？
- [ ] `values.yaml` 里 `fullnameOverride` / `nameOverride` / `serviceAccount.name` 是什么？
- [ ] SA 的 `metadata.name` 与所有 `spec.template.spec.serviceAccountName` **是否同源**？
- [ ] `helm get manifest` 里的 SA 名 == 当前渲染的 SA 名吗？
- [ ] 集群里有没有"两份 SA"？Deployment 现在指向哪一个？
- [ ] 新 SA 上有 `imagePullSecrets` 吗？有云身份 / sidecar 注入注解吗？
- [ ] RoleBinding / ClusterRoleBinding 的 subjects 绑的是哪个 SA？
- [ ] 云侧（RAM 角色 / Workload Identity / IRSA）的映射更新了吗？
- [ ] 旧 SA 的删除计划与保留期（`helm.sh/resource-policy: keep`）？

---

## 5. 相关文档

- [04-chart-fidelity.md](04-chart-fidelity.md)（chart 与线上逐字段对齐；名字与 SA 属性都属于对齐范围）
- [01-scenario-and-error-model.md](01-scenario-and-error-model.md)（Helm 的 manifest / release 记录模型）
- [07-risks-and-pitfalls.md](07-risks-and-pitfalls.md)（静默失败清单）
- [02-take-ownership.md](02-take-ownership.md)（接管时如何避免出现两份对象）