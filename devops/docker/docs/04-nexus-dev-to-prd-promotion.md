
# Nexus Dev → Nexus PRD 镜像晋级链路（合规方案）

> **一句话结论**
> ★ 合规的晋级不是「把镜像推过去」，而是「**以 Digest 为唯一身份、由非人账号在受控流水线里做一次无损复制，并在复制前后各设一道可审计的门禁**」。
> ★ 三条铁律：**Build Once（只在 Dev 构建一次）／ Promote Not Rebuild（PRD 阶段绝不重新构建）／ Copy By Digest（复制按 `sha256:` 走，禁止 `:latest` 之类浮动标签）**。
> ★ 人工 `docker pull/tag/push` 走这条路，是合规审计里最常见的「来源不可追溯」根因。

---

## 目录

- [1. 先把需求梳理清楚](#1-先把需求梳理清楚)
- [2. 目标架构与数据流](#2-目标架构与数据流)
- [3. 四层门禁（Promotion Gate）设计](#3-四层门禁promotion-gate设计)
- [4. 复制环节：怎么做到无损](#4-复制环节怎么做到无损)
- [5. Nexus 侧的权限与不可变治理](#5-nexus-侧的权限与不可变治理)
- [6. PRD Nexus → GAR → GKE 的衔接](#6-prd-nexus--gar--gke-的衔接)
- [7. 流水线参考实现](#7-流水线参考实现)
- [8. 审计留痕：合规检查会看什么](#8-审计留痕合规检查会看什么)
- [9. 回滚与应急通道](#9-回滚与应急通道)
- [10. 常见坑点清单](#10-常见坑点清单)
- [11. 落地路线（分三步走）](#11-落地路线分三步走)
- [12. 交叉引用](#12-交叉引用)

---

## 1. 先把需求梳理清楚

你描述的现状可以抽象成这条链路：

```mermaid
flowchart LR
    A["开发者提交代码"] --> B["Dev CI 构建镜像"]
    B --> C["Nexus Dev<br/>docker-hosted"]
    C -.->|"当前靠人工 pull/tag/push"| D["Nexus PRD<br/>docker-hosted"]
    D --> E["同步任务<br/>Nexus PRD → GAR"]
    E --> F["GAR<br/>container repo"]
    F --> G["GKE PRD<br/>Pod 拉取"]
```

需求本体其实有 **6 条**，其中只有第 1 条是「功能需求」，其余 5 条都是「合规需求」：

| # | 需求 | 性质 | 判定标准 |
|:--|:--|:--|:--|
| 1 | Dev 镜像要能进 PRD Nexus | 功能 | PRD Nexus 中存在该镜像且可拉取 |
| 2 | **PRD 镜像必须来自 Dev 的同一个构建产物** | 合规 | Dev 与 PRD 的 `sha256` digest 完全一致 |
| 3 | **PRD 阶段不得重新构建** | 合规 | 构建日志只出现在 Dev 流水线；PRD 无 build 动作 |
| 4 | **晋级必须有人工审批留痕 + 扫描报告绑定** | 合规 | 每条晋级记录含审批单号、扫描报告 ID、扫描时间 |
| 5 | **禁止个人账号直接写 PRD 仓库** | 合规 | PRD Nexus 的 push 事件全部来自服务账号 |
| 6 | **晋级与同步到 GAR 的动作要各自可审计** | 合规 | 源 digest、目标 digest、触发人、时间戳齐全 |

> **注意需求 2 和 3 才是这套方案的核心。**
> 大多数人以为「合规」=「加个审批」，其实不。审批只能保证「有人同意」，
> 真正保证「跑在 PRD 的东西 = Dev 验过的那份东西」的是 **digest 一致性**。
> 没有 digest 约束，审批就是个空壳。

### 你的核心疑问的直接回答

> 「对于我的 Nexus，**合规合法的流程**应该是怎么把 Nexus Dev 的 image 推到 PRD Nexus？」

答案不是「用某个命令」，而是「**用哪条流水线**」：

- ❌ 不是「用某个更规范的命令」—— 命令层面 `crane` 和 `docker` 都一样能推。
- ✅ 而是「**谁推、推什么、凭什么推、推完留下什么**」这四件事被固定下来：
  1. **谁推**：CI 里的 Promotion Runner 服务账号（不是人）
  2. **推什么**：`repo@sha256:xxxx`（digest 引用，不是 tag）
  3. **凭什么推**：门禁校验（扫描 / 签名 / 审批）全绿才放行
  4. **推完留下什么**：一条含源/目标 digest、审批单、扫描 ID 的审计记录

---

## 2. 目标架构与数据流

```mermaid
flowchart TB
    subgraph Dev["Dev 环境（低信任）"]
        A["开发者 PR"] --> B["Dev CI<br/>构建 + SAST / DAST / FOSS"]
        B --> C["镜像推送<br/>nexus-dev.internal/app@sha256"]
        B --> D["扫描报告<br/>IQ / Trivy / Wiz"]
        B --> E["签名 + SBOM<br/>Cosign / Syft"]
    end

    subgraph Gate["Promotion Gate（唯一放行口）"]
        G1["G1 扫描门禁<br/>报告绑定 digest"]
        G2["G2 签名门禁<br/>验签 + provenance"]
        G3["G3 审批门禁<br/>变更单 / Release PR"]
        G4["G4 复制执行<br/>digest 无损 copy"]
    end

    subgraph Prd["PRD 环境（受控）"]
        H["Nexus PRD<br/>nexus-prd.internal/app@sha256"]
    end

    subgraph Prod["生产消费"]
        I["同步任务<br/>Nexus PRD → GAR"]
        J["GAR<br/>container repo"]
        K["GKE PRD Pod"]
    end

    C --> G1
    D --> G1
    E --> G2
    G1 --> G2
    G2 --> G3
    G3 --> G4
    G4 --> H
    H --> I
    I --> J
    J --> K

    style Gate fill:#fff4e6,stroke:#e69138
    style Prd fill:#e6f4ea,stroke:#34a853
```

**关键设计点：Promotion Gate 是一个逻辑上的「唯一放行口」，不是某个具体工具。**
它可以由 Jenkins Job、GitHub Actions Workflow、Cloud Build Trigger 承载，
但**职责边界固定**：只有它持有 Nexus PRD 的写凭据。

---

## 3. 四层门禁（Promotion Gate）设计

### G1 — 扫描结果绑定门禁

**要解决的问题**：扫描报告扫的是「某个 tag 当时的样子」，而晋级的是「某个 digest」。
两者对不上，扫描结论就失效。

**做法**：扫描阶段产出以 digest 为键的结论，晋级时按 digest 查表。

| 项 | 约定 |
|:--|:--|
| 查询键 | `sha256` digest（不是 tag、不是 version） |
| 必查项 | SAST / DAST / FOSS 结论、镜像漏洞扫描（Trivy / Nexus IQ / Wiz） |
| 阈值 | Critical = 0；High ≤ 允许数（按业务定，且写进策略文件而不是脚本里硬编码） |
| 有效期 | 扫描结论过期即失效（例如 7 天），过期必须重扫 |
| 报告留存 | 报告 + 报告 ID + 扫描时间 + 被扫 digest 四元组一起存档 |

> **实战坑**：很多团队的扫描是「构建完自动触发」，但扫描是**异步**的。
> 晋级流水线若不等扫描结果就放行，等于没设门禁。
> 必须显式轮询扫描状态直到终态（PASS / FAIL），FAIL 即中断。

### G2 — 签名与溯源门禁

**要解决的问题**：PRD 里出现的镜像，怎么证明它就是流水线构建出来的那份，而不是中途被人替换过。

**做法**：Dev 推送后由流水线用 Cosign 签名；晋级前验签。

```bash
# Dev 阶段：构建后签名（keyless 用 CI 的 OIDC 身份，或用 KMS 管理的密钥）
cosign sign --yes \
  ${DEV_REGISTRY}/${APP_NAME}@${DIGEST}

# 生成 SBOM 与 provenance（可选但强烈建议，审计问的就是「这镜像里装了什么、哪来的」）
syft ${DEV_REGISTRY}/${APP_NAME}@${DIGEST} -o sbom-json > sbom.json
cosign attest --yes --predicate sbom.json --type spdxjson \
  ${DEV_REGISTRY}/${APP_NAME}@${DIGEST}

# PRD 晋级前：验签 + 验 SBOM 摘要
cosign verify \
  --certificate-identity-regexp '^https://github.com/example-org/example-repo/.*' \
  --certificate-oidc-issuer 'https://token.actions.githubusercontent.com' \
  ${DEV_REGISTRY}/${APP_NAME}@${DIGEST}
```

> **多架构镜像的坑**：签名必须 `--recursive`（对 index 下每个子 manifest 都签），
> 否则多架构镜像的验签会失败或只验到一半。
> 这是「Dev 通过、GAR 同步后验签失败」最常见的原因。

### G3 — 审批门禁

**要解决的问题**：谁批准、批准的是哪一个 digest。

**做法**：晋级请求必须携带一个不可伪造的关联标识。

| 要素 | 约定 |
|:--|:--|
| 触发方式 | ① Release PR 合并事件 ② 变更单状态流转到「已批准」 |
| 关联标识 | 变更单号 / PR 号，**写进晋级记录并写进镜像 label** |
| 审批人 | 至少 1 名非提交人；高危变更要求 2 名（双人原则） |
| 校验点 | 审批记录里的 digest 必须等于本次要复制的 digest |

> **最关键的一条**：审批单上要记的是 **digest**，不是 tag。
> 因为 tag 可以在审批之后被重新指向（tag mutable），
> 审批的是 `v1.2.3` 而实际推的是另一个 digest —— 这是供应链攻击的经典手法。
> 正确做法：审批对象用不可变标识（commit SHA + image digest），tag 只是给人看的指针。

### G4 — 复制执行门禁

见下一节。

---

## 4. 复制环节：怎么做到无损

### 4.1 为什么不能用 `docker pull && docker tag && docker push`

| 问题 | 说明 |
|:--|:--|
| **digest 漂移** | `docker push` 会重新序列化 manifest（压缩算法、schema 版本、空 history 项都可能变），digest 会变 |
| **多架构丢失** | 本地 `docker pull` 默认只拉当前平台，多架构 index 退化成单 manifest |
| **需要 daemon** | 流水线 agent 要装 Docker daemon，权限面变大、也容易被旁路使用 |
| **无法审计** | 中间产物落在 agent 磁盘上，事后无法证明推的是哪份字节 |

### 4.2 正确做法：registry-to-registry 按 digest 复制

```bash
# 推荐：crane（无需 daemon、无需本地镜像库）
# 用法：crane copy SRC DST
#   SRC 支持 tag 或 digest 引用；DST 支持 tag 或 digest 引用
#   传 digest 时，manifest 与 layer 字节原样搬运，digest 保持不变

crane copy \
  ${DEV_REGISTRY}/${APP_NAME}@${DIGEST} \
  ${PRD_REGISTRY}/${APP_NAME}@${DIGEST}

# 等价工具：skopeo（更底层，跨 registry 场景更常见）
skopeo copy --preserve-digests \
  docker://${DEV_REGISTRY}/${APP_NAME}@${DIGEST} \
  docker://${PRD_REGISTRY}/${APP_NAME}@${DIGEST}

# `--preserve-digests` 是关键：不加这个参数，skopeo 也会重新序列化 manifest，digest 会漂移
```

### 4.3 复制后必须做的一致性校验（不能省）

```bash
# 目标 digest 与源 digest 必须逐一相等
SRC_D=$(crane digest ${DEV_REGISTRY}/${APP_NAME}@${DIGEST})
DST_D=$(crane digest ${PRD_REGISTRY}/${APP_NAME}@${DIGEST})
[ "$SRC_D" = "$DST_D" ] || { echo "digest mismatch: $SRC_D != $DST_D"; exit 1; }
echo "digest verified: $DST_D"
```

**多架构镜像还要额外比对 index 的 manifest 列表**（不只是顶层 digest），
确保每个平台的子 digest 也逐一对应。

### 4.4 工具选型

| 工具 | 适用 | 注意 |
|:--|:--|:--|
| `crane copy` | 首选。静态二进制、无 daemon、GKE / GAR 场景成熟 | 无内建并发限流，大镜像多并发时要自己控 |
| `skopeo copy` | 需要 `--preserve-digests`、需要细粒度控制时 | 必须显式加 `--preserve-digests` |
| `regctl` | 批量 / 脚本化场景 | 同 crane 系 |
| `docker pull/push` | ❌ 不用于晋级 | digest 漂移、多架构丢失 |

---

## 5. Nexus 侧的权限与不可变治理

这一层是「制度落地」的部分，光靠流水线自律是不够的，仓库本身要设好护栏。

### 5.1 仓库与权限隔离

| 主体 | nexus-dev | nexus-prd |
|:--|:--|:--|
| 开发者 | 读 + 写（推自己的镜像） | **只读**（或完全无权限） |
| Dev CI 服务账号 | 写 | 无 |
| Promotion Runner 服务账号 | 读 | **写（唯一）** |
| 同步任务账号 | 无 | 读 |
| 审计 / 合规角色 | 读 | 读 |

**要点**：Nexus PRD 的写凭据（密码 / token / robot account）**只能注入 Promotion Runner**，
不放在开发者能接触到的 CI 配置、共享 Jenkins credentials 或个人配置文件里。
用 Nexus 的 **Robot Account / User Token + Content Selector** 做最小权限。

### 5.2 不可变策略（防静默覆盖）

| 手段 | 配置思路 |
|:--|:--|
| **Nexus 内容不可变** | 对 PRD 的 hosted docker repo 启用 tag 防覆盖（同 tag 不允许重写） |
| **Content Selector** | 只允许 Promotion Runner 的角色对 PRD repo 写入 |
| **部署策略（Deployment Policy）** | 限制 PRD repo 的允许部署条件（如来源只能是晋级任务） |
| **Digest 级唯一** | 晋级时用 `crane copy --no-clobber`，目标已存在同名内容则跳过而非覆盖 |

> **一个务实的现实提醒**：Nexus 各版本对 docker repo 的「标签不可变」支持程度不同
> （有的版本需要在 HTTP 代理层或 CI 侧兜底）。
> 因此第 8 节的**审计巡检**不能省 —— 靠定期比对 PRD 库里的
> 「同 tag 多 digest」和「digest 变更时间」来兜底发现绕过路径。

### 5.3 浮动标签污染（必须禁）

```
❌ crane copy nexus-dev/app:latest          nexus-prd/app:latest
❌ crane copy nexus-dev/app:dev              nexus-prd/app:prod
❌ crane copy nexus-dev/app:v1.2.3           nexus-prd/app:prod     # tag 可被重指

✅ crane copy nexus-dev/app@sha256:abc...    nexus-prd/app@sha256:abc...
✅ # 若 PRD 侧确实需要人类可读 tag，让它作为「指针」存在，且由晋级任务独占写入
```

**规则**：
- 晋级输入永远是解析后的 digest（`crane digest` 拿到的那个值），不是任何 tag。
- PRD 侧的 tag 如果必须有，必须**由晋级任务在复制成功后统一打**，且带不可变语义
  （如 `v1.2.3-abc12345`，其中 `abc12345` 是 digest 前 8 位）。

### 5.4 跨实例鉴权与限流

| 问题 | 建议 |
|:--|:--|
| dev→prd 跨实例鉴权 | 走内网专线 / 受控代理；服务账号用短期 token 或 Vault 动态注入 |
| 限流 | 复制任务并发控制在 2–4；大镜像（>2GB）单独排队，避免拖垮流水线 |
| 失败重试 | 指数退避；重试必须是**幂等**的（按 digest 复制天然幂等） |
| 带宽 | 跨实例复制走 blob 级传输，别先落地磁盘 |

---

## 6. PRD Nexus → GAR → GKE 的衔接

你现有的「Nexus PRD 拷到 GAR」同步任务，在新方案下**地位变了**：
它不再是「搬运工」，而是「生产发布通道」，因此要有额外约束。

| 约束 | 说明 |
|:--|:--|
| **必须同样按 digest 复制** | `crane copy nexus-prd/app@digest → GAR/app@digest`，并保留 digest |
| **必须复核 digest 一致** | 从 Nexus PRD 到 GAR 再做一次 digest 比对（Nexus → GAR 同样会漂移） |
| **必须带签名过去** | 如果 GAR 侧要跑 Binary Authorization，签名 / attestation 需要一并复制或用 GAR 侧身份重新签 |
| **GKE 部署用 digest 而非 tag** | Deployment 的 `image:` 字段写 `@sha256:`，避免 tag 被改导致 Pod 拉到不同内容 |
| **GAR 侧清理策略要保守** | 生产 digest 正在被引用，清理策略不能误删（见 GAR 目录下的 cleanup policy 评估文档） |

### 为什么 GKE 必须用 GAR（顺带把理由写进文档）

GAR 相对 Nexus 的优势不只是「免证书」：

| 维度 | Nexus | GAR |
|:--|:--|:--|
| 认证 | Nexus 用户 / Token | GCP IAM，KSA 直接绑定 |
| 网络 | 需打通内网 / 证书 | GKE 原生可达，Private Service Connect 可控 |
| 扫描 | 需自建扫描链路 | Artifact Analysis 内置，结果可被 Binary Authorization 消费 |
| 准入 | 需自建准入策略 | Binary Authorization 原生支持 attestations 校验 |
| 审计 | Nexus 自身日志 | Cloud Audit Logs + 集中日志 |

> **重要提醒**：GAR 只是「消费端」，**不要让 GAR 变成第二个构建源**。
> 如果 GAR 里出现 Dev CI 直接推上来的镜像（绕过 Nexus PRD），
> 那么 Nexus PRD 这道门就形同虚设 —— 审计上叫「未授权制品入口」。

---

## 7. 流水线参考实现

以 Jenkins Declarative Pipeline 为例（换成 GitHub Actions / Cloud Build 逻辑同构）：

```groovy
pipeline {
  agent { label 'promotion-runner' }   // 独立节点，只有它有 nexus-prd 写权限

  parameters {
    string(name: 'APP_NAME',      defaultValue: '', description: '应用名')
    string(name: 'SOURCE_REF',    defaultValue: '', description: 'Dev 镜像引用（tag 或 digest）')
    string(name: 'CHANGE_TICKET', defaultValue: '', description: '变更单号')
    string(name: 'EXPECTED_DIGEST', defaultValue: '', description: '已审批的 digest（空=不允许）')
  }

  environment {
    DEV_REGISTRY = 'nexus-dev.internal'
    PRD_REGISTRY = 'nexus-prd.internal'
    GAR_REGISTRY = 'asia-northeast1-docker.pkg.dev/example-project/example-repo'
  }

  stages {
    stage('Resolve digest') {
      steps {
        script {
          // 输入若是 tag，解析成固定 digest；后续所有步骤只用 digest
          env.DIGEST = params.SOURCE_REF.contains('@')
            ? params.SOURCE_REF.split('@')[1]
            : sh(script: "crane digest ${DEV_REGISTRY}/${params.APP_NAME}:${params.SOURCE_REF}", returnStdout: true).trim()
          env.SRC = "${DEV_REGISTRY}/${params.APP_NAME}@${env.DIGEST}"
          env.DST = "${PRD_REGISTRY}/${params.APP_NAME}@${env.DIGEST}"

          // 审批单上的 digest 必须与本次一致
          if (params.EXPECTED_DIGEST && params.EXPECTED_DIGEST != env.DIGEST) {
            error "审批的 digest(${params.EXPECTED_DIGEST}) 与实际(${env.DIGEST}) 不一致，禁止晋级"
          }
        }
      }
    }

    stage('G1 scan gate') {
      steps {
        script {
          // 按 digest 查扫描结论；未出结果 / FAIL / 过期 一律阻断
          def report = queryScanResult(env.DIGEST)   // 接 IQ / Trivy / Wiz 的 API
          if (report.status != 'PASS') { error "扫描未通过: ${report.status}" }
          if (report.critical != 0)   { error "存在 Critical 漏洞: ${report.critical}" }
          if (report.expired)         { error "扫描结论已过期，需重扫" }
          env.SCAN_ID = report.id
        }
      }
    }

    stage('G2 signature gate') {
      steps {
        sh '''
          cosign verify \
            --certificate-identity-regexp '^https://github.com/example-org/example-repo/.*' \
            --certificate-oidc-issuer 'https://token.actions.githubusercontent.com' \
            ${SRC}
        '''
      }
    }

    stage('G3 approval gate') {
      steps {
        script {
          // 校验变更单状态 + 审批人 + 审批对象 digest
          def ok = verifyChangeTicket(params.CHANGE_TICKET, env.DIGEST)
          if (!ok) { error "审批无效: ${params.CHANGE_TICKET}" }
        }
      }
    }

    stage('G4 promote (digest copy)') {
      steps {
        sh '''
          crane copy --no-clobber ${SRC} ${DST}
          SRC_D=$(crane digest ${SRC})
          DST_D=$(crane digest ${DST})
          [ "$SRC_D" = "$DST_D" ] || { echo "digest mismatch"; exit 1; }
          echo "promoted: ${DST_D}"
        '''
      }
    }

    stage('Audit record') {
      steps {
        script {
          writeAuditRecord(
            app: params.APP_NAME, digest: env.DIGEST,
            scanId: env.SCAN_ID, ticket: params.CHANGE_TICKET,
            source: env.SRC, target: env.DST, actor: env.BUILD_USER
          )
        }
      }
    }
  }

  post {
    failure {
      // 失败一律不写 PRD，PRD 库里不应出现半成品
      sh "echo 'promotion failed at ${env.STAGE_NAME}; PRD untouched'"
    }
  }
}
```

> **Post 阶段那句注释很重要**：晋级失败的语义必须是「PRD 完全没变」。
> 如果复制过程中断在中间，PRD 库里可能留下一个不完整的 manifest。
> 靠「复制前先检查目标是否已存在 + `--no-clobber` + 失败后清理残留 tag」来保证。

---

## 8. 审计留痕：合规检查会看什么

合规检查（内审 / 外审 / 客户安全问卷）真正会问的是这几个问题，
你的记录必须能**一条 SQL / 一个脚本**回答：

| 审计问题 | 需要的记录 |
|:--|:--|
| PRD 上跑的镜像是从哪来的？ | 源 registry + 源 digest + 构建流水线 URL + commit SHA |
| 谁批准的？什么时候？ | 变更单号 / PR 号 + 审批人 + 审批时间 |
| 扫过吗？结论是什么？ | 扫描报告 ID + 扫描时间 + 漏洞统计 + 结论 |
| 验过签吗？ | 签名证书 identity + OIDC issuer + 验签时间 |
| 复制过几次？中途改过吗？ | 晋级事件表（append-only）：源 digest、目标 digest、时间、执行账号 |
| 目标库有没有绕过路径？ | Nexus PRD 的 push 事件日志 + 服务账号白名单比对 |
| 有没有同 tag 多 digest？ | 定期巡检报告 |

### 建议的晋级事件表结构（append-only）

```
promotion_event(
  id, app_name, env,             -- env = dev|prd|gar
  source_ref, source_digest,
  target_ref, target_digest,
  scan_id, scan_result, scan_at,
  signature_identity,
  change_ticket, approver, approved_at,
  build_pipeline_url, git_commit,
  promoted_by,                    -- 服务账号 + 触发人（人只作为触发，不作为执行者）
  promoted_at
)
```

### 巡检脚本要点

1. PRD repo 里每个 tag 对应的 digest **是否唯一**（同 tag 多 digest = 报警）
2. PRD repo 的 push 事件 **是否全部来自白名单服务账号**
3. 是否存在 **PRD 里有但无对应 promotion_event 记录** 的 digest（= 绕过路径）
4. 扫描结论是否 **已过期却仍在使用**
5. GKE 工作负载引用的 digest 是否都 **能追溯到 promotion_event**

> 第 3 条是杀手锏：**任何没走晋级流程却出现在 PRD 的镜像，都能被抓出来**。
> 这才是「合规」真正的技术含义 —— 不是劝阻，是可发现。

---

## 9. 回滚与应急通道

| 场景 | 做法 |
|:--|:--|
| **常规回滚** | 切回 **历史已审批的 digest**（不是「重新构建一个老版本」） |
| **回滚也走流程** | 回滚同样是一次晋级（目标 digest 已存在于 PRD，`--no-clobber` 会跳过复制），仍需审批记录 |
| **紧急通道（break-glass）** | 允许跳过 G1 / G2 但**不允许跳过审计记录**；事后 24h 内补审批 |
| **紧急通道的监控** | 所有 break-glass 事件单独告警到安全团队 |
| **PRD 库被污染** | 不删库重建（代价太高）；用 Content Selector + 事件日志定位污染点，禁用问题 tag、切 digest |

> **回滚不要「重新构建老版本」** —— 重新构建会得到一个新的 digest，
> 那不是回滚，那是一个新的未经完整验证的制品。回滚 = 回到某个已审批的 digest。

---

## 10. 常见坑点清单

| # | 坑 | 后果 | 对策 |
|:--|:--|:--|:--|
| 1 | 用 `:latest` / `:dev` 作为晋级输入 | 晋级的是「那一刻的东西」，不可复现 | 强制 digest 引用 |
| 2 | `docker pull/tag/push` | digest 漂移、多架构丢失 | `crane copy` / `skopeo --preserve-digests` |
| 3 | 忘记 `--preserve-digests` | 静默漂移，最难发现 | 复制后**必须** digest 比对 |
| 4 | 多架构只签了子 manifest | GAR 同步后验签失败 | 签名用 `--recursive` |
| 5 | 审批单上记 tag 而不是 digest | 审批后 tag 被重指，绕过门禁 | 审批对象必须是 digest |
| 6 | 扫描是异步的，晋级不等结果 | 门禁形同虚设 | 显式轮询扫描终态 |
| 7 | 用 `docker save/load` 中转 | digest 变化 + 大镜像占磁盘 | 全程 registry-to-registry |
| 8 | GAR 里出现 Dev 直推的镜像 | Nexus PRD 门禁被绕过 | 只允许从 Nexus PRD 同步 |
| 9 | GKE Deployment 写 tag | tag 漂移导致 Pod 拉到不同内容 | 部署清单用 `@sha256:` |
| 10 | 权限给了「团队组」而非服务账号 | 个人离职 / 权限外借即失控 | 专用 robot account + Content Selector |
| 11 | 复制中断留下半成品 | PRD 出现不可用 manifest | 复制前查存在 + `--no-clobber` + 失败清理 |
| 12 | 同步 Nexus PRD → GAR 时重新打包 | 第二段链路漂移 | 同步也按 digest，并二次比对 |
| 13 | 凭据写在流水线脚本 / 仓库里 | 凭据泄漏 | Secret Manager + 短期 token |
| 14 | 没有审计巡检 | 绕过高不可见 | 定期跑第 8 节的 5 条巡检 |

---

## 11. 落地路线（分三步走）

| 阶段 | 做什么 | 产出 | 判定完成的标准 |
|:--|:--|:--|:--|
| **Step 1：能复制对** | 用 `crane copy` 按 digest 做 dev→prd；权限收紧到服务账号 | 晋级 Job + 权限矩阵 | 连续 10 次晋级，源 / 目标 digest **全部一致** |
| **Step 2：卡得住** | 上 G1 扫描绑定 + G2 验签 + G3 审批；开 PRD 不可变策略 | 门禁流水线 + 策略文件 | 故意用未审批 digest 跑一次 → **被拦住**（做一次红队测试） |
| **Step 3：查得到** | 建 promotion_event 表 + 5 条巡检 + GAR 链路 digest 复核 | 审计视图 | 巡检能报出「人为塞进 PRD 的假 digest」 |

> **强烈建议做 Step 2 的红队测试**：让一个同事在 PRD repo 手工推一个 digest，
> 然后看巡检脚本能不能在 24h 内报出来。
> 这是唯一能证明「门禁是真的在拦，而不是写在文档里」的方法。

---

## 12. 交叉引用

- [devops/docker/docs/02-crane-cli.md](../docker/docs/02-crane-cli.md) —— `crane copy` 的完整用法、digest 保持机制、12 条实测坑
- [devops/docker/docs/01-offline-image-packaging.md](../docker/docs/01-offline-image-packaging.md) —— 镜像搬运与 `docker save` 的陷阱（说明为什么不用它做晋级）
- [gcp/compute/artifact-registry/README.md](../../../gcp/compute/artifact-registry/README.md) —— GAR 专题：cleanup policy、容器仓库用法
- [gcp/compute/artifact-registry/cleanup-policy-design.md](../../../gcp/compute/artifact-registry/cleanup-policy-design.md) —— 生产 digest 的清理策略与误删风险
- [gcp/compute/artifact-registry/gar-container.md](../../../gcp/compute/artifact-registry/gar-container.md) —— Nexus → GAR → GKE 的既有用法与证书绕过背景
- [safe/docs/purl-and-artifact.md](../../../safe/docs/purl-and-artifact.md) —— 制品标识体系（pURL / digest / provenance）
- [safe/how-to-fix-violation/ci-cd-integration.md](../../../safe/how-to-fix-violation/ci-cd-integration.md) —— 扫描工具在流水线各阶段的接入位置
