# 04 — 部署、迁移、监控与排障

---

## 1. 部署到 GCE image

### 1.1 目录准备

```bash
# 在 image 构建脚本里
install -d -m 0755 /opt/nginx-dynamic/agent
install -d -m 0755 /var/lib/nginx-dynamic/{releases,state,logs}
install -d -m 0755 /etc/nginx/conf.d/teams
install -d -m 0755 /etc/pki/tls/{certs,private}

cp agent/*.py /opt/nginx-dynamic/agent/
install -m 0755 scripts/bootstrap.sh /opt/nginx-dynamic/bootstrap.sh
install -m 0644 scripts/nginx-dynamic-agent.service /etc/systemd/system/
```

### 1.2 迁移现有目录为 symlink（**一次性，注意顺序**）

```bash
# ⚠️ 必须先备份现有内容到 baseline release，再做 symlink
BASELINE=/var/lib/nginx-dynamic/releases/baseline-$(date +%Y%m%d%H%M%S)
install -d -m 0755 $BASELINE/{conf/teams,certs,private}
cp -a /etc/nginx/conf.d/teams/*.conf $BASELINE/conf/teams/ 2>/dev/null || true
cp -a /etc/pki/tls/certs/*     $BASELINE/certs/ 2>/dev/null || true
cp -a /etc/pki/tls/private/*   $BASELINE/private/ 2>/dev/null || true
chmod 0700 $BASELINE/private; chmod 0600 $BASELINE/private/* 2>/dev/null || true

rm -rf /etc/nginx/conf.d/teams /etc/pki/tls/certs /etc/pki/tls/private
ln -s /var/lib/nginx-dynamic/current/conf/teams /etc/nginx/conf.d/teams
ln -s /var/lib/nginx-dynamic/current/certs     /etc/pki/tls/certs
ln -s /var/lib/nginx-dynamic/current/private   /etc/pki/tls/private

ln -s $BASELINE /var/lib/nginx-dynamic/current
nginx -t && systemctl reload nginx
```

> 如果 `/etc/pki/tls/certs` 原本是发行版自带目录且含系统 CA bundle，
> 先把系统 CA 单独放到 `/etc/pki/ca-trust/extractors` 或 `/etc/ssl/certs`，
> 不要混进 release 目录（release 会整体切换，系统 CA 应该保持稳定）。

### 1.3 systemd

```bash
systemctl daemon-reload
systemctl enable --now nginx-dynamic-agent
systemctl status nginx-dynamic-agent
journalctl -u nginx-dynamic-agent -f
```

---

## 2. 冷启动（bootstrap）流程

```mermaid
sequenceDiagram
    participant B as systemd
    participant S as bootstrap.sh
    participant A as agent
    participant G as GCS / KMS
    participant N as nginx

    B->>S: nginx-dynamic-agent.service (Before=nginx)
    S->>S: mkdir -p 状态目录 / 建立 symlink 骨架
    S->>A: agent --once --bootstrap
    A->>G: 拉 manifest + conf + .en
    A->>G: KMS decrypt
    A->>A: 证书自检 + 依赖校验
    A->>A: nginx -t（候选态）
    A->>A: 原子切换 current
    A-->>S: ok
    S->>N: systemctl start nginx
    Note over S: 若 A 失败 → 回落 baseline release（N7）
    B->>A: nginx-dynamic-agent.service (启动长驻 reconciler)
```

**回落逻辑**：bootstrap 失败时不阻塞实例启动，改用 baseline release
（镜像里烘焙的那份），保证实例能起来、能服务，等下一轮 reconciler 修好。

---

## 3. 从现状迁移（分阶段）

| 阶段 | 动作 | 回滚方式 |
| --- | --- | --- |
| **P0 准备** | 部署 agent 到现有 image（不启用），配置 SA 与 KMS 权限 | 卸载 |
| **P1 双写** | 发布侧开始同时上传 `conf/` 与 `certs/*.en` 到 bucket，**不改任何实例** | 删对象 |
| **P2 影子运行** | agent 以 `--dry-run` 运行：只拉取+校验+写日志，**不切换** | 关 agent |
| **P3 灰度** | 1 台实例开启切换（`--state-dir` 独立），观察 24h | 把 current 指回 baseline |
| **P4 全量** | 所有实例开启；rolling 频率降到「仅镜像/OS 变更」 | 回退到旧 agent |
| **P5 收尾** | 停止把证书烘焙进新镜像（保留 baseline 作为冷启动兜底） | — |

**P2 影子模式的命令**：

```bash
python3 /opt/nginx-dynamic/agent/nginx_dynamic_agent.py \
  --bucket gs://clienta-env-region-nginx \
  --once --dry-run --verbose
```

---

## 4. 监控与告警

### 4.1 日志

agent 输出 **JSON Lines** 到 stdout（journald 自动采集 → Cloud Logging）与文件：

```json
{"ts":"2026-06-12T10:00:03Z","level":"info","event":"release_applied","release_id":"R20260612T100000Z-a1b2c3","teams":2,"duration_ms":8421}
{"ts":"2026-06-12T10:00:11Z","level":"error","event":"release_rejected","release_id":"R20260612T100000Z-zzz","reason":"cert_key_mismatch","team":"team2"}
```

### 4.2 指标文件

```bash
cat /var/lib/nginx-dynamic/state/metrics.json
```

```json
{
  "last_success_ts": 1781354403,
  "last_attempt_ts": 1781354700,
  "applied_release_id": "R20260612T100000Z-a1b2c3",
  "last_error": null,
  "consecutive_failures": 0,
  "kms_decrypt_calls": 0,
  "reloads": 3
}
```

### 4.3 建议告警

| 告警 | 条件 | 严重度 |
| --- | --- | --- |
| `NginxDynamicAgentStale` | `now - last_success_ts > 15min` | P2 |
| `NginxDynamicAgentConsecutiveFailures` | `consecutive_failures >= 3` | P1 |
| `NginxCertExpiringSoon` | 任一证书 `not_after - now < 14d` | P2（< 3d 升 P1） |
| `NginxCertExpired` | `not_after < now` | P1 |
| `NginxReleaseRejected` | 出现 `release_rejected` 日志 | P1 |
| `NginxCertKeyMismatch` | cert/key 不配对 | P1 |
| `NginxReleaseLag` | bucket manifest 的 `created_at` 距今 > 30min 仍未 apply | P2 |

### 4.4 证书到期巡检

```bash
# 列出当前 release 中所有证书的到期时间
for c in /var/lib/nginx-dynamic/current/certs/*.cer; do
  printf '%-40s %s
' "$(basename $c)" "$(openssl x509 -in $c -noout -enddate | cut -d= -f2)"
done
```

---

## 5. 排障手册

### 5.1 「配置改了没生效」

```bash
# 1. 当前生效的 release
cat /var/lib/nginx-dynamic/state/applied.json
readlink -f /var/lib/nginx-dynamic/current

# 2. bucket 上的 manifest release_id
gcloud storage cat gs://<bucket>/release-manifest.json | jq -r .release_id

# 3. agent 最近一次尝试的结论
tail -50 /var/log/nginx-dynamic-agent.log | jq -c '{ts,level,event,reason}'
```

如果 2 ≠ 1，说明 agent 没有成功 apply，看日志里的 `release_rejected` 的 `reason`。

### 5.2 「reload 后 502」

```bash
# nginx 实际加载的配置与证书是否一致
nginx -T 2>&1 | grep -E 'server_name|ssl_certificate' | head -40
# 证书文件是否可读
sudo -u nginx openssl x509 -in /etc/pki/tls/certs/<name>.cer -noout -subject
# 后端连通性
curl -sv --resolve <host>:443:<nginx_ip> https://<host>/ 2>&1 | head
```

### 5.3 「KMS 解密失败」

```bash
gcloud kms decrypt \
  --ciphertext-file=/tmp/x.en --plaintext-file=/tmp/x.out \
  --project=<p> --location=<l> --keyring=<r> --key=<k>
```

| 报错 | 原因 | 处理 |
| --- | --- | --- |
| `PERMISSION_DENIED` | SA 缺 `cloudkms.cryptoKeyVersions.useToDecrypt` | 见 [05-alternatives](05-alternatives.md) 的 IAM 章节 |
| `NOT_FOUND` | keyring/key 名错，或跨 project | 核对 manifest 的 `kms_key` |
| `DISABLED` | key 版本被禁用 | 换 key 版本或启用 |
| `INVALID_ARGUMENT` | 密文格式不对（不是 KMS envelope 格式） | 确认发布侧用的是 `gcloud kms encrypt` |

### 5.4 「证书明明是新的，却报不匹配」

```bash
# 公钥指纹对比
openssl x509 -in cert.cer -noout -pubkey | openssl pkey -pubin -outform DER | sha256sum
openssl pkey  -in key.key  -pubout -outform DER | sha256sum
```

两个 sha256 必须一致。

### 5.5 「配置引用了不存在的证书」

agent 日志里 `reason=missing_certificate`，会明确给出
`referenced=/etc/pki/tls/certs/xxx.cer`。检查：

- manifest 里该 team 的 `cert_object` / `key_object` 是否写对；
- 配置里的路径 basename 与 manifest 的 `name` 是否一致；
- legacy 模式下检查 basename + `.en` 约定是否被破坏。

---

## 6. 常用运维命令

```bash
# 手动跑一轮
systemctl start nginx-dynamic-agent      # 一次性服务类型，或直接调 agent --once
python3 /opt/nginx-dynamic/agent/nginx_dynamic_agent.py --bucket gs://<bucket> --once --verbose

# 查看将生效的候选配置（不切换）
python3 /opt/nginx-dynamic/agent/nginx_dynamic_agent.py --bucket gs://<bucket> --once --dry-run

# 回滚到上一个 release
PREV=$(ls -1t /var/lib/nginx-dynamic/releases/ | grep -v staging | sed -n 2p)
ln -sfn releases/$PREV /var/lib/nginx-dynamic/current.tmp && mv -Tf /var/lib/nginx-dynamic/current.tmp /var/lib/nginx-dynamic/current
nginx -t && nginx -s reload

# 清理旧 release（保留最近 3 个）
```

---

## 7. 容量与成本

| 项 | 估算 | 说明 |
| --- | --- | --- |
| release 目录大小 | N_teams × (conf 4KB + cert 8KB + key 4KB) | 100 个 team ≈ 1.6 MB/版本 |
| 保留版本数 | 3 | 可调 `--keep-releases` |
| KMS 调用 | 每次变更 N_teams 次 | 无变更时 0 次（幂等短路） |
| GCS 读取 | 每次变更 N_teams × 3 个对象 | 无变更时只读 1 个 manifest 对象 |
| reload 频率 | 仅变更时 | 避免每 5 min reload 造成的连接抖动与缓存失效 |

---

## 8. 相关文档

- 目录树：[docs/03-layout.md](03-layout.md)
- 解耦设计：[docs/02-decoupling-design.md](02-decoupling-design.md)
- IAM / KMS 权限：[docs/05-alternatives.md](05-alternatives.md)
