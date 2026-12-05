# 08 — Bucket `cert/` 证书增量解密脚本

> 本文对应独立脚本
> [`scripts/decrypt-bucket-certs.sh`](../scripts/decrypt-bucket-certs.sh)。
> 它只负责把 `gs://<bucket>/cert/` 下的 KMS 密文转换成 GCE 本地 PEM 文件。
> **不执行 `nginx -t`、不 reload nginx、不修改 nginx 配置。**

---

## 1. 对现有文档的分析结论

[06-decryption-and-hotload.md](06-decryption-and-hotload.md) 解决的是完整动态发布问题：

| 层次 | 现有文档中的设计 | 本脚本是否负责 |
| --- | --- | --- |
| Bucket 证书来源 | 文档旧前提是 Bucket 根目录；也可演进到 `certs/` | 负责新布局 `cert/` |
| 下载密文 | Agent 从 GCS 拉取 `.en` | 负责 |
| KMS 解密 | 实例内调用 `gcloud kms decrypt` | 负责 |
| 证书语义校验 | Agent 检查配对、有效期、SAN | 只检查 PEM 可解析与公钥配对 |
| release 整体切换 | 配置与证书进入同一个 release，再切换 `current` | 不负责 |
| `nginx -t` | 提交前校验完整配置树 | 不负责 |
| nginx reload | 校验通过后 graceful reload | 不负责 |

因此，本脚本是现有完整 Agent 的一个**独立、窄职责实现**，适合以下场景：

- 先单独验证 Bucket 到 GCE 的证书解密链路；
- 证书数量从 20～30 逐步增加到约 100；
- 证书发布频率不高；
- Nginx 配置校验和 reload 由另一个任务或运维流程负责。

它不是 06 文档中 release 原子发布模型的替代品。若配置和证书必须作为一个不可分割的版本切换，
仍应使用完整 Agent 或实现 manifest + release 目录 + `current` 指针。

---

## 2. 输入与输出

### 2.1 Bucket 输入

只处理 `cert/` 下第一层的对象：

```text
gs://<bucket>/cert/
├── app1.example.com.cer.en
├── app1.example.com.key.en
├── app2.example.com.cer.en
├── app2.example.com.key.en
└── ...
```

命名规则：

| Bucket 密文 | 本地明文 |
| --- | --- |
| `cert/<NAME>.cer.en` | `/etc/pki/tls/certs/<NAME>.cer` |
| `cert/<NAME>.key.en` | `/etc/pki/tls/certs/<NAME>.key` |

`<NAME>` 只允许 `[A-Za-z0-9._-]`，并且必须以字母或数字开头。
脚本不会递归处理 `cert/subdir/`，也不会处理其他后缀。

### 2.2 本地输出

默认输出到：

```text
/etc/pki/tls/certs/<NAME>.cer   0644
/etc/pki/tls/certs/<NAME>.key   0600
```

脚本不会删除 Bucket 中已经不存在、但本地仍然存在的证书。
原因是删除动作可能破坏仍在引用该路径的 nginx 配置，应由发布流程显式处理。

---

## 3. 增量与幂等逻辑

### 3.1 为什么不能只判断文件是否存在

下面的判断不完整：

```bash
[[ -f /etc/pki/tls/certs/app1.example.com.cer ]] && skip
```

同名 Bucket 对象可能被覆盖。本地文件存在，只能证明“曾经解密过”，
不能证明它对应当前 Bucket 对象。

### 3.2 本脚本使用的版本指纹

脚本对每个对象记录：

```text
GCS generation
本地明文 SHA-256
```

默认状态目录：

```text
/var/lib/nginx-cert-decrypt/
├── <NAME>.cer.generation
├── <NAME>.cer.sha256
├── <NAME>.key.generation
├── <NAME>.key.sha256
└── decrypt.lock
```

只有同时满足以下条件才跳过：

1. Bucket 当前 generation 等于本地记录的 generation；
2. 本地明文文件存在且不是符号链接；
3. 本地明文当前 SHA-256 等于成功发布时记录的 SHA-256。

因此：

| 情况 | 行为 |
| --- | --- |
| 新增证书 | 下载并解密 |
| Bucket 对象未变化、本地文件未变化 | 跳过，0 次 KMS 调用 |
| 同名证书被覆盖，generation 变化 | 只重新解密变化的对象 |
| 本地明文被删除或内容被修改 | 从 Bucket 重新解密 |
| 使用 `--force` | 所有完整证书对重新解密 |

### 3.3 GCS generation 防止下载竞态

脚本先通过 `gcloud storage ls --json` 取得 generation，再使用：

```text
gs://<bucket>/cert/<object>#<generation>
```

下载指定版本。即使对象在“列表”和“下载”之间被覆盖，脚本下载的仍然是已校验版本，
不会把两个版本拼在一起。

---

## 4. 成对处理与失败边界

### 4.1 完整性检查

每个 `<NAME>` 必须同时存在 `.cer.en` 和 `.key.en`。
缺少任意一个时：

- 不下载该证书对；
- 不修改该证书对的现有本地文件；
- 记录错误并继续处理其他证书；
- 脚本最终以非零状态退出。

### 4.2 PEM 与公钥配对检查

KMS 解密成功后，脚本使用 OpenSSL 提取证书公钥和私钥公钥，
比较二者的 SHA-256。检查内容是：

- 证书能否作为 PEM X.509 解析；
- 私钥能否作为未加密 PEM 私钥解析；
- 证书与私钥是否匹配。

它**不检查**：

- 证书有效期；
- SAN 是否覆盖域名；
- 证书链是否完整；
- nginx 配置是否引用了正确路径；
- nginx 配置语法。

这些属于证书语义校验或 Nginx 提交闸门，不由本脚本负责。

### 4.3 失败时保留旧文件

新证书和私钥先写入 `0700` 临时目录。成对检查通过后才安装到目标目录：

```text
下载指定 generation
  -> KMS 解密到临时目录
  -> 检查 PEM 与公钥配对
  -> 写入目标目录临时文件
  -> rename 原子替换
  -> 写入 generation 与 SHA-256 状态
```

如果下载、KMS 或配对检查失败，目标目录中的旧证书不会被覆盖。
这避免了“证书已经换成新版本、私钥仍是旧版本”的半成品被后续 reload 读取。

> 两个独立文件无法通过一次 POSIX rename 同时替换。脚本会先替换证书，
> 私钥替换失败时恢复旧证书；状态只在两个文件都成功后更新。
> 进程被 `SIGKILL` 或机器掉电仍可能留下短暂的磁盘混合态，因此本脚本不负责 reload。

### 4.4 批量失败策略

某一个证书失败不会阻止其他证书处理。这适合低频、渐进增加的场景，
也避免单个 KMS 权限或坏对象导致全部证书永远无法更新。

脚本结束时：

- 所有证书成功：退出码 `0`；
- 至少一个证书失败或对象不成对：退出码 `1`；
- 参数、依赖或 Bucket 列表错误：退出码 `2`。

---

## 5. 使用方式

### 5.1 Dry run

```bash
sudo bash scripts/decrypt-bucket-certs.sh \
  --bucket gs://example-bucket \
  --kms-key projects/example-project/locations/global/keyRings/example-ring/cryptoKeys/example-key \
  --dry-run
```

Dry run 只列出对象并比较本地状态，不下载、不调用 KMS、不写文件。

### 5.2 正式运行

```bash
sudo bash scripts/decrypt-bucket-certs.sh \
  --bucket gs://example-bucket \
  --kms-key projects/example-project/locations/global/keyRings/example-ring/cryptoKeys/example-key
```

### 5.3 自定义目录

```bash
sudo bash scripts/decrypt-bucket-certs.sh \
  --bucket gs://example-bucket \
  --prefix cert/ \
  --kms-key projects/example-project/locations/global/keyRings/example-ring/cryptoKeys/example-key \
  --output-dir /etc/pki/tls/certs \
  --state-dir /var/lib/nginx-cert-decrypt
```

### 5.4 强制重新解密

```bash
sudo bash scripts/decrypt-bucket-certs.sh \
  --bucket gs://example-bucket \
  --kms-key projects/example-project/locations/global/keyRings/example-ring/cryptoKeys/example-key \
  --force
```

---

## 6. IAM

运行脚本的 GCE Service Account 需要：

| 资源 | 角色 | 用途 |
| --- | --- | --- |
| Bucket 或 `cert/` 前缀 | `roles/storage.objectViewer` | 列表与下载密文 |
| Cloud KMS CryptoKey | `roles/cloudkms.cryptoKeyEscrowDecrypter` | 只解密，不允许加密或管理密钥 |

不需要：

- `roles/storage.objectAdmin`
- `roles/cloudkms.cryptoKeyEncrypterDecrypter`
- `roles/cloudkms.admin`

建议通过 GCE 实例绑定的 Service Account 使用 ADC，不在实例上保存 JSON key。

---

## 7. 与 Nginx 后续流程的衔接

本脚本退出码为 `0` 只表示：

> 当前 `cert/` 下可成对处理的密文已经解密并写入目标目录。

它不表示 Nginx 可以加载这些证书。后续独立流程仍需执行：

```bash
nginx -t
nginx -s reload
```

推荐顺序：

```text
decrypt-bucket-certs.sh
  -> 检查退出码与失败证书
  -> nginx -t
  -> nginx -s reload
  -> 检查 nginx error log 与 TLS 握手
```

如果未来需要把配置与证书作为一个原子 release 发布，应迁移到
[06-decryption-and-hotload.md](06-decryption-and-hotload.md) 描述的
`release + current + nginx -t + reload` 模型，而不是继续扩展本脚本的职责。

---

## 8. 运维检查

查看最近一次结果：

```bash
sudo tail -n 100 /var/log/messages
```

脚本自身输出结构化摘要：

```text
summary pairs_seen=30 updated=2 skipped=28 failed=0 kms_calls=2 dry_run=0
```

重点关注：

| 指标 | 含义 |
| --- | --- |
| `updated` | 本次发生新增、轮换或本地修复的证书对 |
| `skipped` | generation 与本地 SHA-256 均未变化 |
| `failed` | 缺对象、下载失败、KMS 失败、PEM 错误或密钥不匹配 |
| `kms_calls` | 实际 KMS decrypt 次数；稳定状态下应为 0 |

---

## 9. 相关文档

- 解密与热加载完整设计：[06-decryption-and-hotload.md](06-decryption-and-hotload.md)
- 目录与路径：[03-layout.md](03-layout.md)
- IAM 与 KMS：[05-alternatives.md](05-alternatives.md)
- 部署与排障：[04-operations.md](04-operations.md)
