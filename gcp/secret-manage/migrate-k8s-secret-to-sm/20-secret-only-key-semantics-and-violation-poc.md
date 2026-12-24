# 20 · "Secret 只是一个 key / 只是 mapping" 吗？—— 官方迁移配置（provider: gke + SecretSync）下的 violation 重估

> **文档性质**：一次**独立探索 + POC 设计记录**（**第 2 版**）。第 1 版问的是"迁到 GSM 后 K8s Secret 是不是只剩一个 key"；本版把基线换成你实际要用的**官方迁移路径**——把 `SecretProviderClass` 的 `provider` 从 `gcp` 改成 `gke`，再建一个 `SecretSync`——并把问题收敛成一句可判定的话：**"在这套配置下，violation 到底有没有被 fix？"**
> **核对时间**：2026-12-24（第 2 版）
> **版本基准**：Istio `1.31+` · Gateway API `v1.5.0+`（ListenerSet Standard channel）· **GKE `1.33+`**（Secret Sync 最低版本）· GKE Secret Manager add-on / Secret Sync
> **与 [17 号](17-gateway-listenerset-cert-source-and-secret-manager.md) / [18 号](18-gateway-listenerset-cert-source-and-secret-manager.md) / [19 号](19-gateway-listenserset-gsm-switchover-guide.md) 的分工**：17 号回答"读端为什么只能认 K8s Secret"；19 号回答"Secret Sync 具体怎么切"（落地手册）；**本文回答"切完之后，合规口径怎么判"**。
> **与本目录 ADR 的关系**：[ADR-004](adr/ADR-004-secret-sync-transitional-bridge.md) 已把 Secret Sync 定性为"**过渡桥梁，不可作为 violation 关闭依据**"。本文不推翻该 ADR，而是**把它落到具体场景**：在 19 号的 Gateway / ListenerSet TLS 切换上，"mapping 论据"在哪些条款上成立、在哪些条款上不成立，以及要交什么材料。
> **本版相对第 1 版的实质变化**：
> 1. 基线从"泛泛的 Secret Sync"换成**官方迁移配置**（含 `provider: gcp → gke` 这一步的真实含义与副作用）；
> 2. 新增 **§2 逐节点 key/value 归属表**——"评估对应的 key 或者 value"在这里被拆成 6 个节点逐个判定；
> 3. 新增 **§3「mapping 能否作为豁免理由」的四条件判定**——把"只是 mapping，所以不会有 violation"拆成可被合规方逐条接受或驳回的四个条件；
> 4. 新增 **§4 迁移前 / 迁移后 violation 对照**——明确区分"这次迁移真正 fix 掉的"与"没有被 fix 的"；
> 5. POC 改为**迁移前后对照实验**（A0 基线 → A1 迁移后），可直接支撑豁免或整改工单。
> **证据分级**：`【官方】` 官方文档原文可查 · `【规范】` Gateway API / Kubernetes API 规范 · `【推断】` 依据工作原理推断、**未**找到官方出处 · `【待验证】` 必须在测试集群实测。

---

## 0. TL;DR

| # | 问题 | 结论 | 依据 |
|---|------|------|------|
| Q1 | 你说的"这套配置下 violation 是不是已经 fix 了"？ | **部分 fix**：管理面 / 审计面 / 静态凭据类通常可主张已 fix；**"集群内不得存在承载私钥的 Secret 对象"这一类没有 fix** | §4 对照表 |
| Q2 | "它只是一种 mapping 关系"这个说法对吗？ | **对，但只对链路的前半段**：`SecretProviderClass` 与 `SecretSync` 都是纯映射；但控制器会造出一个**真实 Secret 对象**，value 在那一步被**物化**进 etcd | 官方原句，§2.3 |
| Q3 | "真正的取值还是要走我的 GCP Secret Manager"对吗？ | **只在同步那一刻成立**；运行时 Envoy 读的是 **etcd 里的副本**，不再回源 GSM（只有轮换时控制器才回源） | §2.4 时间轴 |
| Q4 | 哪个节点是"物化点"？ | 只有 1 个：**SecretSync 控制器写出的那个 K8s Secret** | §2.2 / §2.3 |
| Q5 | `provider: gcp → gke` 这一步改的是什么？ | 改的是**驱动由谁托管、鉴权走谁**（GKE 托管 provider + Workload Identity）；**不改变**"同步产物是真实 Secret"这一事实 | §1.3 |
| Q6 | 这条迁移路径会不会让暴露面变大？ | **可能会**：同一个 SPC 若仍被 Pod 挂载，文件形态（内存卷）与 Secret 形态（etcd）会**同时存在** | §1.4 / §4.3 ⑥ |
| Q7 | 照抄官方示例的 `versions/2` 行不行？ | **不建议**：固定版本号不会自动轮换，会在集群里留下**过期私钥副本**——这本身就是一类新的 violation 风险 | §1.2 注 / 19 号 §7.2 ② |
| Q8 | 怎么把"只是 mapping"论证变成能过审的材料？ | 四条件 + 证据包 + 反例自查（§3 / §4.3），再按 §5 做迁移前后对照 POC | §3–§5 |

### 0.1 一句话回答你的顾虑

> **你的直觉方向是对的，但落点差一格。**
>
> `provider: gke` + `SecretSync` 确实把 **权威存储位置**搬到了 GSM，把 K8s 侧的 Secret 变成**由控制器托管、随 GSM 版本自动更新的派生产物**——
> 这确实**消灭了"人工维护的静态私钥"这一类 violation**（这是本次迁移最大的合规收益）。
> 但它**没有消灭"etcd 里存在承载私钥明文的 Secret 对象"这一事实**：
> 官方文档写得很直白，同步控制器会 "creates a Kubernetes Secret ... This secret contains the data mapped from Secret Manager"。
>
> 所以结论不是"有 / 没有 violation"，而是：**你的论证在"管理面"成立，在"存储面"不成立**——分界线就写在规则条文的原话里（§3.3、§4.2）。

### 0.2 结论分三层

1. **形态层（技术事实，不容商量）**：这套配置 = **副本形态**。value 的物化点是 K8s Secret 对象，运行时取值走 etcd。**"只是 mapping"只在 SPC / SecretSync 两个对象上成立。**
2. **规则层（可判定）**：是否命中 violation **取决于规则条文写的是"管理面"还是"存储面"**。→ §3 把条文拆成 4 类条款，§4 给出对照。
3. **流程层（可交付）**：无论结论如何，**A0→A1 迁移前后对照 POC + 证据包**是把结论钉死的唯一方式 → §5。

---

## 1. 基线配置：官方迁移路径，以及它在 19 号场景里的落地形态

### 1.1 官方迁移三步（原样引）

来源：Secret Manager → *Sync Kubernetes secrets*（docs.cloud.google.com/secret-manager/docs/sync-k8-secrets，"从现有 Secret Store CSI 驱动程序安装进行迁移"小节，`【官方】`）：

> "如果您要从现有的 Secret Store CSI 驱动程序安装进行迁移，请按照以下步骤操作：将 `SecretProviderClass` 中的 `provider` 字段从 `gcp` 更新为 `gke`。"

官方示例（`【官方】`）：

```yaml
apiVersion: secrets-store.csi.x-k8s.io/v1
kind: SecretProviderClass
metadata:
  name: app-secrets-gke
spec:
  provider: gke
  parameters:
    secrets: |
      -   resourceName: "projects/87654321/secrets/api-key-secret/versions/2"
          path: "good1.txt"
```

> "创建 `SecretSync` 资源。使用以下示例配置："

```yaml
apiVersion: secret-sync.gke.io/v1
kind: SecretSync
metadata:
  name: my-kube-secret
  namespace: NAMESPACE
spec:
  serviceAccountName: KSA_NAME
  secretProviderClassName: my-app-secrets
  secretObject:
    type: Opaque # Or other Kubernetes Secret types
    data:
      -   sourcePath: "my-secret.txt"
          targetKey: "USERNAME"
      -   sourcePath: "another-secret.txt"
          targetKey: "PASSWORD"
```

**这段官方示例本身就是你要的"mapping 形态"的最小骨架**：

| 片段 | 角色 | 里面有没有凭据 |
|---|---|---|
| `provider: gke` | 换用 GKE 托管的 CSI provider | ❌ 无 |
| `SecretProviderClass` 的 `resourceName` + `path` | **纯 key**（指向 GSM 的哪个版本 / 哪个别名） | ❌ 无 |
| `SecretSync.secretObject.data[]` 的 `sourcePath → targetKey` | **纯映射规则** | ❌ 无 |
| 控制器据此造出的 K8s Secret | **产物** | ✅ **有，value 本体** |

### 1.2 迁移到 Gateway / ListenerSet TLS：19 号场景的 YAML 变体

官方示例是给**应用 secret** 用的（`Opaque` + `USERNAME`/`PASSWORD`）。19 号的 TLS 场景要换成 `kubernetes.io/tls` 与 `tls.crt`/`tls.key`：

```yaml
apiVersion: secrets-store.csi.x-k8s.io/v1
kind: SecretProviderClass
metadata:
  name: gateway-tls
  namespace: gateway-system
spec:
  provider: gke          # ← 迁移第 1 步：gcp → gke
  parameters:
    secrets: |
      - resourceName: "projects/example-project/secrets/gateway-tls-cert/versions/latest"
        path: "tls.crt"
      - resourceName: "projects/example-project/secrets/gateway-tls-key/versions/latest"
        path: "tls.key"
---
apiVersion: secret-sync.gke.io/v1
kind: SecretSync
metadata:
  name: gateway-tls
  namespace: gateway-system
spec:
  serviceAccountName: gsm-sync
  secretProviderClassName: gateway-tls
  secretObject:
    type: kubernetes.io/tls      # ← Gateway API 要求这个类型（19 号 §7.2 ① 待验证）
    data:
      - sourcePath: "tls.crt"
        targetKey: "tls.crt"
      - sourcePath: "tls.key"
        targetKey: "tls.key"
```

Gateway / ListenerSet 侧**一行不用改**（19 号 §2.3）：仍然 `certificateRefs` 指向这个被同步出来的 Secret。

> ⚠️ **两个必须改的地方（别照抄官方示例）**：
> ① `type` 要写 `kubernetes.io/tls`（官方示例的 `Opaque` 不满足 Gateway API）；
> ② `resourceName` **不要写死 `versions/2`** —— 固定版本号不会自动轮换（19 号 §7.2 ②），结果是集群里长期躺着一份**过期私钥副本**，这恰好制造出"过期凭据 / 孤儿私钥"这一类新的 violation 风险。要么用 `latest`（待验证），要么固定版本 + 定期改 SPC。

### 1.3 `provider: gcp → gke` 这一步到底改了什么

| 维度 | 迁移前（自装 CSI driver，`provider: gcp`） | 迁移后（`provider: gke`） | 对 violation 的影响 |
|---|---|---|---|
| 驱动由谁运行 | 自己部署的 Secrets Store CSI Driver + GCP provider | **GKE 托管**的 Secret Manager add-on provider | 托管化本身是合规加分项（组件生命周期、补丁、审计归 Google） |
| 鉴权方式 | 常见为 SA key / 节点上的凭据 | **Workload Identity**（KSA 绑 IAM，无长期密钥） | **去掉了一类"长期静态凭据"** → 对应 violation 可主张已 fix |
| 同步行为 | 仅"挂载成文件"（引用形态） | 挂载 + **新增 `SecretSync` → 生成真实 K8s Secret（副本形态）** | **存储面暴露面变大**（若仍挂载，同一份材料同时进内存卷与 etcd） |
| value 的权威源 | 若 Pod 里再挂 GSM，则 GSM 权威 | GSM 权威（复制/同步而来） | 权威源唯一 → 利于"唯一事实源"类条款 |
| 是否影响"Secret 是副本" | 挂载形态不是副本 | **仍然是副本** | ❗**这一步不改变"value 物化进 etcd"的事实** |

> 📌 **一句话**：`provider: gcp → gke` 改的是**运维与鉴权面**（托管化、WIF、去掉长期密钥），**不是**"value 只在 GSM"这件事。
> 真正让 value 物化进 etcd 的是**新建 `SecretSync`** 这一步。

### 1.4 迁移前后系统状态对照（做暴露面盘点用）

| 项 | A0 · 迁移前 | A1 · 迁移后 |
|---|---|---|
| SPC | `provider: gcp`（自装 driver 消费） | `provider: gke`（GKE 托管 provider 消费） |
| 产物 | Pod 内**文件**（内存卷，引用形态） | 文件（若有 Pod 挂载）**+ K8s Secret 对象**（副本形态） |
| K8s Secret 里有没有私钥明文 | ❌ 无（除非原来还有别的手工 Secret） | ✅ **有**（base64，不是加密） |
| etcd 里有没有私钥 | ❌ 无 | ✅ **有**（GKE 默认静态加密；开应用层加密则是密文） |
| 谁能读到私钥 | 能进 Pod / 能读节点的人 | 上面这些 + **任何对该 Secret 有 `get` 权限的主体** |
| 轮换 | 靠 driver 重新挂载（Pod 侧） | 控制器按 `--secret-sync-rotation-interval` 轮询更新 Secret（**默认 2 分钟**） |
| 审计 | GSM 访问日志 | GSM 访问日志 + K8s 审计日志（谁读了 Secret） |
| 生命周期 | 随 Pod 消亡 | **Secret 独立于 Pod 存在**（删除 SecretSync / SPC 后是否清理 = **【待验证】**） |

> ⚠️ **最容易被忽略的一条**：迁移后 Secret **不再随 Pod 消亡**。它会成为一个**集群级常驻副本**——这正是合规扫描器最容易抓到的对象。

---

## 2. 逐节点评估 key / value（"评估对应的 key 或者 value"）

### 2.1 迁移后这条链共有 6 个节点

```
(1) GSM secret + version            ← 权威源，value 的唯一"原件"
        │  resourceName = projects/<pid>/secrets/<name>/versions/<v>
        ▼
(2) SecretProviderClass              ← 纯 key（只有 resourceName + path）
        │  path = tls.crt / tls.key
        ▼
(3) SecretSync.secretObject.data[]   ← 纯映射规则（sourcePath → targetKey）
        │  ★ 控制器的读权限边界 = serviceAccountName
        ▼
(4) K8s Secret (type: kubernetes.io/tls)  ← ★★ 物化点：value 在这里被写进 etcd
        │  data["tls.crt"], data["tls.key"]（base64）
        ▼
(5) Gateway / ListenerSet certificateRefs  ← 指针（只写 name/kind/group）
        │  istiod 读 (4)，转成 SDS
        ▼
(6) Envoy 进程内存里的证书/私钥        ← 运行态副本（进程内存）
```

### 2.2 六个节点逐个判定：key 是什么、value 是什么、value 落不落 etcd

| # | 节点 | "key"（指针 / 名字） | "value"（私钥材料本体） | value 在 etcd 吗 | 形态 |
|---|---|---|---|---|---|
| 1 | GSM secret version | `projects/<pid>/secrets/<name>/versions/<v>` | **有（原件）** | ❌（在 Google 侧） | 权威源 |
| 2 | SecretProviderClass | `resourceName` + `path` | **无** | ❌ | **纯 key** ✅ |
| 3 | SecretSync | `sourcePath` → `targetKey` | **无** | ❌ | **纯映射** ✅ |
| 4 | K8s Secret | key 名 `tls.crt` / `tls.key` | **有（明文 base64）** | ✅ | **副本** ❌ |
| 5 | certificateRefs | `name` / `kind` / `group` | 无 | ❌ | 指针 |
| 6 | Envoy 进程内存 | SDS resource 名 | 有（明文） | ❌（内存） | 运行态副本 |

> 📌 **你的直觉在节点 2、3、5 上字面成立，在节点 1、4、6 上不成立。**
> 你担心的"会不会还有 violation"，**全部集中在节点 4**（K8s Secret 对象）——因为扫描器看到的就是它。

### 2.3 "映射关系"论证的精确边界：物化点只有 1 个

官方原句（Secret Sync 文档，`【官方】`）：

> "The synchronization controller **creates a Kubernetes Secret** in the specified namespace. This secret **contains the data mapped from Secret Manager**."

这句话把话说死了：**"mapped from Secret Manager" 描述的是数据来源，不是数据形态。**
映射的结果是一个**新对象**，对象里装的是 **value 本体**。

所以严谨的表述是：

| 说法 | 对不对 |
|---|---|
| "配置里只有映射关系，没有凭据" | ✅ **对**（SPC / SecretSync / certificateRefs 三个文件里确实没有任何凭据） |
| "集群里只有映射关系" | ❌ **不对**（节点 4 是被映射出来的 value 本体） |
| "value 只存在于 GSM" | ❌ **不对**（同步那一刻起，etcd 里就有一份；运行时读的是它） |
| "这套配置把凭据管理收敛到 GSM" | ✅ **对**（这是它真正的价值，也是 §3 的论证基础） |

### 2.4 时间轴：value 什么时候被物化，运行时到底从哪儿取值

| 时刻 | 发生了什么 | value 在哪 |
|---|---|---|
| t0 | `kubectl apply` SPC + SecretSync | 集群里**还没有** value（两个 YAML 都是纯 key） |
| t1 | 控制器用 KSA 身份访问 GSM、拉取版本内容 | **物化瞬间**：value 从 GSM 写进 etcd |
| t2 | 控制器比对哈希，无变化不写 | etcd 里是 t1 的那份 |
| t3 | istiod 读 Secret → SDS → Envoy | Envoy 内存里是 etcd 那份的**拷贝** |
| t4 | GSM 上轮换出新版本 | 控制器在下一个轮询间隔（默认 2 分钟）把新 value 写进 etcd |
| t5 | Envoy 是否换上 | **取决于消费方自行 reload**（19 号 §6 第 3/5 步指纹比对才能证明） |

> ❗ **一个必须纠正的直觉**："真正的取值还是要走我的 GCP Secret Manager" —— **只在 t1 成立**。
> t2 之后到下一次轮换之前，**所有读取都发生在 etcd / 内存里，不会再回源 GSM**。
> 这意味着：**"数据来源在 GSM" ≠ "数据在使用时不落在集群"**。合规扫描器也正是沿着 t3 这条路把内容读出来的。

### 2.5 本配置下的形态判定

| 形态 | 本次迁移配置是否属于 | 说明 |
|---|---|---|
| 副本（Copy） | ✅ **是**（就 Gateway TLS 而言） | 节点 4 是真实 Secret 对象 |
| 引用（Reference） | ⚠️ **部分是**（仅当 Pod 仍通过 CSI 挂载读同一份材料时） | 文件形态与 Secret 形态**并存** |
| 外置（集群外终止 TLS） | ❌ 不是 | 不在本次范围内 |

**对照官方对 add-on 的定性（`【官方】`）**：

> "Recommendation: The secret synchronization feature is an **alternative** to the Secret Manager add-on, which **mounts secrets as in-memory files directly into your Pods**. Use the Secret Manager add-on whenever your application supports it, because it is a **more secure method** to access secrets from Secret Manager in GKE."

官方自己把**挂载成文件**称为"更安全的方法"，把 Secret Sync 定位为 **alternative（替代方案）**，不是"零副本方案"。
→ **在官方口径里，"只挂载不落 etcd"和"用 Secret Sync 落一个 Secret"是两条不同安全等级的路线**，不能把后者说成前者。

---

## 3. "只是 mapping，所以不会有 violation" —— 这个论证要成立，必须同时满足四个条件

### 3.1 四条件（缺一条，论证就塌一半）

| # | 条件 | 为什么是它 | 不满足会怎样 |
|---|---|---|---|
| **C1 权威源唯一** | 同一份材料的**唯一原件**在 GSM；集群里没有第二份人工维护的来源 | mapping 论证的**前提** | 只要还有一份 CI 推送 / 手工 apply 的 Secret，"映射"就只是多了一个来源 |
| **C2 产物托管** | 目标 Secret **由控制器创建与更新**，人不直接写它 | 决定"这不是静态凭据" | 人工 `kubectl create secret` / `kubectl patch` 会让控制器下次同步覆盖，但**中间窗口里存在非托管副本**（且可能被扫到） |
| **C3 轮换闭环** | GSM 版本更新 → 控制器自动更新 Secret → 消费方 reload | 决定"副本不会变成过期凭据" | 固定 `versions/2`、rotation 未开、Envoy 不 reload → 集群里长期是**过期私钥**（新的一类 violation） |
| **C4 审计可追溯** | 每次取 / 更新都能落到 GSM 访问日志 + K8s 审计日志 | 决定"可证明凭据来自受管源" | 无法举证时，扫描器只能按"存在即命中"处理 |

### 3.2 逐条件给证据与取证命令

| 条件 | 取证命令 / 证据 | 期望结果 |
|---|---|---|
| C1 | `kubectl -n gateway-system get secret -o json | jq -r '.items[] | select(.metadata.ownerReferences == null) | .metadata.namespace + "/" + .metadata.name'`；`kubectl -n gateway-system get spc gateway-tls -o yaml` | 只有 SecretSync 产出的 Secret 有 owner 引用；SPC 里**只有 resourceName** |
| C2 | `kubectl -n gateway-system get secret gateway-tls -o jsonpath='{.metadata.ownerReferences}'`；审计日志里"谁 create 过这个 Secret" | owner 是 SecretSync 控制器；无人工 create 记录 |
| C3 | 轮换一次 GSM 版本 → 观察 `resourceVersion` 变化 → 再对比 `openssl s_client` 抓到的指纹 | Secret 的 `resourceVersion` 前进；**数据面指纹也跟着变**（19 号 §6 第 3/5 步） |
| C4 | `gcloud logging read 'resource.type="secret_manager_secret"'`（访问日志）；K8s 审计日志里 Secret 的 get 记录 | 能证明"只有 SecretSync 的 KSA 在读 GSM" |

### 3.3 判定口径确认书（第 2 版：把规则**逐字**拆成 4 类条款）

> 这一节是全文最重要的一节。**"会不会有 violation"这个问题，只有条文原文能回答。**
> 把你手上的规则原文（哪怕只是截图里的措辞）按下面四类拆开，逐条打勾：

```
A. 主体范围条款：规则约束的对象是"人 / 团队 / CI"还是"集群 / 存储 / 对象"？
   A1 约束的是"人手工管理凭据"（如"禁止把密钥明文提交到代码库 / 配置仓库"）
   A2 约束的是"集群内存在承载凭据的 Secret 对象"
   A3 约束的是"存储层出现凭据明文 / 密文"（etcd 磁盘 / 备份 / 快照）

B. 内容条款：规则禁止的是"明文 PEM 出现在对象里"，还是"任何形态的凭据副本"？

C. 管理条款：规则是否要求"凭据由受管密钥系统下发、可轮换、可审计"？
   （若要求，则"mapping + 自动轮换 + 审计"就是加分项甚至唯一合规解）

D. 豁免机制：规则是否允许例外条款（exemption / waiver）？由谁批？有效期多久？
```

**判定速查**（按上表打勾组合）：

| 组合 | 结论 |
|---|---|
| A1 + C（管理面为主） | ✅ **本次迁移基本可以主张 violation 已 fix**（配合 §3.2 证据包） |
| A2 或 A3（存储面为主） | ❌ **未 fix**；只能靠：应用层加密（只对 A3 的"磁盘明文"部分有效）+ 收紧 RBAC + 走豁免流程 |
| A + B（内容形态） | ❌ **未 fix**：Secret 里有 base64 的 PEM（扫描器解出来就是私钥） |
| A2 + D（有豁免机制） | ⚠️ **可走豁免**：把"SecretSync 产出的受控副本"登记为豁免项，附 §3.2 证据 + 加密 + RBAC 收紧 + 到期复审 |

### 3.4 口径 × 迁移后配置 的命中矩阵

| 规则类别 | A0 · 迁移前（CSI 挂载 / 自管 Secret） | A1 · 迁移后（provider: gke + SecretSync） | 变化 |
|---|---|---|---|
| A1 人工管理凭据 | 挂载形态无命中；自管 Secret 命中 | ✅ 不命中 | **改善** |
| C 受管下发 / 轮换 / 审计 | 挂载形态部分满足（无自动轮换则不满足） | ✅ 满足（需 C3 成立） | **改善** |
| A2 存在承载凭据的 Secret 对象 | 挂载形态不命中；自管 Secret 命中 | ❌ **命中** | **恶化**（若原先是挂载形态） |
| A3 存储层明文 | 挂载形态不命中 | ❌ 命中（默认静态加密 → 密文；开应用层加密后仍是密文） | **恶化** |
| B 内容形态（PEM 特征） | 挂载形态不命中 | ❌ 命中 | **恶化** |
| 过期 / 孤儿凭据 | ⚠️ 风险 | ⚠️ 风险（需 C3 + 清理策略） | 需靠 C3 消除 |

> **读法**：这次迁移在**管理面 / 审计面是净收益**，在**存储面 / 内容面是净负债**。
> 一次迁移同时把这两面都动到，所以**必须先拿到条文（§3.3）再动手**，否则做完才发现走错面。

---

## 4. 迁移前 / 迁移后：哪些 violation 被 fix，哪些没有

### 4.1 对照表（可直接贴工单）

| # | violation 类型（常见命名） | 迁移前 | 迁移后 | 说明 |
|---|---|---|---|---|
| 1 | 静态凭据 / 硬编码密钥 | ✅ 已消除 | ✅ 已消除 | GSM 存原件 |
| 2 | 凭据明文出现在代码库 / CI 变量 / 配置仓库 | ✅ 已消除 | ✅ 已消除 | CI 不再推送私钥 |
| 3 | 凭据缺少轮换 / 到期未更新 | ❌ 命中 | ✅ **已 fix**（若 C3 成立） | 控制器自动跟随 GSM 版本 |
| 4 | 凭据缺少审计追溯（不知道谁在用） | ❌ 命中 | ✅ **已 fix**（若 C4 成立） | GSM 访问日志 + K8s 审计日志 |
| 5 | K8s Secret 中存在承载私钥的对象 | ❌（挂载形态） | ❌ **仍命中** | **物化点无法回避** |
| 6 | 私钥明文可被 RBAC 主体读取 | ❌（挂载形态） | ❌ **仍命中**（且多了 Secret 这一条路径） | 需收紧 RBAC + 加密 |
| 7 | etcd / 备份中出现凭据 | ❌（挂载形态） | ❌ **仍命中**（默认静态加密 → 密文；开应用层加密后仍是密文） | 口径细分见 §3.3 A3 |
| 8 | 长期静态服务账号密钥（SA key） | ❌ 命中 | ✅ **已 fix**（改用 WIF，无 SA key） | `provider: gke` 的附带收益 |
| 9 | 过期私钥 / 孤儿私钥残留 | ⚠️ 风险 | ⚠️ 风险（需 C3 + 清理策略） | 见 §4.3 反例 ③④⑤ |

> 📌 第 3 / 4 / 8 条是这次迁移**真正的合规收益**，第 5 / 6 / 7 条是**它带进来的新暴露面**。
> 材料里必须**两条一起写**：只写前者会被追问"那 etcd 里那份呢"，只写后者会被认为"迁移没意义"。

### 4.2 规则原话 → 判定（三个典型模板）

| 规则原话模板 | 判定 | 依据 |
|---|---|---|
| "凭据不得以明文形式存储于集群或配置文件中；必须由受管密钥系统（KMS / HSM / GSM）下发并可审计" | ✅ **基本满足**——`SecretSync` 是受管系统下发的**派生产物**；需附 §3.2 证据 + "人工不得直接写该 Secret"的约束 | C1 / C2 / C4 |
| "集群内不得存在包含私钥材料的 Kubernetes Secret" | ❌ **不满足**，且**无法通过配置绕过**（API 契约限制）；只能走豁免或改架构（17 号路径 C） | §2.3 + 19 号 §0.1 + ADR-004 |
| "私钥不得落 etcd；必须以文件挂载方式注入" | ❌ **不满足**——但这是**add-on 形态**的要求，Secret Sync 官方自己说两者是 alternative；此时要么改口径，要么退回挂载形态（并放弃 Gateway API 证书引用） | §2.5 官方原文 |

### 4.3 反例清单：会让"只是 mapping"论证崩塌的 8 个场景

> 提交材料前逐条自查；命中任何一条，论证不成立。

| # | 反例 | 后果 | 自查命令 |
|---|---|---|---|
| ① | 集群里还存在**同名或同源的旧手工 Secret**（迁移前留下的） | "唯一权威源"被打破，扫描器照样命中 | `kubectl get secret -A -o json | jq -r '.items[] | select(.metadata.ownerReferences == null) | .metadata.namespace + "/" + .metadata.name'` |
| ② | 有人**手工 `kubectl apply` / `patch` 过** SecretSync 产出的 Secret | 变成非托管副本，且内容可能与 GSM 不一致 | K8s 审计日志查 `verb=patch/update` on `resource=secrets` |
| ③ | SPC 里写死 `versions/N` 且不再更新 | 副本永远停在旧版本 → 过期私钥 violation | `kubectl get spc -A -o yaml | grep resourceName` |
| ④ | 集群开了 `--enable-secret-sync` 但**没开 rotation** | 副本永不更新 | `gcloud container clusters describe` 看 `rotationConfig` |
| ⑤ | 删除 SecretSync / SPC 后**遗留孤儿 Secret** | 集群里留下无人维护的私钥 | `kubectl get secretsync -A` 与 `kubectl get secret -A` 做 owner 对账 |
| ⑥ | 同一个 SPC **既被 Pod 挂载、又被 SecretSync 同步** | 同一份材料同时出现在内存卷与 etcd → **暴露面扩大**（A0 不命中 → A1 命中） | `kubectl get pod -A -o yaml | grep secretProviderClass` 与 SPC 名字对账 |
| ⑦ | KSA 的 IAM 过宽（`*` 或 `secretmanager.admin`） | mapping 论证被"这个身份能读所有 secret"打脸 | `gcloud secrets list` + IAM policy 复核 |
| ⑧ | 应用层加密未开 + 有人有节点 / etcd 备份访问权 | A3 类条款命中 | GKE 集群详情里的加密配置 + 备份策略评审 |

---

## 5. POC 设计（迁移前后对照）

### 5.1 POC 要证明什么 / 不证明什么

| | 内容 |
|---|---|
| **要证明** | 同一份材料，在 **A0（迁移前）** 与 **A1（迁移后）** 下，各条 violation 条款的命中状态发生了什么变化；并附**可复核的证据** |
| **要证明（次要）** | Istio（CSM）消费 SecretSync 产出的 Secret 可用，且**轮换能真正生效**（指纹级验证） |
| **不证明** | "技术上能不能只存 key 不存 value" —— 那条已被证伪（§2.3）；也不试图用 POC 改写条文 |
| **不证明** | 自研 SDS 适配器可行性（17 号路径 B，独立立项） |

> 📌 **POC 的成功标准不是"零命中"，而是"命中项的变化被解释清楚、且有证据"。**
> 迁移后 A1 仍命中 5/6/7 三条是**预期结果**，不写进材料反而会被追问。

### 5.2 实验设计

| 臂 | 内容 | 目的 |
|---|---|---|
| **A0 基线** | 现状形态：自管 Secret（CI 推送 base64）或 CSI 挂载 | 给出"迁移前"的扫描基线与命中项清单 |
| **A1 迁移后** | `provider: gke` + `SecretSync`（§1.2 的 YAML） | 给出"迁移后"的命中项清单 |
| **A1' 迁移后 + 加固** | 再叠加：应用层加密（KMS）+ 收紧 RBAC + 开 rotation | 证明"存储面条款能缓解到什么程度" |
| **B 对照** | 同一个 SPC 继续被 Pod 挂载 | 证伪"迁移不会扩大暴露面"这一说法（§4.3 ⑥） |

环境：临时 GKE 集群 **1.33+**（建议 1.35+），命名空间 `example-project`；GSM 建 `example-tls-cert` / `example-tls-key`（同 region）；KSA `example-sync-sa` 绑 `roles/secretmanager.secretAccessor`（最小权限）。

### 5.3 A1 关键验证命令

```bash
# ① 同步产物存在（节点 4 物化点）
kubectl -n example-project get secret example-tls -o name
kubectl -n example-project get secret example-tls -o jsonpath='{.type}{" "}{.metadata.ownerReferences}{"\n"}'

# ② 内容形态：确实是私钥（这决定了口径 2 类条款命中）
kubectl -n example-project get secret example-tls \
  -o jsonpath='{.data.tls\.key}' | base64 -d | head -1
# 期望输出：-----BEGIN PRIVATE KEY-----

# ③ 纯 key 证据：SPC 里只有指针
kubectl -n example-project get secretproviderclass example-tls-spc -o yaml

# ④ 只有控制器在写、只有它在读（RBAC）
kubectl auth can-i get secret/example-tls -n example-project \
  --as=system:serviceaccount:example-project:example-sync-sa
kubectl auth can-i list secrets -n example-project

# ⑤ 轮换闭环（C3）：GSM 加版本 → 观察 resourceVersion → 比对数据面指纹
kubectl -n example-project get secret example-tls -o jsonpath='{.metadata.resourceVersion}{"\n"}'
# 等 2~3 分钟（默认轮询 2 分钟）后再看；再对比 19 号 §6 第 3 / 5 步的指纹

# ⑥ 扫描器取证（沿用本仓库脚本）
bash scripts/00-inventory-k8s-secrets.sh
bash scripts/09-violation-triage.sh   # 产出 violation-hits.csv
```

### 5.4 对照取证与结论模板（可直接贴工单）

```markdown
## 迁移前后 violation 对照结论（GSM Secret Sync，provider: gke）

- 日期：____ ；集群：GKE ____ ；Istio/CSM ____
- 规则原文引用：____________________（贴条文）
- 判定口径拆解（§3.3）：A1 ____ A2 ____ A3 ____ B ____ C ____ D ____
- 四条件自查（§3.1）：C1 ____ C2 ____ C3 ____ C4 ____

| 条款 | A0 迁移前 | A1 迁移后 | A1' 加固后 | 证据 |
|---|---|---|---|---|
| A1 人工管理凭据 | | | | |
| A2 存在承载私钥的 Secret | | | | |
| A3 存储层明文 | | | | |
| B 内容形态 | | | | |
| C 受管下发 / 轮换 / 审计 | | | | |

结论：
[ ] 管理面条款（A1 / C）已由本次迁移 fix，附 §3.2 证据包
[ ] 存储面条款（A2 / A3 / B）未 fix，已提交豁免申请（豁免编号 ____，到期 ____）
[ ] 若不接受豁免 → 需改架构（17 号路径 C：TLS 终止外置）

证据附件：
- violation-hits.csv（A0 / A1 / A1' 各一份）
- SecretSync yaml + SPC yaml（证明纯映射）
- K8s 审计日志（证明只有控制器在写）
- GSM 访问日志（证明 C4）
- 轮换前后指纹比对（证明 C3）
```

### 5.5 成本估计

| 项 | 估计 |
|---|---|
| 拿到书面口径（找合规方要条文并拆解） | **0.5–2 人日，是最大不确定性**（可能直接卡死整条路线） |
| A0 基线取证 | 0.5 人日 |
| A1 迁移后取证 + 轮换闭环验证 | 1 人日（轮换要等 ≥2 个轮询间隔） |
| A1' 加固（应用层加密 + RBAC 收敛） | 1–2 人日（加密改造另计） |
| B 对照臂 | 0.25 人日 |
| 报告 + 评审 | 0.5 人日 |

> **POC 本体 2–3 人日**；真正的成本在"拿到条文口径"与"豁免评审"。

---

## 6. 待验证清单（本文明确没有证据的部分）

| # | 待验证项 | 为什么重要 | 怎么验 |
|---|---|---|---|
| 1 | 规则条文的**原文与适用范围**（尤其 A2 / A3 是否绝对） | 决定本文结论是"已 fix"还是"需豁免" | 找合规方书面确认（§3.3） |
| 2 | `secretObject.type` 是否接受 `kubernetes.io/tls` | Gateway API 要求该类型；不认则整条路不通 | 建测试 SecretSync，看 `.type`（19 号 §7.2 ①） |
| 3 | `resourceName` 能否用 `versions/latest` | 决定轮换闭环 C3 能否成立 | 建 SPC 用 `latest`，观察是否跟随轮换（19 号 §7.2 ②） |
| 4 | istiod / Envoy 是否自动 reload 新证书 | 决定"轮换生效"的证据是否完整 | 轮换一次，比对 Secret 与数据面指纹（19 号 §6） |
| 5 | SecretSync 生成的 Secret 是否带 managed-by 标签 / 注解 | 决定扫描器能否用标签做**豁免规则**（这会大幅提升"mapping 论证"的可操作性） | `kubectl get secret -o yaml | grep -i managed` |
| 6 | 删除 SecretSync / SPC / GSM 版本后，Secret 是否被清理 | 决定是否产生**孤儿私钥**（§4.3 ⑤） | 测试集群逐个删除后对账 |
| 7 | `provider: gke` 在你们集群是否需要额外开启 add-on / 版本门槛 | 迁移第 1 步能否一次做完 | 集群 `addonsConfig` + 官方版本矩阵 |
| 8 | 同一 SPC 同时被挂载与同步时的实际暴露面 | 决定 §4.3 ⑥ 是理论风险还是现实风险 | 对账 Pod volumes 与 SPC 列表 |

---

## 7. 参考

**官方文档**

- Secret Sync for GKE（含"从现有 CSI 驱动迁移"小节）：<https://docs.cloud.google.com/secret-manager/docs/sync-k8-secrets>
- Secret Manager add-on（GKE）：<https://docs.cloud.google.com/secret-manager/docs/secret-manager-managed-csi-component>
- GKE 应用层加密：<https://cloud.google.com/kubernetes-engine/docs/how-to/encrypting-secrets>
- 上游 CSI driver README：<https://github.com/kubernetes-csi/secrets-store-csi-driver>

**本仓库相关文档**

| 文档 | 关系 |
|---|---|
| [17 号](17-gateway-listenerset-cert-source-and-secret-manager.md) | 读端为什么只能认 K8s Secret（三条路径） |
| [18 号](18-gateway-listenerset-cert-source-and-secret-manager.md) | 17 号的在线复核记录 |
| [19 号](19-gateway-listenserset-gsm-switchover-guide.md) | Secret Sync 落地手册（本文 §1.2 / §5.3 的完整操作） |
| [10 号](10-discovery-and-triage.md) | violation 命中定位与口径方法论 |
| [ADR-004](adr/ADR-004-secret-sync-transitional-bridge.md) | Secret Sync 的定位：过渡桥梁，不可作为 violation 关闭依据 |

---

## 8. 一页速记

```
Q: 官方迁移配置（provider: gcp → gke + SecretSync）是不是已经 fix 了 violation？
A: 部分 fix。
   管理面 / 审计面 / 静态凭据面：是（凭据收敛到 GSM、托管下发、自动轮换、可审计，顺带去掉 SA key）。
   存储面 / 内容面（"集群里存在承载私钥的 Secret 对象"）：否——
   官方原句 "creates a Kubernetes Secret ... contains the data mapped from Secret Manager"。

Q: "它只是一种 mapping 关系"这个论证对吗？
A: 对，但只对链路的前半段：
   GSM version(原件) → SPC(纯key) → SecretSync(纯映射) → ★K8s Secret(物化点, value 进 etcd)
   → certificateRefs(指针) → Envoy 内存。
   "配置里没有凭据" ✅ ；"集群里只有映射" ❌ ；"value 只在 GSM" ❌（t1 之后读取都走 etcd）。

Q: 那我该怎么写材料？
A: ① 先拿规则原文，拆成 A主体范围 / B内容 / C管理 / D豁免 四类条款；
   ② 按 C1权威源唯一 / C2产物托管 / C3轮换闭环 / C4审计可追溯 四条件取证；
   ③ 用 A0→A1 对照 POC 给出命中变化（预期：管理面转绿，存储面仍红）；
   ④ 存储面走豁免（登记为"SecretSync 受控副本" + 加密 + RBAC 收敛 + 到期复审），
      不接受豁免才考虑 17 号路径 C 把 TLS 终止外置。

Q: 最容易翻车的三件事？
A: ① 照抄官方示例的 versions/2（副本不轮换 → 过期私钥）；
   ② 同一 SPC 又挂载又同步（暴露面扩大）；
   ③ 没开 rotation / Envoy 不 reload（轮换没闭环，C3 不成立）。
```
