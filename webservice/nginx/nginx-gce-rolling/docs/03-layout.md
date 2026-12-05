# 03 — 目录树与文件路径规范

> 三棵树：**Bucket 树**（真源）、**GCE 文件系统树**（运行时）、**nginx 配置树**（逻辑）。
>
> 本文按 **已确认的前提** 描述（见 [docs/00-requirements.md](00-requirements.md) §5.2）：
> Bucket 里证书 **平铺**在根目录；GCE 上解密后的材料 **平铺**在 `/etc/pki/tls/certs/`；
> 平台级 **一把 KMS key**。
>
> 指针策略的完整推导见 [docs/06-decryption-and-hotload.md](06-decryption-and-hotload.md) §5。

---

## 1. Bucket 树（gs://clienta-env-region-nginx/）

### 1.1 当前布局（平铺）

```
gs://clienta-env-region-nginx/
├── team1-wildcard.cer.en          # ★ 平铺在根目录
├── team1-wildcard.key.en
├── team2-wildcard.cer.en
├── team2-wildcard.key.en
├── conf/
│   ├── team1.fqdn.com.conf        # nginx 子配置（明文）
│   └── team2.fqdn.com.conf
└── release-manifest.json          # ← 推荐新增：release 的唯一入口
```

**对象名的推导规则**（不需要额外维护映射表）：

| 配置里引用的路径 | Bucket 对象名 |
| --- | --- |
| `/etc/pki/tls/certs/team1-wildcard.cer` | `team1-wildcard.cer.en` |
| `/etc/pki/tls/certs/team1-wildcard.key` | `team1-wildcard.key.en` |

规则：**取 basename + `.en`**。

> **落地文件名** = 密文对象名去掉 `.en`。
> agent 必须核对它与配置里引用的 basename **完全一致**，不一致就拒绝切换
> （否则会出现「配置说 A、证书是 B」的错配）。

### 1.2 可选演进：按目录归置

```
gs://clienta-env-region-nginx/
├── release-manifest.json
├── conf/*.conf
└── certs/*.en          # 从根目录挪进 certs/，便于 IAM 条件收敛
```

演进代价很小：manifest 里写显式对象路径即可，
**旧布局继续可用**（agent 的 legacy 模式会自动反推）。
好处是 `certs/` 可以单独配 IAM 条件。

---

## 2. GCE 实例文件系统树

### 2.1 运行时路径（保持现状）

现状是 **平铺** 在 `/etc/pki/tls/certs/`：

```
/etc/pki/tls/certs/team1-wildcard.cer      # 明文证书
/etc/pki/tls/certs/team1-wildcard.key      # 明文私钥
/etc/pki/tls/certs/team2-wildcard.cer
/etc/pki/tls/certs/team2-wildcard.key
```

> ⚠️ 证书与私钥 **同目录** 意味着没法给私钥单独一个 `0700` 目录。
> 缓解：私钥文件本身给 `0600`，且 nginx 只在 master 解析期读取它
> （worker 运行期不需要），所以权限暴露面很小。
> 若将来允许调整目录结构，拆成 `certs/` + `private/` 更好（见 §2.3）。

### 2.2 release 存储（agent 唯一可写区）

```
/var/lib/nginx-dynamic/                       # ★ release 存储
├── current -> releases/R20260612T100000Z-a1b2c3     # ← 原子切换点
├── releases/
│   ├── R20260612T100000Z-a1b2c3/
│   │   ├── conf/
│   │   │   └── teams/
│   │   │       ├── team1.fqdn.com.conf
│   │   │       └── team2.fqdn.com.conf
│   │   ├── tls/                     # ← 镜像运行时 TLS 目录的结构
│   │   │   └── certs/
│   │   │       ├── team1-wildcard.cer
│   │   │       ├── team1-wildcard.key
│   │   │       ├── team2-wildcard.cer
│   │   │       └── team2-wildcard.key
│   │   └── RELEASE.json              # 该 release 的元信息
│   ├── R20260605T080000Z-9f8e7d/     # 上一版（保留用于回滚）
│   └── ...
├── state/
│   ├── applied.json                  # 已生效的 release_id
│   ├── metrics.json                  # 指标快照
│   └── agent.lock                    # flock 互斥
└── logs/agent.log
```

**为什么 release 里放一个 `tls/` 子树来镜像运行时布局？**

因为「文件到底放 `certs/` 还是 `private/`」是 **现状决定的**，
agent 不应该把这个假设写死在代码里。镜像之后：

- agent 只做一件事：把解密产物按 **配置引用的相对位置** 放进 `tls/`；
- 依赖校验时按同样的相对位置逐条核对；
- 将来目录结构调整（拆 `private/`），agent 逻辑不用改。

### 2.3 指针策略：把「运行时路径」接到 release 上

要让 **绝对路径不变** 而内容能整体切换，只有 symlink 一条路。三种粒度：

| 策略 | 形态 | 原子性 | 碰系统目录 | 结论 |
| --- | --- | --- | --- | --- |
| **P1** 整棵 | `/etc/pki/tls -> current/tls` | ✓ | ✗ 与发行版 CA 信任库冲突 | ✗ |
| **P2** 每目录 | `/etc/pki/tls/certs -> current/tls/certs` | ✓ | 取决于该目录内容 | △ |
| **P3** 每文件 | `/etc/pki/tls/certs/team1.cer -> current/tls/certs/team1.cer` | ✓ | ✓ 完全不碰 | **✓** |

**P3 的关键性质**：所有文件级指针都 **穿过 `current`**，
所以 **切换 `current` 一次 = 全部文件同时切换**，原子性与 P1/P2 等价，
但完全不触碰系统目录（RHEL 的 `ca-bundle.crt` 原样保留）。

> 代价：每个 team 两个符号链接（100 team = 200 个），新增 team 时要先建好（会短暂悬空，
> 但此刻没有配置引用它，无害）。

推导细节见 [docs/06-decryption-and-hotload.md](06-decryption-and-hotload.md) §5。

### 2.4 nginx 配置树

```
/etc/nginx/nginx.conf
│
├── http {}
│   ├── include /etc/nginx/mime.types;
│   ├── include /etc/nginx/conf.d/00-base.conf;         # 静态基线（含 default_server）
│   └── include /etc/nginx/conf.d/teams/*.conf;          # ★ 动态 team 配置（glob）
│
└── 每个 team 一个 server 块
    ├── listen 443 ssl;
    ├── server_name *.team1.fqdn.com;
    ├── ssl_certificate     /etc/pki/tls/certs/team1-wildcard.cer;
    ├── ssl_certificate_key /etc/pki/tls/certs/team1-wildcard.key;
    └── location / { proxy_pass https://<backend>:443; ... }
```

### 2.5 SNI 与 default server（已单独成章）

- 多个 `server` 块都 `listen 443 ssl` 时，nginx 用 **SNI** 选证书、用 **Host** 选虚拟主机，
  **两者是独立的两件事**；
- 因此每个 team 的 `server_name` 必须 **互不重叠**；
- `00-base.conf` 里的 `default_server` 兜底必须 **静态**（在镜像里，不在 release 里），
  且 **绝不能有 `proxy_pass`**；
- 兜底证书放在 **镜像内的静态路径**（如 `/etc/nginx/tls/default/`），
  **不要放进 release** —— 否则任何不含它的 release 都会让 `nginx -t` 失败；
- nginx 的通配 `server_name` 只支持 `*.example.com` 或 `.example.com` 两种形式，
  `*.team1.fqdn.com` 合法（只匹配一级子域）。

> **完整推导（请求最终落到谁身上、配置×证书×请求矩阵、
> `nginx -t` 返回 0 不代表配置正确、reload vs 冷启动的失败传播等）见
> [docs/07-default-server-and-fallback.md](07-default-server-and-fallback.md)。**

### 2.6 权限

```
/var/lib/nginx-dynamic/releases/<id>/conf            0755 root:root
/var/lib/nginx-dynamic/releases/<id>/tls             0755 root:root
/var/lib/nginx-dynamic/releases/<id>/tls/certs/*.cer 0644
/var/lib/nginx-dynamic/releases/<id>/tls/certs/*.key 0600   ← 私钥
```

nginx master 以 root 启动、worker 以 `nginx` 用户运行；
worker 在 **配置解析阶段**（master 进程）就已经把证书读进内存了，
worker 不需要读私钥文件 —— 所以 0600 完全可行。

---

## 3. 路径规范速查

| 概念 | 路径 |
| --- | --- |
| 配置片段（动态） | `/etc/nginx/conf.d/teams/*.conf` |
| 配置片段（静态） | `/etc/nginx/conf.d/*.conf` |
| 证书与私钥（运行时） | `/etc/pki/tls/certs/<NAME>.cer` / `<NAME>.key` |
| release 根 | `/var/lib/nginx-dynamic` |
| 当前 release | `/var/lib/nginx-dynamic/current` |
| 状态 | `/var/lib/nginx-dynamic/state/applied.json` |
| 指标 | `/var/lib/nginx-dynamic/state/metrics.json` |
| Bucket manifest | `gs://<bucket>/release-manifest.json` |
| Bucket 密文（当前） | `gs://<bucket>/<NAME>.cer.en` |
| Bucket 密文（可选演进） | `gs://<bucket>/certs/<NAME>.cer.en` |

---

## 4. 相关文档

- 需求与已确认前提：[docs/00-requirements.md](00-requirements.md)
- 架构：[docs/01-architecture.md](01-architecture.md)
- 解耦设计：[docs/02-decoupling-design.md](02-decoupling-design.md)
- **解密与热加载深度探索**：[docs/06-decryption-and-hotload.md](06-decryption-and-hotload.md)
- 部署与排障：[docs/04-operations.md](04-operations.md)
- 方案对比与 IAM：[docs/05-alternatives.md](05-alternatives.md)
