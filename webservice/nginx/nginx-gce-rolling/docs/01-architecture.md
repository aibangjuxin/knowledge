# 01 — 总体架构

---

## 1. 全景图

```mermaid
flowchart TB
    subgraph Pub["发布侧（人或 CI）"]
        CONF["conf/teamN.conf<br/>明文 nginx 配置"]
        CERT["certs/teamN.cer.en<br/>certs/teamN.key.en<br/>KMS envelope 密文"]
        MAN["release-manifest.json<br/>release_id + 依赖清单 + sha256"]
        CONF --> UPLOAD["upload-release.sh"]
        CERT --> UPLOAD
        UPLOAD --> MAN
    end

    subgraph GCS["GCS Bucket (gs://clienta-env-region-nginx)"]
        B_CONF["conf/*.conf"]
        B_CERT["certs/*.en"]
        B_MAN["release-manifest.json"]
    end

    subgraph GCE["GCE Instance"]
        subgraph Agent["nginx-dynamic-agent (单进程, 两平面)"]
            P1["配置平面<br/>fetch config (明文)"]
            P2["证书平面<br/>fetch .en → KMS decrypt"]
            JOIN["提交闸门 Commit Gate<br/>唯一的写入者"]
            P1 --> JOIN
            P2 --> JOIN
        end
        STORE["/var/lib/nginx-dynamic/<br/>releases/<id>/{conf,certs,private}"]
        LINK["current → releases/<id><br/>（原子 symlink）"]
        RUNTIME["/etc/nginx/conf.d/teams → current/conf/teams<br/>/etc/pki/tls/certs → current/certs<br/>/etc/pki/tls/private → current/private"]
        NGX["nginx master / workers"]
        JOIN --> STORE --> LINK --> RUNTIME --> NGX
    end

    MAN --> B_MAN
    CONF --> B_CONF
    CERT --> B_CERT
    B_MAN --> P1
    B_MAN --> P2
    B_CONF --> P1
    B_CERT --> P2
    JOIN -->|"nginx -t 通过后"||"nginx -s reload"| NGX
```

---

## 2. 组件职责

| 组件 | 职责 | 明确 **不** 负责 |
| --- | --- | --- |
| **配置平面**（agent 内一个 worker） | 拉取 manifest 声明的 conf 对象、校验 sha256、写入 release 目录 | 不解密、不碰 `/etc/pki`、不做 nginx 操作 |
| **证书平面**（agent 内一个 worker） | 拉取 `.en` 密文、调 KMS 解密、落盘到 release 目录、**做证书自检**（配对/有效期/SAN） | 不解析 nginx 配置、不做 nginx 操作 |
| **提交闸门 Commit Gate** | 唯一允许改动「运行时路径」的组件：切 symlink → `nginx -t` → reload → 记状态 | 不下载、不解密 |
| **nginx** | 消费 release 目录的内容 | 不关心 release 概念 |

> **关键不变式**：
> `/etc/nginx/conf.d/teams`、`/etc/pki/tls/certs`、`/etc/pki/tls/private` 三个运行时路径
> **永远指向同一个 `current`**，因此永远自洽（配置与证书同版本）。
> 切换是 **一次 rename(2)**，不存在「配置已新、证书还旧」的中间态。

---

## 3. 数据流：一次成功的变更

```
t0  发布侧上传 conf + 加密证书 + 更新 manifest（release_id = R2）
t0+ agent 轮询到 manifest，release_id(R2) != applied(R1)
t1  证书平面: 下载 *.en → KMS decrypt → releases/R2/certs/*.cer, releases/R2/private/*.key
t2  证书自检: cert↔key 配对? 未过期? SAN 覆盖 server_name?  → 任一失败则整个 release 作废
t3  配置平面: 下载 conf/*.conf → releases/R2/conf/teams/*.conf
t4  依赖校验: 解析 conf 中的 ssl_certificate / ssl_certificate_key，
              确认每个路径在 releases/R2/certs + releases/R2/private 中存在  ← R9 的落点
t5  落盘 staging → fsync → rename 成 releases/R2（目录级原子）
t6  Commit Gate:
      a. 记录 previous = readlink(current)
      b. atomic_symlink(current → releases/R2)
      c. nginx -t                      ← 失败则 (d)
      d. 失败 → atomic_symlink(current → previous)；不动运行中的 nginx；告警；结束
      e. 成功 → nginx -s reload         ← graceful，旧 worker 处理完存量连接再退出
      f. 写 state/applied.json = {release_id: R2, applied_at: ...}
t7  清理：保留最近 N 个 release（含 previous）
```

---

## 4. 失败矩阵

| 故障 | 平面 | 影响 | 系统行为 |
| --- | --- | --- | --- |
| Bucket 不可达 | 两平面 | 无 | 保留旧 release，不 reload，不影响服务 |
| KMS 权限被拒 / 解密失败 | 证书平面 | 该 release 作废 | **配置平面独立完成**（已下载的 conf 留在 staging 供诊断），不切换 |
| 证书过期 / cert-key 不配对 | 证书平面 | 该 release 作废 | 拒绝切换 + 告警 |
| 配置语法错误 | 配置平面 | 该 release 作废 | `nginx -t` 失败 → 拒绝切换 + 告警 |
| 配置引用缺失证书 | 提交闸门 | 该 release 作废 | 依赖校验失败 → 拒绝切换 + 告警 |
| `nginx -t` 通过但 reload 失败 | 提交闸门 | — | `current` 已指向新 release 但 nginx 仍跑旧配置；下一轮重试（applied 未更新） |
| 磁盘满 | 两平面 | 无 | staging 清理失败告警，保留旧 release |
| 磁盘被写坏（截断的证书） | 证书平面 | 该 release 作废 | sha256 校验失败 → 拒绝 |
| 多实例同时拉取 | 各实例独立 | — | 每个实例用自己的 SA 与自己的 state，无冲突 |

---

## 5. 与「滚动更新」模型的对比

```mermaid
flowchart LR
    subgraph Old["现状：rolling"]
        O1["打新镜像<br/>内含密文证书"] --> O2["rolling 替换实例"] --> O3["启动脚本解密<br/>→ /etc/pki/tls"] --> O4["nginx 启动"]
        O4 -.->|"每次改配置都要重走一遍"| O1
    end
    subgraph New["目标：reconciler"]
        N1["上传 release 到 Bucket"] --> N2["agent 检测 release_id 变化"]
        N2 --> N3["解密 + 校验 + 原子切换"] --> N4["nginx reload"]
        N4 -.->|"改配置不再重走"| N1
    end
```

| | 现状 | 目标 |
| --- | --- | --- |
| 配置变更 | 重新打镜像 + rolling | 上传对象，改 manifest |
| 证书变更 | 重新打镜像 + rolling | 上传 `.en`，改 manifest |
| 解密时机 | 实例启动时（一次性） | 每次 release 变更时（按需） |
| 生效延迟 | 天 | ≤ 5 min |
| 一致性 | 靠「同一镜像」隐式保证 | 靠 manifest + 原子切换显式保证 |
| 冷启动 | 依赖镜像内密文 | 依赖 bucket（失败可回落镜像基线，见 N7） |

---

## 6. 关键设计决策（ADR 摘要）

| # | 决策 | 理由 | 备选与否决理由 |
| --- | --- | --- | --- |
| D1 | 用 **manifest** 描述 release | 显式表达「配置 ↔ 证书」的依赖关系与版本绑定 | 纯「扫配置推断证书」→ 无法表达「证书尚未发布」，且要下载全部配置才知道要解哪些密文 |
| D2 | **单 symlink 原子切换** 整个 release | 配置与证书天然同版本 | 逐文件覆盖 → 存在混合版本中间态；多 symlink 分别切换 → 同样有中间态 |
| D3 | **reconciler（拉取期望态）** 而非 cron 盲拉 | 幂等、无变更零开销、可重放 | cron 盲拉 → 每 5 min 全量下载 + 全量 KMS 解密 + 每次 reload |
| D4 | 校验与提交 **合并为一个事务** | `nginx -t` 必须在「候选内容已可见」的前提下才有意义 | 先校验再切换 → 校验的不是将要生效的内容 |
| D5 | 证书平面 **自带证书语义校验** | 证书坏了应当在这里被拦下，而不是等 nginx -t | 全部丢给 nginx -t → 错误信息难懂，且过期证书 nginx 不报错 |
| D6 | 保留 **私钥目录独立 0700** | 最小暴露 | 与证书同目录 0755 → 私钥权限过宽 |
| D7 | **平台级单把 KMS key**（不做 per-team keyring） | 平台统一管控，IAM/审计/轮转只有一套；真正的安全边界是「谁能拿到明文」，不是「key 怎么分桶」 | per-team keyring → IAM 与审计复杂度 × team 数，收益有限；已由需求方明确排除 |
| D8 | 证书不可用时，由 **提交闸门** 发起 **定向修复**（只解一个），而不是重跑整个批量 | 精准、低成本、不破坏事务；且能覆盖「文件在但损坏」这类批量阶段发现不了的问题 | 修复器做成独立守护进程 → 与提交事务抢写，破坏 release 不可变性；放进配置平面 → 破坏解耦 |

---

## 7. 相关文档

- 解耦的详细论证与「如何密切结合」：[docs/02-decoupling-design.md](02-decoupling-design.md)
- 目录树：[docs/03-layout.md](03-layout.md)
- 部署 / 监控 / 排障：[docs/04-operations.md](04-operations.md)
- 方案选型：[docs/05-alternatives.md](05-alternatives.md)
