# nginx-gce-rolling — GCE Nginx 多租户配置与证书动态化

> 把「**滚动更新时解密证书**」的旧模型，改造成「**配置平面 / 证书平面 解耦 + 单点原子提交**」的动态模型。

---

## 1. 一句话结论

把 nginx 的运行时状态抽象成 **一个 release（一次发布）**，release 目录里同时包含
「team 配置」和「已解密的证书」。两个平面各自独立拉取、各自独立失败，
但**只允许一个 commit 步骤同时切换两者**——这就是解耦与耦合的最佳平衡点。

```
配置平面 (明文 conf)   ─┐
                        ├─→  release/<id>/  ─→  单次原子 symlink 切换  ─→  nginx -t  ─→  reload
证书平面 (KMS .en)     ─┘
                                        └─ 失败时：定向修复回路（只解一个）
```

---

## 1.1 已确认的前提（来自需求方）

| # | 前提 |
| --- | --- |
| **P1** | **平台级统一管控**：只有一个 KMS 控制面 / **一个 KMS keyring**，不做 per-team keyring |
| **P2** | Bucket 里证书 **平铺**在根目录：`<NAME>.cer.en` / `<NAME>.key.en` |
| **P3** | GCE 实例上解密后的材料 **平铺**在 `/etc/pki/tls/certs/` |
| **P4** | 配置由平台下发到 Bucket，实例 **每 5 分钟**轮询 |
| **P5** | 每个 Team 一个 `server` 块 + 一对独立证书（SNI 分发） |

> 这些前提已回写进 [docs/00-requirements.md](docs/00-requirements.md) §5.2，
> 并据此修正了 ADR D7（单把 key）与 [docs/03-layout.md](docs/03-layout.md) 的目录树。

---

## 2. 知识地图

### 2.1 阅读顺序

```mermaid
flowchart LR
    START(("我想搞懂<br/>这件事")) --> D00

    D00["00 需求与已确认前提<br/>R/N/AC + P1~P5"]
    D00 --> D02

    D02["02 解耦设计 ★<br/>解耦在获取，耦合在提交<br/>修复回路该放哪"]
    D02 --> D06
    D02 --> D07

    D06["06 解密与热加载 ★<br/>Q1~Q4 + 两层解密<br/>+ 修复回路"]
    D07["07 default server ★<br/>请求最终落到谁身上"]

    D06 --> D03
    D07 --> D03
    D03["03 目录树与路径<br/>Bucket / GCE / nginx 三棵树"]
    D03 --> D01["01 架构全景 + ADR"]
    D01 --> D04["04 部署 / 迁移 / 监控 / 排障"]
    D01 --> D05["05 方案对比与 IAM"]
    D04 --> CODE["实现<br/>agent/ nginx/ scripts/ bucket/"]
    D05 --> CODE
    CODE --> TST["tests/local_e2e.sh<br/>8 场景 29 断言"]
```

★ = 核心探索文档，建议优先读。

### 2.2 核心论点速查

| 你的问题 | 一句话答案 | 在哪 |
| --- | --- | --- |
| 配置和证书怎么既解耦又结合？ | 解耦在 **获取**，耦合在 **提交** | 02 |
| 加密的证书怎么被动态加载？ | 明文 **原子落地** + 一次 **全量 reload** | 06 §2~§3 |
| 证书解密失败了怎么办？ | 提交闸门内 **定向修复**；修不好就拒绝，**不 reload** | 06 §6.6 / 02 §4.1 |
| 一致性边界在哪？ | **整个配置树** —— reload 会全量重读所有配置和证书 | 06 §2.2 |
| 没有写 `default_server` 会怎样？ | 该 socket 上 **第一个** server 块成为默认，nginx **一声不吭** | 07 §3 |
| 未知域名的请求会去哪？ | 由 default server 决定；它 **绝不能有 `proxy_pass`** | 07 §4.3 |
| 证书在、但配置不在，请求会去哪？ | **和证书不在时完全一样** —— 都走 default server | 07 §4.1 |
| reload 失败和启动失败，哪个更致命？ | **启动失败** —— 冷启动会整台实例不可用 | 07 §5 |
| `nginx -t` 返回 0 就算配置正确吗？ | **不算** —— 还要扫 `conflicting server name` | 07 §7 |
| 证书与配置的一致性怎么保证？ | release manifest 是两个平面之间 **唯一的契约** | 02 §3.1 |

---

## 3. 文档索引

| 文档 | 内容 |
| --- | --- |
| [docs/00-requirements.md](docs/00-requirements.md) | 需求梳理（R1~R12 / N1~N8 / AC1~AC12）+ 已确认前提 P1~P5 |
| [docs/01-architecture.md](docs/01-architecture.md) | 总体架构、数据流、失败矩阵、ADR D1~D8 |
| [docs/02-decoupling-design.md](docs/02-decoupling-design.md) | **核心**：解耦方案设计、五道闸门、修复回路的位置论证 |
| [docs/03-layout.md](docs/03-layout.md) | 目录树（Bucket / GCE 文件系统 / nginx 配置树） |
| [docs/04-operations.md](docs/04-operations.md) | 部署、P0~P5 迁移、监控告警、排障手册 |
| [docs/05-alternatives.md](docs/05-alternatives.md) | 6 种候选方案对比与选型依据 + IAM/KMS 权限清单 |
| [docs/06-decryption-and-hotload.md](docs/06-decryption-and-hotload.md) | **核心探索**：解密与热加载的 Q1~Q4 拆解、两层解密、修复回路 |
| [docs/07-default-server-and-fallback.md](docs/07-default-server-and-fallback.md) | **核心探索**：default server 与兜底行为 —— 请求最终落到谁身上 |
| [docs/08-bucket-cert-decrypt-script.md](docs/08-bucket-cert-decrypt-script.md) | 独立脚本：增量解密 `gs://<bucket>/cert/` 下的证书，不负责 nginx 校验与 reload |

---

## 4. 代码索引

### 4.1 nginx 配置

| 文件 | 说明 |
| --- | --- |
| `nginx/nginx.conf` | 主配置（include 静态基线 + 动态 team 目录） |
| `nginx/conf.d/00-base.conf` | **静态兜底**：default_server + 独立端口健康检查（绝不含 proxy_pass） |
| `nginx/conf.d/teams/team1.fqdn.com.conf` | team1 子配置（SNI 独立证书 + 80→443） |
| `nginx/conf.d/teams/team2.fqdn.com.conf` | team2 子配置 |
| `nginx/snippets/ssl-common.conf` | 共享 TLS 参数（协议/cipher/session） |

### 4.2 Agent（核心实现）

| 文件 | 说明 |
| --- | --- |
| `agent/nginx_dynamic_agent.py` | 主进程：拉取 → 解密 → 校验 → 原子提交 → reload |
| `agent/manifest.py` | release manifest 模型 + 兼容旧 bucket 布局的推导模式 |
| `agent/certdecrypt.py` | KMS envelope 解密（gcloud CLI / KMS API 双后端） |
| `agent/certcheck.py` | 证书↔私钥配对、有效期、SNI/SAN 覆盖校验 |
| `agent/nginxctl.py` | 原子 symlink、`nginx -t`、reload、回滚 |
| `agent/bucket.py` | Bucket 只读访问层（gcs-cli / gcs-lib / 本地目录三种后端） |
| `agent/requirements.txt` | Python 依赖（可选，走 CLI 后端则无需依赖） |

### 4.3 脚本与运维

| 文件 | 说明 |
| --- | --- |
| `scripts/bootstrap.sh` | 冷启动：解密基线证书 → 切 symlink → 启动 nginx（失败可回落到镜像内基线） |
| `scripts/install.sh` | 把 agent / 配置 / systemd unit 安装到 GCE image |
| `scripts/nginx-dynamic-agent.service` | systemd unit（长驻 reconciler） |
| `scripts/crontab.example` | 无 systemd 时的 cron 变体 |
| `scripts/decrypt-bucket-certs.sh` | 独立增量解密 `gs://<bucket>/cert/`，不执行 nginx 校验或 reload |
| `bucket/upload-release.sh` | 发布侧：打包 → 加密 → 上传 → 生成 manifest |
| `bucket/release-manifest.example.json` | manifest 样例 |
| `tests/local_e2e.sh` | 本地端到端演练（假 Bucket + 假 KMS + stub nginx） |
| `tests/decrypt-bucket-certs_test.sh` | 独立解密脚本回归：幂等、轮换、dry-run、坏配对 |

---

## 5. 快速验证（本地 3 分钟跑通）

```bash
cd knowledge/webservice/nginx/nginx-gce-rolling
bash tests/local_e2e.sh
```

该脚本不依赖任何 GCP 资源：本地目录扮演 bucket，stub `nginx` 校验证书是否存在，
KMS 后端被替换为本地明文后端。**8 个场景 / 29 条断言**：

| # | 场景 | 期望 |
| --- | --- | --- |
| 1 | 首次 apply | release 生效，`current` 指向 `releases/R1`，证书可读，私钥 0600 |
| 2 | 幂等 | 第二次循环报告 `release_unchanged`，**不 reload** |
| 3 | 配置引用了未发布的证书 | `reason=missing_certificate`，旧版本继续服务 |
| 4 | 证书 SAN 不覆盖 server_name | `reason=certificate_san_mismatch`，旧版本继续服务 |
| 5 | cert 与 key 不配对 | `reason=cert_key_mismatch`，旧版本继续服务 |
| 6 | 证书轮换 | 新 release 原子切换，证书内容正确更新 |
| 7 | `--dry-run` | 只校验不生效，线上版本不动 |
| 8 | legacy 模式（bucket 无 manifest） | 自动降级为扫配置推导依赖，解密并发布成功 |

---

## 6. 与现状的差异（滚动更新 → 动态化）

| 维度 | 现状 | 目标 |
| --- | --- | --- |
| 证书解密时机 | 每次 rolling（镜像内密文 → 启动时解密） | 每次 release 变更（bucket 密文 → 运行时解密） |
| 配置文件来源 | 镜像内 / 手工分发 | bucket 明文，周期拉取 |
| 变更生效时间 | 天级（等 rolling） | 分钟级（默认 5 min 轮询） |
| 一致性保证 | 隐式（同一镜像） | 显式（manifest + release 原子切换） |
| 失败影响面 | 一台实例 | 一台实例，且自动保留上一版本 |
| 证书轮换 | 需重新打镜像 | 只需上传新 release |
| 客户端感知 | 连接断开 | **无感**（旧 worker 处理完存量连接） |

---

## 7. 已知 gap（文档已定，实现未跟上）

文档里的结论有一部分还没有落到代码里。落地时需要补：

| # | Gap | 文档依据 |
| --- | --- | --- |
| 1 | 代码用 **P2**（目录级 symlink），文档结论推荐 **P3**（文件级 symlink 穿过 `current`） | 03 §2.3 / 06 §5.2 |
| 2 | agent **只判断 `nginx -t` 的退出码**，没有扫 warning（`conflicting server name` 会漏过） | 07 §7 / 07 §8.3 |
| 3 | agent 没有 **default server 存在性检查**，也没有 **default server 禁 `proxy_pass`** 的静态策略检查 | 07 §8.3 |
| 4 | agent 没有 **证书修复回路**（`nginx -t` 失败后定向补一个证书） | 06 §6.6 / 02 §4.1 |

> 需求方当前的要求是「只做探索，不做实施」，
> 因此这四条 **有意保留为 gap**，实现时按上表对应的文档补齐即可。
