# 05 — 备选方案对比与选型

> 本文回答「为什么不选别的做法」，并给出 IAM / KMS 权限清单。

---

## 1. 六个候选方案

| # | 方案 | 解耦程度 | 一致性 | 生效延迟 | 复杂度 | 结论 |
| --- | --- | --- | --- | --- | --- | --- |
| **A** | **manifest + reconciler + 原子 release 切换**（本方案） | 逻辑级 | 强（事务） | ≤5 min | 中 | **✓ 采用** |
| B | cron 盲拉 + 逐文件覆盖 + 每次 reload | 无 | 弱（混合版本） | ≤5 min | 低 | ✗ 见 §2 |
| C | 配置驱动证书（扫配置推断依赖） | 弱 | 中 | ≤5 min | 中 | ✗ 见 [02 §7](02-decoupling-design.md) |
| D | GCS Pub/Sub 事件驱动（推送） | 中 | 强 | 秒级 | 高 | △ 见 §3 |
| E | GCS FUSE + CMEK（nginx 直接读 bucket） | 完全解耦 | 弱（无事务） | 秒级 | 中 | ✗ 见 §4 |
| F | Secret Manager 存证书 | 逻辑级 | 强 | ≤5 min | 中 | △ 见 §5 |

---

## 2. B：cron 盲拉 + 逐文件覆盖（最容易被想到的方案）

```bash
*/5 * * * * /opt/refresh.sh
```
```bash
# refresh.sh
gsutil -m cp gs://bucket/conf/*.conf /etc/nginx/conf.d/teams/
gsutil -m cp gs://bucket/*.en /tmp/
for f in /tmp/*.en; do gcloud kms decrypt --ciphertext-file=$f --plaintext-file=/etc/pki/tls/certs/$(basename $f .en); done
nginx -t && nginx -s reload
```

**问题**：

1. **每 5 分钟全量 KMS 解密** → 成本与延迟浪费（N8 违反）；
2. **每 5 分钟 reload** → 连接抖动、缓存失效、CPU 抖动；
3. **无原子性** → 配置与证书可能错配，中间态会被客户端看到；
4. **中途失败会留下半成品** → 证书文件被截断，nginx 直接起不来；
5. **无回滚**；
6. `gsutil -m` 多线程下载没有顺序保证；
7. `nginx -t` 失败后 `&&` 短路，**旧配置还在跑**，但磁盘上的证书已经被覆盖了
   → 下一次 reload 可能突然加载到坏证书。

这正是你要摆脱的模式。**本方案把它改造成：manifest 驱动的按需 + 事务化。**

---

## 3. D：GCS → Pub/Sub → 推送

```
GCS Object Notification → Pub/Sub topic → Cloud Run / agent pull subscription → agent
```

**优点**：延迟从 5 min 降到秒级；天然事件驱动。

**缺点 / 何时才值得**：

- 需要额外建 topic、subscription、推送端点，运维面变大；
- **仍然需要** agent 侧的幂等、事务、校验逻辑（即方案 A 的全部内容）；
- Pub/Sub 是 **至少一次** 投递，重复消息必须靠 release_id 幂等短路（方案 A 已具备）；
- GCS 通知对「同一对象覆盖写」的投递有合并/延迟行为，不能作为强一致来源；
- **仍然要保留 5 min 轮询作为兜底**（防止通知丢失）。

**结论**：方案 A 的 **reconciler 是必需的**，Pub/Sub 只是把「发现变更」这一步做得更快。
建议 **先上 A（轮询），稳定后再叠加 D 做延迟优化**，二者共用同一套提交逻辑。

---

## 4. E：GCS FUSE + CMEK（最优雅但当前不可行）

```bash
gcsfuse gs://clienta-env-region-nginx /mnt/nginx-certs
# nginx 直接引用 /mnt/nginx-certs/team1.cer
```

**优点**：没有解密进程、没有私钥落盘、bucket 是唯一真源、几乎零运维。

**为什么当前不可用**：

1. 你们的证书是 **应用层 envelope 加密**（`.cer.en`），FUSE 挂载出来的是 **密文**，
   nginx 不认识 → 必须先改成 **GCS CMEK**（服务端透明加密）；
2. 即便改成 CMEK：
   - nginx 打开的文件在 FUSE 上，`nginx -t` 的 I/O 延迟与失败率显著上升；
   - 证书更新后 nginx 需要 **reload** 才生效，reload 时如果 FUSE 抖动，
     会导致 **启动失败**（配置加载期读不到文件）；
   - nginx worker 运行期若需要重新读取（一般不会，但 session cache 场景要小心）；
   - GCS 的 **最终一致性 + LIST 语义** 在挂载目录里偶尔会看到不一致视图；
3. CMEK 的 KMS 权限是 bucket 级的，**无法按 team 收敛**（每个 team 一把 key 的诉求落空）。

**结论**：如果将来愿意把加密模型改成 CMEK、并接受 FUSE 的可用性风险，
E 是「最像 IaC」的做法。但以当前的应用层加密模型，E 不可行。

---

## 5. F：Secret Manager 存证书

```
Secret Manager: projects/p/secrets/team1-wildcard-cert
                projects/p/secrets/team1-wildcard-key
```

**优点**：原生版本化、IAM 精确到 secret、审计开箱即用、无需自己实现加密。

**缺点**：

- 每个 team 的 cert+key 是 **2 个 secret**（或 1 个多版本 secret）；
- 需要额外做「证书 ↔ 配置」的绑定约定，本质上还是要一个 manifest；
- 成本：Secret Manager 按版本存储计费，版本多时不如 GCS；
- 迁移成本：现有 `.en` 已经在 GCS 里，需要重新灌一次。

**结论**：如果团队愿意用 Secret Manager，**它是最「 GCP 原生」的证书真源**，
可以替换本方案的「证书平面」，但 release manifest + 原子提交这层不变。
建议作为 **长期演进方向** 记录，不必在本次落地。

---

## 6. IAM 与 KMS 权限清单

### 6.1 Service Account

```bash
gcloud iam service-accounts create nginx-dynamic-agent \
  --display-name="nginx dynamic config/cert agent"
```

### 6.2 GCS 权限（只读）

```bash
# 推荐：bucket 级只读
gcloud storage buckets add-iam-policy-binding gs://clienta-env-region-nginx \
  --member=serviceAccount:nginx-dynamic-agent@<project>.iam.gserviceaccount.com \
  --role=roles/storage.objectViewer
```

> 如果要按目录收敛（`certs/` 单独授权），用 IAM Conditions：
> ```bash
> gcloud storage buckets add-iam-policy-binding gs://<bucket> \
>   --member=serviceAccount:... \
>   --condition='expression:resource.name.startsWith("projects/_/buckets/<bucket>/objects/certs/")'
> ```

**不需要**：`roles/storage.objectAdmin`、`roles/storage.admin`。

### 6.3 KMS 权限（只解不解）

```bash
# 全局一把 key
gcloud kms keys add-iam-policy-binding \
  projects/<project>/locations/<location>/keyRings/<ring>/cryptoKeys/<key> \
  --member=serviceAgent:service-<num>@gcp-sa-gcs.iam.gserviceaccount.com  # 不用这个
  --member=serviceAccount:nginx-dynamic-agent@<project>.iam.gserviceaccount.com \
  --role=roles/cloudkms.cryptoKeyEscrowDecrypter
```

| Role | 能力 | 是否需要 |
| --- | --- | --- |
| `roles/cloudkms.cryptoKeyEscrowDecrypter` | 只能用密钥解密 | **✓ 仅此一个**（平台级一把 key，全部 team 共用） |
| `roles/cloudkms.cryptoKeyEncrypterDecrypter` | 加解密 | ✗ 不需要（我们只解密） |
| `roles/cloudkms.admin` | 全权 | ✗ 绝对不要 |

> `cryptoKeyEscrowDecrypter` 已包含 `cloudkms.cryptoKeyVersions.useToDecrypt`，
> 且 **不能** 执行 `Encrypt`/`CreateKeyVersion` → 满足 [N3](00-requirements.md)。

### 6.4 GCE 实例绑定 SA

```bash
gcloud compute instances add-iam-policy-binding <instance> \
  --zone=<zone> \
  --member=serviceAccount:nginx-dynamic-agent@<project>.iam.gserviceaccount.com \
  --role=roles/iam.workloadIdentityUser    # 仅当用 Workload Identity
```

推荐 **Workload Identity**（不落 SA key 文件）；若用 SA key，
把 json 放到 `/var/lib/nginx-dynamic/sa.json` 并 chmod 0600。

### 6.5 平台级单 key（**已决策**，D7）

需求方已明确：**只有一个 k8s 控制面、一个 keyring，不做 per-team keyring**。

```
projects/<project>/locations/<location>/keyRings/nginx/cryptoKeys/nginx-cert
```

因此：

- agent 用 **一把默认 key**，通过 `--default-kms-key` 指定；
- manifest 里 **不写** `kms_key` 字段，保持契约纯粹；
- 权限只有一条 `cryptoKeyEscrowDecrypter` 绑定给 agent 的 SA，全部 team 共用；
- **team 维度的审计** 靠 agent 自己的结构化日志（带 `release_id` / `team` / `kms_key`）
  与 Cloud Audit Log 关联，而不是靠 key 分桶。

> 为什么这样是合理的：多一把 key 只会把 IAM、密钥轮转、审计的复杂度乘以 team 数，
> 而并没有实质提升安全性 —— 真正的边界是「**谁能拿到明文**」。
> 用「只解不解」的角色 + 审计 + 实例隔离来控制这个边界，比按 team 分 key 更省事。

### 6.6 审计

KMS 的解密调用会进 Cloud Audit Log：

```bash
gcloud logging read \
  'protoPayload.serviceName="cloudkms.googleapis.com" AND
   protoPayload.methodName="google.cryptoKeyVersions.decrypt"' \
  --format=table
```

建议把 agent 的结构化日志（含 `release_id`、`team`、`kms_key`）也打到 Cloud Logging，
与 KMS 审计日志用 `release_id` 关联 → 满足 [N4](00-requirements.md)。

---

## 7. 选型总结

**本方案 = A**。理由回顾：

1. 它是唯一同时满足 **解耦**（两平面独立）与 **一致**（事务化提交）的方案；
2. 它 **兼容现状**（legacy 模式，bucket 布局可暂不改）；
3. 它把「滚动更新」从日常变更路径中彻底移除，rolling 只剩下 OS/镜像升级用途；
4. 它的核心机制（manifest + release 目录 + 原子 symlink）简单、可审计、易回滚；
5. 未来叠加 Pub/Sub（D）或 Secret Manager（F）都不需要推翻它。

---

## 8. 相关文档

- 架构：[docs/01-architecture.md](01-architecture.md)
- 解耦设计：[docs/02-decoupling-design.md](02-decoupling-design.md)
- 部署与排障：[docs/04-operations.md](04-operations.md)
