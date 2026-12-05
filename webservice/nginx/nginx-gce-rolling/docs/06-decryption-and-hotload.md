# 06 — 深度探索：加密的证书，如何解密之后还能被 nginx「动态加载」

> **本文是探索文档，不是实施方案。**
> 目标是把「证书在 bucket 里是密文 / 解密后要落到 /etc/pki/tls/certs/ / nginx 不能重启」
> 这三件事凑在一起的**核心逻辑**彻底想清楚。

---

## 0. 已确认的前提（来自需求方）

| # | 前提 | 影响 |
| --- | --- | --- |
| P1 | **平台级统一管控**，不做 per-team 的 KMS keyring；只有**一个 keyring / 一把 key** | IAM 与审计都是平台级一套，见 §4.4 |
| P2 | Bucket 里证书 **平铺**在根目录：`<NAME>.cer.en` / `<NAME>.key.en` | 对象名可由配置里的路径 basename 反推，见 §9.3 |
| P3 | GCE 实例上解密后的材料 **平铺**在 `/etc/pki/tls/certs/` | 运行时 TLS 目录不能随意重构，见 §5 |
| P4 | 配置由平台下发到 Bucket，实例每 5 分钟拉取 | 触发器天然是「轮询」，见 §7 |
| P5 | 每个 Team 一个 `server` 块 + 一对独立证书（SNI 分发） | reload 是全量的，一致性边界 = 整个配置树，见 §2.2 |

**核心问题（一句话）**：

> 一份「在 Bucket 里是密文、必须先解密才能用」的证书，
> 怎样才能在 **不重启 nginx、不重建实例** 的前提下被换上？

---

## 1. 先把问题拆成四个正交子问题

这是全文的骨架。绝大多数「证书动态更新」方案失败，都是因为只回答了第一个。

| 子问题 | 本质 | 失败时的症状 |
| --- | --- | --- |
| **Q1 在哪解密** | 明文从哪来 | 拿不到明文 |
| **Q2 明文放哪** | 路径与权限 | nginx 找不到文件 |
| **Q3 怎么换** | 原子性 | nginx 读到半个文件 / 混合版本 |
| **Q4 何时生效** | reload 触发 | 解密完了但客户端还是旧证书 |

> **常见误区**：以为「解密成功」就等于「证书已生效」。
> 在 nginx 上这两件事之间隔着 Q3 和 Q4。

---

## 2. nginx 的证书消费模型（必须先搞清楚的事实）

### 2.1 证书在「配置解析期」被读入内存

nginx master 进程启动时（或 reload 时）解析配置，遇到

```nginx
ssl_certificate     /etc/pki/tls/certs/team1.cer;
ssl_certificate_key /etc/pki/tls/private/team1.key;
```

会 **open + read + parse** 这两个文件，把证书和私钥装载进该 server 块的 `SSL_CTX`。

**推论**：worker 进程运行期 **不再需要这两个文件**。
→ 私钥可以是 `0600 root:root`，目录 `0700`，完全安全。
→ 也意味着「换文件」不会影响已在运行的 worker（它们内存里是旧证书）。

### 2.2 reload 会重读「全部」配置与「全部」证书

`nginx -s reload`（SIGHUP）时，master **重新解析整个配置树**，
因此 **所有** `ssl_certificate` 指向的文件都会被重新打开。

**推论（最重要的一条）**：

> **一次 reload 的一致性边界 = 整个配置树，不是「某个 team」。**

你不能只更新 team1 的证书而让 team2 保持「旧状态」——
只要 reload 发生，全世界看到的都是同一时刻的快照。

这直接解释了为什么 **「配置」和「证书」必须一起被切换**，而不是分别更新。

### 2.3 worker 继承 SSL_CTX，旧连接不受影响

reload 后：
- 新 worker 用新证书；
- 旧 worker 继续用旧证书，把手上已建立的连接处理完再退出；
- nginx 默认会等旧 worker 优雅退出（可配 `worker_shutdown_timeout`）。

**推论**：证书轮换对客户端是 **零感知** 的——这是热更新最有价值的地方。

### 2.4 nginx **不监听** 文件变化

改磁盘上的证书文件，对正在运行的 nginx **没有任何影响**，直到下一次 reload。

**推论**：**必须有「触发器」**。这是 Q4 存在的根本原因。

### 2.5 `nginx -t` 也会读证书

`nginx -t` 做的是完整的配置解析，所以它会真的去 open 那些证书文件。

**推论**：`nginx -t` 天然是一次「证书是否在位且可解析」的检查。
→ 它是提交前的天然闸门。
→ 但它的报错信息很笼统（`cannot load certificate`），
  区分不了「没解密出来」和「路径写错了」——所以需要 §2.6 之外的语义校验。

### 2.6 `nginx -t` 与 `reload` 的行为差异

| | `nginx -t` | `nginx -s reload` |
| --- | --- | --- |
| 读配置 | 是 | 是 |
| 读证书 | 是 | 是 |
| 读私钥 | 是 | 是 |
| 解析失败时 | 退出码非 0，**不碰运行中的进程** | master 保留旧配置继续服务，新 worker 不会启动 |

**推论**：把「校验」和「切换」拆成两步，中间任何一步失败都 **不会影响正在服务的进程**。
这是本方案敢做自动化的底气。

---

## 3. 由事实推出的四条硬约束

| # | 约束 | 原因 |
| --- | --- | --- |
| **C1** | 明文必须落成本地 **PEM 文件** | nginx 不支持从外部源（KMS / Secret Manager / gRPC）直接读证书 |
| **C2** | 解密完成 ≠ 生效，**必须触发一次 reload** | §2.4 nginx 不监听文件 |
| **C3** | 一致性边界 = **整个配置树** | §2.2 reload 全量重读 |
| **C4** | 替换必须 **原子** | nginx reload 时 open 的是路径，可能正好读到写了一半的文件 |

C1 值得展开：**唯一的出路是文件**。所以整个问题的本质就是
「**如何安全地把一个文件从『密文态』变成『明文态』并让 nginx 重新读到它**」。

---

## 4. Q1：解密放在哪

### 4.1 三种拓扑

#### T-A｜实例内解密（控制面只管密文）

```
平台:  上传  <NAME>.cer.en  (KMS envelope 密文)
              │
              ▼  GCS
实例:  agent 拉密文 → gcloud kms decrypt → 写本地 PEM → reload
```

#### T-B｜平台侧解密，明文入存储，实例拉明文

```
平台:  拉密文 → k8s 侧解密 → 明文写入 Secret Manager / GCS
              │
              ▼
实例:  agent 拉明文 → 写本地 PEM → reload
```

#### T-C｜平台侧解密，直接投递到实例

```
平台:  拉密文 → 解密 → 通过受认证通道（OS Login / IAP / 内部 API）推给实例
              │
              ▼
实例:  接收明文 → 写本地 PEM → reload
```

### 4.2 对比矩阵

| 维度 | T-A 实例内解密 | T-B 平台解密 + 拉明文 | T-C 平台解密 + 投递 |
| --- | --- | --- | --- |
| 明文是否落盘到存储 | **否**（只在实例内存/磁盘） | **是**（Secret Manager / GCS） | 否（只在通道里） |
| 实例是否需要 KMS 权限 | **是**（每台实例） | 否 | 否 |
| 权限爆炸半径 | = 整个 fleet（但只读、只解不解） | = 平台一个 SA | = 平台一个 SA |
| KMS 调用量 | fleet × 轮换次数 | 轮换次数 | 轮换次数 |
| 平台侧审计 | 每台实例一条 KMS 审计日志 | 集中 | 集中 |
| 离线自愈 | **强**（实例自己能拉能解） | 弱（依赖平台侧把明文发出去） | 弱 |
| 通道复杂度 | 无（就是 GCS） | 无 | **高**（要 per-instance 受认证通道） |
| 幂等/原子性实现 | 简单 | 简单 | 难（投递中断怎么办？） |
| 与 C3 的一致性边界 | 天然（一个 agent 一个事务） | 天然 | 天然，但多一个「投递未完成」状态 |

### 4.3 推荐：**T-A**

理由（按重要性排序）：

1. **明文永不出实例**。
   T-B 会让明文在 Secret Manager / GCS 里留一份 —— 那等于把
   「Bucket 里只有密文」这个安全属性给回了一半。
2. **爆炸半径并没有变大**。
   实例的 SA 只需要 `roles/cloudkms.cryptoKeyEscrowDecrypter`：
   **能解不能加、不能生成新版本、不能删 key**。
   拿到一个实例的 SA ≠ 拿到 key 的管理权，但它能读到明文 —— 这是 T-A 的固有代价。
3. **自愈能力最强**。
   实例重启 / 磁盘重建 / bucket 短暂不可达，都不影响它自己恢复。
4. **平台侧最简单**。
   平台只做一件事：发布一个不可变的 release。**没有下发、没有投递、没有重试队列。**

### 4.4 「只有一个 k8s / 一个 keyring」的约束如何落进来

前提 P1 说的是 **平台级一把 key**，这与 T-A 完全兼容，而且简化了：

| 设计问题 | 平台级单 key 的答案 |
| --- | --- |
| KMS 权限怎么配 | 一条 `cryptoKeyEscrowDecrypter` 绑给 agent 的 SA，全部 team 共用 |
| manifest 里要不要写 `kms_key` | **不要写**。用 agent 的默认 key 即可，manifest 保持纯粹 |
| 审计怎么追到 team | KMS 审计日志按 **实例** 维度；team 维度靠 agent 自己的结构化日志（带 `release_id` / `team`）关联 |
| 要不要 per-team keyring | **不需要**。前提 P1 已排除。爆炸半径用「只解不解」+ 审计 + 实例隔离来控制 |

> 结论：**不做 per-team keyring 是合理的**。
> 多一把 key 只会把 IAM、轮转、审计的复杂度乘以 team 数，
> 而并没有带来实质的安全收益（真正的边界是「谁能拿到明文」，不是「key 怎么分桶」）。
> 这一条已同步回 [docs/05-alternatives.md](05-alternatives.md) 与
> [docs/01-architecture.md](01-architecture.md) 的 ADR。

---

## 5. Q2：明文落在哪（路径命名空间）

### 5.1 硬约束

配置里写的是 **绝对路径**（例如 `/etc/pki/tls/certs/team1.cer`）。
配置文件是平台按模板批量生成的，**每改一次路径就是一次模板变更 + 全量配置重发**。

> 所以：**运行时路径应当尽量保持现状**（前提 P3：平铺在 `/etc/pki/tls/certs/`）。

### 5.2 三种「指针」策略

要让「路径不变」而内容能整体切换，只有 **symlink** 一条路。
粒度有三种：

#### P1｜整棵 `/etc/pki/tls` 换成一个 symlink

```
/etc/pki/tls  ->  /var/lib/nginx-dynamic/current/tls
```

- 优点：**一个** 指针，切换天然原子；目录结构完全由 release 决定。
- 缺点：**与发行版的 CA 信任库冲突**。
  RHEL 系上 `/etc/pki/tls/certs/ca-bundle.crt` 是指向
  `/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem` 的符号链接；
  整棵换掉之后，`update-ca-trust` 写进 release 目录，下一次切换就没了。

#### P2｜每个「动态目录」一个 symlink

```
/etc/pki/tls/certs    ->  current/tls/certs
/etc/pki/tls/private  ->  current/tls/private
```

- 优点：两个指针，够用；系统 CA 目录不受影响（前提是它不在 `certs/` 里）。
- 缺点：如果私钥今天也在 `certs/` 里（前提 P3 的字面读法），
  私钥会落在 0755 的目录里，权限模型就不好看了。

#### P3｜每个「文件」一个 symlink，全部指向 `current`

```
/etc/pki/tls/certs/team1.cer  ->  current/tls/certs/team1.cer
/etc/pki/tls/certs/team1.key  ->  current/tls/private/team1.key
```

- 优点：
  - **完全不碰**系统目录（CA bundle 原样留在原处）；
  - 指针指向 `current/...`，所以 **切换 `current` 一次 = 全部文件同时切换**（原子性等价于 P1/P2）；
  - 私钥和证书可以落在不同目录，权限各自独立；
  - 与前提 P3「平铺」完全兼容。
- 缺点：
  - 每个 team 两个符号链接（100 个 team = 200 个），需要维护；
  - **新增 team** 时要先建好符号链接（它会短暂悬空，但此刻还没有配置引用它，无害）。

### 5.3 小结与推荐

| 策略 | 原子性 | 碰系统目录 | 适配「平铺在 certs/」 | 复杂度 | 推荐 |
| --- | --- | --- | --- | --- | --- |
| P1 整棵树 | ✓ | **✗ 冲突** | ✓ | 最低 | ✗ |
| P2 每目录 | ✓ | 取决于该目录内容 | ✗ 私钥会暴露在 0755 目录 | 低 | △ |
| **P3 每文件** | **✓** | **✓ 不碰** | **✓** | 中（200 个 symlink） | **✓** |

**推荐 P3**，并配合：

- release 目录内保持 **`tls/` 子树镜像运行时布局**（`tls/certs/`、`tls/private/`），
  这样「文件放哪」由 release 自己决定，**不依赖 agent 对现状的假设**；
- agent 在做**依赖校验**时按「配置里引用的路径 → release 内对应文件」逐条核对，
  引用了但 release 里没有 → 直接拒绝切换（这就是 §2.5 缺的那层语义校验）。

---

## 6. Q3：怎么换（原子性）

### 6.1 策略 S1｜逐文件原子替换 + 一次 reload

```bash
# 1) 先写证书（临时文件 + rename，保证单文件原子）
write  /etc/pki/tls/certs/team1.cer.tmp ; mv -f /etc/pki/tls/certs/team1.cer.tmp /etc/pki/tls/certs/team1.cer
# 2) 再写配置
# 3) nginx -t ; 通过才 reload
```

### 6.2 策略 S2｜release 目录 + 指针整体切换

```
staging/  ->  写满整个 release（conf + tls）
releases/<id>/     （写完即冻结）
current -> releases/<id>      ← rename(2)，一次切换全部
nginx -t  ->  reload
```

### 6.3 关键洞察：nginx 把证书读进内存 ⇒ 磁盘上的混合态 **不直接影响客户端**

这一点值得单独强调，因为它会改变方案选型：

- nginx 解析配置时已经把证书 **读进内存**了（§2.1）；
- 磁盘上的文件此刻即使是「配置已新、证书还旧」的混合态，
  **正在服务的进程用的仍然是旧的、完整的、一致的快照**；
- 只有下一次 reload 才会把磁盘状态整体读进去。

所以：

> **磁盘混合态本身不是灾难，前提是「没有第二个 reload 触发器」在混合窗口里插一脚。**

### 6.4 因此 S1 在很多场景下也是够的（自愈论证）

假设 agent 是 **唯一的写入者** 和 **唯一的 reload 触发者**：

1. 写了一半崩溃 → 磁盘混合，**但 nginx 没 reload，还在服务旧快照** → 用户无感；
2. 下一轮 agent 发现 release_id 变了 → 重做一遍 → 成功 → reload。

> **S1 是自愈的**：任何中断都只留下「磁盘不完美 + 服务不中断」，
> 而下一轮会自动修复。

S2 的优势不在于「不会混合」，而在于：

- **回滚是对称的**：再 rename 一次就回去了，不需要「反向逐个覆盖」；
- **状态一目了然**：`current` 指向谁，当前生效的就是谁；
- **抵抗「第二个 reload 触发器」**：如果有人手工 `nginx -s reload`，
  或者配置管理工具（Ansible / Puppet）也在动 nginx，S2 仍然给出确定的结果。

### 6.5 真正的风险窗口

| 风险 | S1 | S2 | 缓解 |
| --- | --- | --- | --- |
| 混合窗口里被别的 reload 触发器 reload | **有风险** | 无 | 约定「只有 agent 能 reload」；或用 S2 |
| 进程在写文件中途崩溃 | 文件是半成品 | release 目录不完整 → 整体不生效 | S1 靠「临时文件 + rename」保证单文件原子；S2 靠「目录写满才 rename」 |
| 回滚 | 逐个覆盖，易漏 | 一次 rename | — |
| 磁盘被写满 | 半个文件 | release 不完整 | 写前检查空间 |

**结论**：

> **S2 是更稳的默认选择，S1 是更轻的备选。**
> 差别主要在「回滚的对称性」和「抵抗第二个 reload 触发器」，
> 而不在于「会不会混合」——因为 nginx 的内存语义已经帮我们兜住了大部分。

---

### 6.6 证书修复回路：nginx 加载证书失败时的「按需补齐」

> 这一节对应需求方提出的原始想法：
> 「同步时如果检测到 Nginx 加载证书失败，则运行一次独立的证书解密：
> ① 判断证书是否存在 ② 若存在，执行加密解密
> ③ 若不存在，抛出异常并继续后续流程，**不执行 Nginx 统一 reload**。」
>
> 架构层面的位置论证在
> [docs/02-decoupling-design.md](02-decoupling-design.md) §4.1，
> 这里讲机制。

#### 6.6.1 要解决的问题

批量解密阶段有 N 个 team，其中 1 个因为 **KMS 限流（429）、网络抖动、下载截断**
失败了。按「全有或全无」的语义，整个 release 被拒绝 → 实例继续跑旧版本
（旧证书 + 旧配置）。

但事实是：**坏掉的只有那一个证书**，另外 N-1 个是好的。

而且还有一类问题 **批量阶段根本发现不了**：

| 问题 | 批量阶段能发现吗 |
| --- | --- |
| 密文下载失败 / 解密失败 | ✓ |
| 解密出来的证书 **内容损坏**（PEM 被截断） | ✓（sha256 / 解析自检能发现） |
| 文件写进去了但 **权限不对**（读不了） | ✗ |
| 配置里的 **路径写错**（指向一个不存在的文件名） | ✗ |
| cert 与 key **不配对** | ✓（公钥指纹比对） |
| 证书 **已过期** | ✓（`not_after`） |

后三类只有 `nginx -t` 能发现（或者根本发现不了 —— nginx 对过期证书不报错）。

#### 6.6.2 两个触发源，一个修复器

| 触发源 | 什么时候知道 | 能覆盖的问题 |
| --- | --- | --- |
| **批量阶段失败** | 证书平面解密时 | 只有「解密本身失败」这一类 |
| **`nginx -t` 报错** | 提交闸门校验时 | 缺失 / 损坏 / 权限 / 路径错 / key 不配对 —— **全部** |

→ **统一成一个「证书修复器」，两个入口**：
批量阶段把失败项记进 `pending_repair`；
`nginx -t` 报错时把报错里解析出的证书路径也并进 `pending_repair`。

#### 6.6.3 位置：提交闸门内部

| 候选位置 | 覆盖全部问题？ | 破坏事务性？ | 破坏解耦？ | 结论 |
| --- | --- | --- | --- | --- |
| 配置平面内 | ✗ | — | ✗ | ✗ |
| 证书平面（批量阶段内） | ✗ | ✓ | ✓ | △ 不完整 |
| reload 之后 | ✓ | ✗ | — | ✗ 来不及 |
| **提交闸门内，`nginx -t` 之后** | **✓** | **✓** | **✓** | **✓** |

#### 6.6.4 算法

```pseudo
# 候选 release 已就绪，current 已指向候选（尚未 reload）
for attempt in 1..MAX_ROUNDS:                 # MAX_ROUNDS = 3

    ok, out = nginx -t
    if ok:
        break                                  # → 进入 reload

    verdict = classify(out)                    # 见 6.6.5
    if verdict.unrepairable_reason:
        rollback_current()                     # symlink 指回 previous
        reject(verdict.unrepairable_reason)    # 例：cert_key_mismatch
        return

    repair_set = pending_repair ∪ verdict.repairable_paths
    if repair_set is empty:
        rollback_current()
        reject("nginx_test_failed")            # 不是证书问题，纯语法错
        return

    for each cert in repair_set:
        ok = decrypt_one(cert) -> 候选 release 目录   # 下载 + KMS 解密 + 自检
        if not ok:
            rollback_current()
            reject("missing_certificate")      # 密文不存在 / 解密仍失败
            return

    backoff(attempt)                          # 指数退避，因为主因是 KMS 限流

else:
    rollback_current()
    reject("repair_exhausted")
    return

reload()                                      # 只有全量 -t 通过才走到这里
```

> **注意 `decrypt_one` 是「证书平面本来就在做的那个操作」的最小粒度版本**：
> 下载一个密文 → KMS 解密 → 落盘 → 自检。
> 批量阶段和修复回路 **共用它** —— 这才是「把逻辑封装得更完善」的正确含义：
> **抽出一个可复用的原子操作，而不是加一条旁路。**

#### 6.6.5 错误分类与终止条件

修复回路 **必须有终止条件**，否则会变成永不退出的重试循环。

| `nginx -t` 的报错 | 含义 | 可修复？ | 动作 |
| --- | --- | --- | --- |
| `cannot load certificate "..."` | 文件读不了（缺失/损坏/权限） | ✓ | 定向重新下载 + 解密 |
| `cannot load certificate key "..."` | 私钥读不了 | ✓ | 同上 |
| `... key values mismatch` | cert 与 key 不配对 | ✗ | 立即 reject（`cert_key_mismatch`）—— 重解也没用，除非密文本身配错 |
| 路径指向的文件在 bucket 里根本没有 | 配置与发布不匹配 | ✗ | 立即 reject（`missing_certificate`） |
| 其它语法错误 | 配置本身写错了 | ✗ | 立即 reject（`nginx_test_failed`） |

> **可重试 vs 不可重试**：
> - **可重试**（值得再试一次）：KMS 429/503、网络超时、下载截断；
> - **不可重试**（重试多少次都一样）：对象不存在、key 不配对、路径写错。
>
> 区分依据是 **错误类型**，不是「重试几次还是失败」——
> 后者会让不可重试的失败白白消耗 3 轮退避时间。

#### 6.6.6 重试预算

| 参数 | 建议值 | 理由 |
| --- | --- | --- |
| 最大轮次 | **3** | 足够覆盖一次瞬时限流；再多是浪费 |
| 退避 | 指数（1s / 2s / 4s） | KMS 限流需要让出配额 |
| 单轮修复数量上限 | **5** | 超过这个数说明是系统性问题，应该整体 reject |
| 单个证书的重试次数 | 1 | 同一路径重试两次意义不大，失败就报出来 |

#### 6.6.7 三条硬约束

| # | 约束 | 违反的后果 |
| --- | --- | --- |
| 1 | **修复只写候选 release 目录**，绝不直接写 `/etc/pki/tls/` | 绕过事务，live 路径与 release 不一致 |
| 2 | **不可修复的错误立即 reject**，不无限重试 | 永不退出的重试循环 |
| 3 | **「跳过某个 team 继续提交」是错的** | 破坏「一次 reload = 完整快照」的一致性边界 |

第 3 条对应需求方原话的精确化：
「抛出异常」= **拒绝整个 release**（不是跳过这个 team 提交剩下的）；
「继续后续流程」= **agent 进程不崩、下一轮继续、旧版本继续服务**；
「不执行统一 reload」= ✅ 绝对正确，且是整个方案的安全基石。

#### 6.6.8 绝对不要做的事

| 错误做法 | 为什么错 |
| --- | --- |
| 做成一个 **独立守护进程**「监视并修复证书」 | 与提交事务 **抢写**（两个写者）；可能在事务中途改文件，破坏 release 的不可变性；绕过「配置↔证书同版本」的边界 |
| 修复时 **直接写 live 路径** `/etc/pki/tls/` | 绕过事务；此时 live 路径与 `current` 指向的候选不一致 |
| 修复后 **只重测那一个证书** | 削弱了「一次 reload 看到完整快照」的语义 |
| **跳过**坏掉的 team 继续提交其余的 | 同上；而且 nginx reload 的是整个配置树 |
| 修复 **不限制轮次** | 变成一个永不退出的循环 |

#### 6.6.9 这恰好验证了解耦模型

如果当初把模型做成「配置平面驱动证书平面」，这个修复回路 **根本插不进去** ——
它需要一个「**不属于任何一个平面、但受提交闸门管**」的第三方位置。

> 也就是说：**提交闸门不只是一个「事务步骤」，
> 它还是一个「可以让任何平面被按需调用一次」的位置。**
> 这是当初选它作为耦合点时没有预料到的额外收益。

#### 6.6.10 可观测性

| 指标 | 说明 |
| --- | --- |
| `repair_attempts` | 修复回路被触发的次数 |
| `repair_success` / `repair_failed` | 修好了 / 没修好 |
| `repair_certificates` | 修了几个证书 |
| `release_rejected(reason=missing_certificate)` | **修复后仍然缺** —— 这是平台侧发布流程的问题，要告警 |

→ 修复率持续上升 = KMS 或网络有系统性问题，而不是某个证书坏了。

---

## 7. Q4：何时生效（触发器）

### 7.1 三种触发器

| 触发器 | 延迟 | 特点 |
| --- | --- | --- |
| **轮询**（前提 P4 已定：5 min） | ≤ 5 min | 最简单、幂等、天然防丢事件 |
| 事件推送（GCS → Pub/Sub） | 秒级 | 要额外建 topic/subscription；**至少一次投递，必须幂等**；仍需保留轮询兜底 |
| 文件监听（inotify on 落地目录） | 亚秒 | 依赖本地写入事件，跨主机场景不适用 |

**建议**：**轮询为主**（与前提 P4 一致），推送作为可选的延迟优化。
关键是 —— 轮询时 **必须先比对内容/版本，只在真的变了才 reload**。

### 7.2 「无变更不 reload」不是优化，是要求

如果每 5 分钟无条件 reload：

- 旧 worker 反复退休重建 → 连接被反复打散（keepalive 失效）；
- 缓存（客户端 TLS session、OCSP）失效；
- CPU 抖动；
- 出问题时「什么时候 reload 的」变成不可追踪的噪声。

**实现**：用一个不可变的版本标识（release_id）做幂等键。
没变 → 什么都不做（**0 次 KMS 调用、0 次 reload**）。

### 7.3 reload 的语义（对证书轮换尤其友好）

- 新连接 → 新证书；
- 已建立的连接 → 由旧 worker 用旧证书处理到结束；
- 客户端无感，**零 5xx**。

> 这就是「热更新证书」相对「重建实例」的全部价值所在：
> **换证书这件事本身，本来就不需要让任何人断开连接。**

---

## 8. 端到端时序（T-A 拓扑，推荐）

```mermaid
sequenceDiagram
    participant P as 平台/CI
    participant G as GCS Bucket
    participant A as GCE 上的 agent
    participant K as Cloud KMS
    participant N as nginx

    P->>G: 上传 conf/*.conf + *.cer.en/*.key.en + manifest
    Note over A: 每 5 分钟轮询
    A->>G: 读 manifest（1 个对象）
    A->>A: release_id == 已生效？ → 是则直接结束
    A->>G: 拉 conf/*.conf（明文，无需解密）
    par 证书平面（各 team 并行）
        A->>G: 拉 *.cer.en / *.key.en
        A->>K: kms decrypt（只解不解）
        K-->>A: 明文 PEM
        A->>A: 证书自检：cert↔key 配对？未过期？SAN 覆盖 server_name？
    end
    A->>A: 依赖校验：配置引用的每个证书/私钥，release 里都有？
    A->>A: 写满 staging → 冻结为 releases/<id>
    A->>A: 原子切换 current（或逐文件 rename）
    A->>N: nginx -t（读的是候选态）
    alt nginx -t 通过
        A->>N: nginx -s reload（graceful）
        A->>A: 写 applied.json = release_id
    else nginx -t 失败
        A->>A: 解析报错 → 可修复集合 / 不可修复原因
        alt 全部可修复（限 3 轮，指数退避）
            A->>G: 只拉取这几个密文
            A->>K: 只解密这几个
            A->>N: 重跑 nginx -t（完整重测，不是只测一个）
        end
        Note over A: 仍失败 → 回滚 current；运行中的 nginx 完全没动
        A->>P: 告警 release_rejected(reason)
    end
```

---

## 9. 平铺布局下的映射推导

### 9.1 Bucket 对象名 ← 配置路径

前提 P2：bucket 里平铺着 `<NAME>.cer.en`。于是：

| 配置里的路径 | Bucket 对象名 |
| --- | --- |
| `/etc/pki/tls/certs/team1.cer` | `team1.cer.en` |
| `/etc/pki/tls/certs/team1.key` | `team1.key.en` |

规则：**取 basename + `.en`**。这条规则可以从配置里直接推出来，
不需要平台额外维护映射表 —— 这正是「平铺」带来的好处。

### 9.2 平台级单 key 时的 manifest

manifest 里 **不需要** `kms_key` 字段（前提 P1）。它只需要表达：

```json
{
  "release_id": "R20260612T100000Z-a1b2c3",
  "teams": {
    "team1": {
      "config_object": "conf/team1.fqdn.com.conf",
      "server_names": ["*.team1.fqdn.com"],
      "certificate": {
        "cert_object": "team1.cer.en",
        "key_object":  "team1.key.en"
      }
    }
  }
}
```

`release_id` 是唯一的版本绑定；解密用哪把 key 由 agent 的默认配置决定。

### 9.3 落地文件名的确定

解密产物的落地文件名 = **密文对象名去掉 `.en`**，
并由依赖校验保证它和配置里引用的 basename **完全一致**：

| 密文对象 | 落地文件名 | 配置引用 | 一致？ |
| --- | --- | --- | --- |
| `team1.cer.en` | `team1.cer` | `/etc/pki/tls/certs/team1.cer` | ✓ |
| `team1.pem.en` | `team1.pem` | `/etc/pki/tls/certs/team1.cer` | ✗ → 拒绝切换 |

不一致时 **拒绝切换并告警**，而不是「改个名字凑合一下」——
后者会让「配置说 A、证书是 B」这种错配有机会溜过去。

---

## 10. 失败模式与安全栏

| 失败 | 现象 | 安全栏 |
| --- | --- | --- |
| KMS 权限被收回 | 解密失败 | release 作废，旧版本继续服务；告警 |
| 密文损坏 / 截断 | 解密失败或 sha256 不符 | 同上（下载后校验 sha256） |
| cert 与 key 不配对 | nginx -t 会报，或客户端握手失败 | **证书平面自己先校验公钥指纹** |
| 证书已过期 | nginx **不会报错**，客户端握手失败 | 证书平面自己校验 `not_after` |
| SAN 不覆盖 server_name | nginx **不会报错**，客户端握手失败 | 证书平面自己校验 SAN 覆盖 |
| 配置引用了不存在的证书 | nginx -t 报 `cannot load certificate` | 依赖校验给出「谁引用了谁」的精确信息 |
| 配置语法错误 | nginx -t 失败 | 拒绝切换，旧版本继续服务 |
| 磁盘写满 | 半个文件 | 临时文件 + rename；写前检查空间 |
| bucket 不可达 | 拉不到 | 保留旧 release，不 reload，不影响服务 |
| reload 失败 | 新配置没生效 | `applied.json` 不更新 → 下一轮自动重试 |
| 有人手工 reload | 可能加载到混合态 | 用 S2（指针切换）即可免疫 |
| 批量解密 **部分** team 失败（KMS 限流 / 网络抖动） | 全有或全无 → 整个 release 被拒 | **修复回路**定向补齐那一个（见 §6.6） |
| 修复后 **仍然缺**某个证书 | release 被拒 | 立即 reject(`missing_certificate`)，旧版本继续服务；这是**平台侧发布流程**的问题，要告警 |

> 注意中间三行：**证书语义错误（过期 / 不配对 / SAN 不覆盖）是 nginx 不会替你拦的**，
> 只能靠证书平面自己校验。这正是「证书平面要有语义校验」的理由。

---

## 11. 结论

### 11.1 一句话

> **「动态加载加密证书」的本质不是「让 nginx 支持密文」，
> 而是「把解密产出的明文文件原子地放到 nginx 期望的路径上，
> 然后触发一次全量 reload」。
> 加密只影响「谁产出明文」；动态加载只影响「怎么换、什么时候换」。**

### 11.2 四个子问题的答案

| 子问题 | 答案 |
| --- | --- |
| **Q1 在哪解密** | **实例内解密（T-A）**。平台只发布密文，实例用自己的只解不解权限解密 |
| **Q2 明文放哪** | **保持现状路径**（`/etc/pki/tls/certs/` 平铺）；用 **P3 每文件 symlink → `current`** 实现整体原子切换 |
| **Q3 怎么换** | **S2 release 目录 + 指针切换**；nginx 的内存语义让 S1 也能自愈，但 S2 的回滚更对称 |
| **Q4 何时生效** | **5 分钟轮询 + release_id 幂等短路**；无变更则 0 次解密、0 次 reload |

### 11.3 与现状（rolling）的对比

| | 现状 | 目标 |
| --- | --- | --- |
| 解密发生在 | 实例启动时（镜像里的密文） | 实例运行中（bucket 里的密文） |
| 生效动作 | 重建实例 | **一次 graceful reload** |
| 配置变更 | 也要走一遍 rolling | 同一次 release 一起切 |
| 客户端感知 | 连接断开 | **无感**（旧 worker 处理完存量连接） |
| 失败代价 | 一台实例起不来 | 保留旧版本，**服务不中断** |
| rolling 的剩余用途 | 日常变更 | 只剩 OS / 镜像升级 |

### 11.4 批量 vs 按需：两层解密

解密其实有 **两层**，各管各的：

| | **批量层**（证书平面） | **按需层**（修复回路） |
| --- | --- | --- |
| 触发 | release 变更 | `nginx -t` 报证书不可用 |
| 范围 | 全部 team | **只有报出来的那几个** |
| 并发 | 是（`--parallelism`） | 否（串行、限次、退避） |
| 目的 | 常态：一次性把 release 备齐 | 异常：精准补齐 |
| 失败 | 整个 release reject | 整个 release reject（**不 reload**） |
| 位置 | 证书平面内 | 提交闸门内（见 §6.6） |

> 两层 **共用同一个原子操作**（下载一个密文 → KMS 解密 → 落盘 → 自检），
> 所以不是两条代码路径，而是一条路径的两种调用粒度。

### 11.5 还值得继续探索的三个点

1. **`current` 指针与 `nginx -t` 的耦合**：
   `nginx -t` 必须在「候选态已可见」的前提下才有意义，
   所以「切换」和「校验」天然是一个事务，不能拆成两个独立步骤。
   （→ [docs/02-decoupling-design.md](02-decoupling-design.md) §4/§5）
2. **是否值得引入 Pub/Sub**：
   把「发现变更」从 5 分钟降到秒级，但**不改变** Q2/Q3/Q4 的任何结论。
3. **TLS session / OCSP 在轮换后的表现**：
   客户端缓存的 session 能否跨证书轮换恢复，需要按业务流量实测。

---

## 12. 相关文档

- 需求与已确认前提：[docs/00-requirements.md](00-requirements.md)
- 架构全景与 ADR：[docs/01-architecture.md](01-architecture.md)
- 解耦论证与修复回路的位置论证：[docs/02-decoupling-design.md](02-decoupling-design.md)
- 目录树：[docs/03-layout.md](03-layout.md)
- 部署与排障：[docs/04-operations.md](04-operations.md)
- 方案对比与 IAM：[docs/05-alternatives.md](05-alternatives.md)
- default server 与兜底行为：[docs/07-default-server-and-fallback.md](07-default-server-and-fallback.md)
- 独立 Bucket `cert/` 增量解密脚本：[docs/08-bucket-cert-decrypt-script.md](08-bucket-cert-decrypt-script.md)
