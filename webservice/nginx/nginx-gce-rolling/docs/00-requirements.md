# 00 — 需求梳理（Requirements）

> 本文档把背景信息翻译成可验证的需求条目。所有后续设计均回指这里的 `R-xx` 编号。

---

## 1. 背景还原

### 1.1 现状

- 单一 nginx 实例，承载 **多个 Team** 的域名入口。
- 每个 Team 一个 `server` 段，`server_name` 为通配域名（如 `*.team1.fqdn.com`、`*.team2.fqdn.com`）。
- 每个 Team 使用 **独立的 TLS 证书**（SNI 分发），所以必须按 Team 管理证书。
- nginx 主配置通过 `include` 引入 `conf.d/` 下以 `.conf` 结尾的子配置。
- 证书在镜像内以 **KMS 加密** 形式存在，GCE instance 在 **rolling 启动过程中解密** 到
  `/etc/pki/tls/certs/` 与 `/etc/pki/tls/private/`，然后 nginx 才能启动。

### 1.2 目标态

- 配置文件与证书 **都存放在 GCS Bucket**，动态写入。
- GCE instance 周期性（5 min）从 Bucket 拉取。
- **配置文件不需要解密**，拉下来做 `nginx -t` 语法校验即可。
- **证书需要 KMS 解密**，解密逻辑与 nginx 配置逻辑 **解耦**。
- 但两者必须 **密切结合**：配置引用的证书必须在切换那一刻真实存在且有效。

---

## 2. 功能需求

| ID | 需求 | 说明 | 验收 |
| --- | --- | --- | --- |
| R1 | 多 Team 域名共存 | 一个 nginx 承载 N 个 `*.teamN.fqdn.com` | N 个 `server` 块，按 SNI 返回对应证书 |
| R2 | 配置外置 | nginx 子配置来自 Bucket 明文对象 | Bucket 改配置 → 实例自动生效 |
| R3 | 证书外置 | 证书来自 Bucket 密文对象 `<NAME>.cer.en` / `<NAME>.key.en` | Bucket 换证书 → 实例自动生效 |
| R4 | 按 Team 隔离证书 | 每 Team 独立证书（可独立吊销/轮换） | 轮换 team1 不影响 team2 |
| R5 | 周期同步 | 实例每 5 min 检查一次 Bucket | `--interval 300` |
| R6 | 配置校验 | 切换前必须 `nginx -t` 通过 | 校验失败 → 拒绝切换，旧版本继续服务 |
| R7 | 证书解密 | 密文 → 明文，写入 `/etc/pki/tls/{certs,private}` | 解密后文件可被 nginx 读取 |
| R8 | **平面解耦** | 配置拉取 与 证书解密 **独立进程/独立失败域/独立 IAM** | 证书 KMS 故障不阻塞配置校验；配置语法错不阻塞证书轮换 |
| R9 | **平面耦合** | 切换时必须保证「配置引用的证书都存在且有效」 | 引用缺失证书 → 拒绝切换并告警 |
| R10 | 动态化 | 日常变更 **不再依赖 rolling update** | 上传 release 后 ≤ 5 min 生效，无实例重建 |
| R11 | SNI 正确性 | 每个 `server` 块独立证书，握手按 SNI 选择 | `openssl s_client -servername` 返回对应证书 |
| R12 | 无中断 | 切换使用 graceful reload，不中断存量连接 | reload 期间 5xx 率无尖峰 |

---

## 3. 非功能需求

| ID | 需求 | 指标 |
| --- | --- | --- |
| N1 | 幂等 | 同一 release 重复拉取不触发 reload |
| N2 | 可回滚 | 保留最近 N 个 release，一键回退 |
| N3 | 最小权限 | SA 只需 `storage.objects.get` + `cloudkms.cryptoKeyVersions.useToDecrypt`（**只解不解**） |
| N4 | 可审计 | 每次解密/提交都有结构化日志，可关联 release_id |
| N5 | 幂等安全 | 解密失败/下载不完整绝不生效（校验 sha256） |
| N6 | 并发安全 | 单实例内只有一个 agent 可写（flock） |
| N7 | 冷启动可用 | 实例启动后即使 Bucket 不可达也能用镜像内基线证书起服务 |
| N8 | 成本可控 | 未变更时不产生 KMS 调用、不触发 reload |

---

## 4. 非目标（Out of Scope）

- 后端 `proxy_pass` 目标地址的路由/灰度逻辑（本次统一指向同一后端）。
- 域名接入审批流 / 证书签发流程（由外部平台负责，只消费其产物）。
- 多实例之间的配置一致性（由 Bucket 作为唯一真源天然保证）。
- 四层（stream/L4）SNI 分流。

---

## 5. 关键约束与已确认前提

### 5.1 技术约束

| 约束 | 影响 |
| --- | --- |
| 证书是 **应用层 envelope 加密**（`.en` 后缀），不是 GCS CMEK | 实例必须显式调用 KMS 解密，无法用 GCS FUSE 绕过 |
| nginx 在 **reload 时** 重新打开证书文件 | 证书热更新天然可行，无需重启 |
| 一个 `server` 块引用一对 cert/key | 解密产物必须严格成对，且与配置路径一一对应 |
| nginx `include` 是 **glob** | 目录切换即可整体增删 team，无须改主配置 |

### 5.2 已确认的前提（来自需求方，2026-06）

| # | 前提 | 影响 |
| --- | --- | --- |
| **P1** | **平台级统一管控**：只有 **一个 k8s 控制面 / 一个 KMS keyring**，不做 per-team keyring | IAM、审计、密钥轮转都只有平台级一套；manifest 里 **不需要** `kms_key` 字段 |
| **P2** | Bucket 里证书 **平铺**在根目录：`<NAME>.cer.en` / `<NAME>.key.en` | 对象名可由配置里的路径 basename + `.en` 反推，无需额外映射表 |
| **P3** | GCE 实例上解密后的材料 **平铺**在 `/etc/pki/tls/certs/` | 运行时路径尽量保持现状；指针策略要同时兼容「证书与私钥同目录」 |
| **P4** | 配置由平台下发到 Bucket，实例 **每 5 分钟**轮询 | 触发器就是轮询；必须靠版本标识做幂等短路 |
| **P5** | 每个 Team 一个 `server` 块 + 一对独立证书（SNI 分发） | reload 是全量的 ⇒ 一致性边界 = 整个配置树 |

> 详细推导见 [docs/06-decryption-and-hotload.md](06-decryption-and-hotload.md)。

---

## 6. 验收标准（AC）

| ID | 场景 | 期望 |
| --- | --- | --- |
| AC1 | 首次部署 | agent 自动拉取 release、校验、切换，nginx 正常服务 |
| AC2 | 新增 team | 上传 conf + 证书 + 更新 manifest → ≤5 min 自动生效，SNI 正确 |
| AC3 | 证书轮换 | 只换 `.cer.en`/`.key.en` → ≤5 min 生效，旧连接不中断 |
| AC4 | 证书缺失 | 配置引用了不存在的证书 → 拒绝切换，告警，旧版本继续服务 |
| AC5 | 配置语法错误 | `nginx -t` 失败 → 拒绝切换，告警，旧版本继续服务 |
| AC6 | 证书过期 | `not_after` 已过期 → 拒绝切换，告警 |
| AC7 | cert/key 不配对 | 解密后配对校验失败 → 拒绝切换，告警 |
| AC8 | Bucket 不可达 | 保留旧 release，不影响服务，恢复后自动同步 |
| AC9 | KMS 权限被拒 | 解密失败 → 不影响配置平面独立工作，告警 |
| AC10 | 无变更 | 每 5 min 轮询 **不产生** KMS 调用，**不触发** reload |
| AC11 | 回滚 | 一条命令回退到上一 release 并 reload |
| AC12 | 并发 | 手动触发与定时触发重叠时，只有一个生效 |
