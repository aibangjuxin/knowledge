# 10 · 把 Helm 渲染做成 API（Render-as-a-Service）

> **一句话结论**：可行，而且这是"运行期渲染"这条路上**唯一值得做的形态**——
> 但必须先把三件事分开：
> 1. **渲染服务只做"读"**：输出 YAML，**不 apply 到集群**（apply 交给 Argo CD / Flux）；
> 2. **镜像要自己构建**：SLIM 镜像（`ghcr.io/agntcy/slim:3.4.6`）是 distroless、只有 `/slim` 一个二进制，**塞不进你的 API**；
> 3. **必须做白名单**：渲染服务本质是"一个可被远程调用的模板引擎"，是**高危面**，不是普通内部服务。

本文是对 [04-helm-render-pipeline.md](04-helm-render-pipeline.md) 中"方案 D（运行时渲染）"的展开，
与 [02-options-comparison.md](02-options-comparison.md) 的选型结论一致：**CI 期渲染优先，API 化只在有真实动态诉求时做**。

---

## 10.1 这个思路真正解决什么

| 你想解决的 | API 化渲染是否有用 |
|---|---|
| chart 变了但不想重新发版业务镜像 | ✅ 有用（业务启动时向渲染服务拉最新清单） |
| 多租户 / 每租户不同 values | ✅ 有用（按租户参数渲染） |
| 多个业务共用同一套 chart 渲染逻辑 | ✅ 有用（平台能力） |
| "我只想少写点 CI 脚本" | ❌ 没用（GitHub Actions 里 `helm template` 一行就够） |
| 想让渲染结果**自动生效**到集群 | ❌ **做不到**（渲染 ≠ apply；需要写入权限 = 回到反模式） |
| chart 很少变 | ❌ 过度设计 |

**判断标准**：只有当"渲染结果必须在运行期才知道"（依赖运行期输入、租户维度参数、或者消费方是 Pod 而不是 CI）时，API 化才成立。

---

## 10.2 三种落地形态

```
形态 A：Sidecar 渲染器              形态 B：独立渲染服务            形态 C：渲染服务 + GitOps
┌─────────────────────┐            ┌─────────────────────┐        ┌─────────────────────┐
│ Pod                 │            │ Deployment          │        │ Deployment          │
│ ┌─────────────────┐ │            │  render-api         │        │  render-api (只读)  │
│ │ api (main)      │ │            │  Service            │        │        │            │
│ │   ↓ 127.0.0.1   │ │            │   render.appteam    │        │        ↓ 产出 YAML   │
│ │ render-api(side)│ │            └─────────────────────┘        │ Deployment/git 仓库 │
│ └─────────────────┘ │                      ↑                   └─────────────────────┘
└─────────────────────┘                      │                             │
     单 Pod 内、零集群权限              多消费者共享、需要鉴权/          Argo CD / Flux 拉取
     延迟最低、随业务生死             限流/审计；需要网络可达          期望状态并 apply
```

| 维度 | A：Sidecar 渲染器 | B：独立渲染服务 | C：渲染 + GitOps |
|---|---|---|---|
| 调用方式 | `127.0.0.1:8081/render` | `render.appteam.svc:8081/render` | Argo CD / Flux 内部调用 |
| 集群权限 | 几乎为零（不连 API Server） | 只读（可选 `lookup`） | 渲染服务只读；apply 由 GitOps 控制器 |
| 延迟 | 最低（本地回环） | 一次集群内 RPC | 秒级～分钟级（同步周期） |
| 多业务复用 | ❌ 每个业务一份 | ✅ | ✅ |
| 审计 | 弱（进程内日志） | ✅ 集中审计 | ✅ |
| 限流/配额 | 天然隔离（每 Pod 一份） | 需要自己实现 | 由 GitOps 控制器限速 |
| 失败影响面 | 只影响本 Pod | 影响所有消费者 | 影响部署节奏 |
| **推荐** | 单业务、动态配置 | 多业务共享渲染能力 | **结果要真正生效时** |

> **最稳的组合是 C**：渲染服务保持"只读渲染器"的身份（无写权限），
> 把产物交给既有的 GitOps 链路去 apply。这样"渲染"与"变更"两件事各归其位，审计与回滚都还在。

---

## 10.3 实现路线（三选一）

### 路线 1：CLI Wrapper（最快 PoC，30 分钟）

```bash
#!/usr/bin/env bash
# 只接受白名单内的 chart，避免任意参数注入
case "$CHART" in
  slim) REPO="oci://ghcr.io/agntcy/slim/helm"; VERSION="v2.9.2" ;;
  *) echo "chart not allowed"; exit 1 ;;
esac

helm template "$RELEASE" "$REPO/$CHART" \
  --version "$VERSION" \
  --namespace "$NS" \
  -f /etc/render/values.yaml
```

| 优点 | 缺点 |
|---|---|
| 实现极快，与 `helm template` 行为完全一致 | 需要 shell（镜像不能是 distroless） |
| 升级 Helm 只需换二进制 | 参数拼接要小心（**绝不能**把用户输入直接拼进命令行） |
| | 错误处理、超时、并发控制都要自己写 |

### 路线 2：Go SDK（推荐）

用 Helm 官方 Go 库在**进程内**渲染，不需要 helm 二进制，也不会有命令行注入。

```go
package render

import (
    "context"
    "fmt"
    "log"
    "strings"

    "helm.sh/helm/v3/pkg/action"
    "helm.sh/helm/v3/pkg/chart/loader"
    "helm.sh/helm/v3/pkg/chartutil"
    "helm.sh/helm/v3/pkg/cli"
    "helm.sh/helm/v3/pkg/registry"
)

type Request struct {
    Repo         string         `json:"repo"`          // oci://ghcr.io/agntcy/slim/helm
    Chart        string         `json:"chart"`         // slim
    Version      string         `json:"version"`       // v2.9.2
    ReleaseName  string         `json:"releaseName"`
    Namespace    string         `json:"namespace"`
    Values       map[string]any `json:"values"`
    KubeVersion  string         `json:"kubeVersion"`   // 例：1.31
    APIVersions  []string       `json:"apiVersions"`
    IncludeCRDs  bool           `json:"includeCRDs"`
    DryRunOption string         `json:"dryRunOption"`  // client | server
}

func Render(ctx context.Context, req Request) (string, error) {
    // 1) registry client：支持 OCI / 带认证的私有仓库
    regClient := registry.NewClient(
        registry.ClientOptDebug(false),
        registry.ClientOptEnableCache(true),
    )

    // 2) action.Configuration：只给渲染所需的能力，绝不给写权限
    cfg := &action.Configuration{
        RegistryClient: regClient,
        Log:            func(format string, v ...any) { log.Printf(format, v...) },
    }
    settings := cli.New()

    // 3) Install action 走 DryRun，只渲染不落库
    inst := action.NewInstall(cfg)
    inst.SetRegistryClient(regClient)
    inst.DryRun = true
    inst.ClientOnly = req.DryRunOption != "server" // server 时需要连集群做 lookup
    inst.DryRunOption = req.DryRunOption          // "client" | "server"
    inst.ReleaseName = req.ReleaseName
    inst.Namespace = req.Namespace
    inst.IncludeCRDs = req.IncludeCRDs
    inst.APIVersions = chartutil.VersionSet(req.APIVersions)
    if req.KubeVersion != "" {
        parts := strings.Split(req.KubeVersion, ".")
        inst.KubeVersion = &chartutil.KubeVersion{
            Version: req.KubeVersion,
            Major:   parts[0],
            Minor:   parts[1],
        }
    }

    // 4) 定位 chart（OCI / HTTP 仓库 / 本地目录都行）
    cp := &action.ChartPathOptions{
        RepoURL: req.Repo,
        Version: req.Version,
    }
    chartPath, err := cp.LocateChart(req.Chart, settings)
    if err != nil {
        return "", fmt.Errorf("locate chart: %w", err)
    }
    chrt, err := loader.Load(chartPath)
    if err != nil {
        return "", fmt.Errorf("load chart: %w", err)
    }

    // 5) 渲染
    vals, err := chartutil.ToRenderValues(chrt, req.Values, chartutil.ReleaseOptions{
        Name:      req.ReleaseName,
        Namespace: req.Namespace,
        Revision:  1,
        IsInstall: true,
    }, nil)
    if err != nil {
        return "", fmt.Errorf("values: %w", err)
    }

    rel, err := inst.RunWithContext(ctx, chrt, vals)
    if err != nil {
        return "", fmt.Errorf("render: %w", err)
    }
    return rel.Manifest, nil
}
```

**版本差异（踩坑点）**：

| Helm 版本 | Dry-run 相关字段 | 备注 |
|---|---|---|
| v3.x（`v3.22.x` 为当前维护线） | `DryRun bool` + `ClientOnly bool` + `DryRunOption string` | `DryRunOption="server"` 才会让 `lookup` 生效 |
| v4.x（`v4.3.x` 已发布） | 改为 `DryRunStrategy`（`DryRunStrategyClient` / `DryRunStrategyServer`） | `ClientOnly` / `DryRun` 已移除，迁移时必须改代码 |

> 选型建议：**新服务直接上 v4**；如果要和现有 Helm 生态/文档对齐，v3 也完全够用，
> 代码里把 dry-run 策略抽成一个函数，方便以后一行切换。

### 路线 3：Rust 自研（不推荐）

Helm 没有官方 Rust SDK；要么把 `helm template` 当子进程调（等价路线 1），
要么自己实现 Go template + chart 加载（工作量以月计）。
唯一优势是能和 SLIM（Rust）同栈，但渲染逻辑的复杂度不值得。

---


## 10.4 API 设计

### 端点

| 端点 | 方法 | 说明 |
|---|---|---|
| `/v1/render` | POST | 渲染一个 chart，返回 YAML |
| `/v1/charts` | GET | 列出**白名单内**允许渲染的 chart 与版本 |
| `/v1/render/`hash | GET | 取缓存结果（同一入参的渲染是纯函数，可缓存） |
| `/healthz` / `/readyz` | GET | 存活/就绪（就绪 = registry 缓存已预热） |
| `/metrics` | GET | Prometheus 指标（渲染耗时、失败率、缓存命中率） |

### 请求 / 响应

```json
POST /v1/render
{
  "chart": "slim",
  "version": "v2.9.2",
  "releaseName": "slim",
  "namespace": "appteam",
  "values": { "slim": { "replicaCount": 1 } },
  "kubeVersion": "1.31",
  "apiVersions": ["apps/v1", "networking.k8s.io/v1"],
  "includeCRDs": false,
  "dryRunOption": "client"
}
```

```json
200 OK
{
  "release": { "name": "slim", "namespace": "appteam", "revision": 1 },
  "manifest": "---
# Source: slim/templates/service.yaml
apiVersion: v1
kind: Service
...",
  "resources": [
    { "apiVersion": "v1", "kind": "Service", "name": "slim", "namespace": "appteam" }
  ],
  "warnings": [],
  "renderedAt": "2026-02-01T08:00:00Z",
  "cacheKey": "sha256:9f2c..."
}
```

### 设计要点

| 要点 | 做法 |
|---|---|
| **幂等** | 渲染是纯函数（同样的 chart+version+values+kubeVersion ⇒ 同样的输出），天然幂等，放心重试 |
| **缓存键** | `sha256(repo\|chart\|version\|releaseName\|ns\|kubeVersion\|apiVersions\|valuesHash`，values 要做**规范化**（key 排序）再哈希 |
| **超时** | 单次渲染超时（默认 5s）→ 504；超时即中止，避免占住 worker |
| **并发** | 渲染是 CPU/内存密集型 → 用有界 worker pool + 信号量，队列满直接 429 |
| **体积上限** | 请求体（values）≤ 1MiB；响应体（manifest）≤ 5MiB，超限截断并报错 |
| **错误模型** | 区分 `chart_not_found` / `template_error` / `timeout` / `not_allowed`；**模板错误信息要截断**（可能含 values 内容） |
| **版本固定** | 请求里**必须**带 `version`；不允许 `latest`，避免"今天渲染的和昨天不一样" |

---

## 10.5 镜像与构建

### 能不能直接用 `ghcr.io/agntcy/slim:3.4.6` 写 API？

**不能。** SLIM 的 release 镜像基于 `gcr.io/distroless/base-nossl-debian12:nonroot`：
没有 shell、没有包管理器，镜像里只有编译好的 `/slim`（Rust 静态/动态链接二进制）与 libgcc。
在这个镜像里"写一个 API"意味着你要重新构建镜像。

### 推荐做法：同源 distroless，自建镜像

保持和 SLIM 一样的安全基线（distroless + nonroot）：

```dockerfile
# ---------- build ----------
FROM golang:1.25-bookworm AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 GOOS=linux go build -trimpath -ldflags="-s -w" -o /out/render-api ./cmd/render-api

# ---------- runtime（与 SLIM 同一个 base） ----------
FROM gcr.io/distroless/base-nossl-debian12:nonroot
COPY --from=build /out/render-api /render-api
USER nonroot:nonroot
EXPOSE 8081
ENTRYPOINT ["/render-api"]
```

要点：

- `CGO_ENABLED=0` + distroless ⇒ 镜像小、无 CVE 面、无 shell（也**不能**在容器里 exec helm）。
- 需要 TLS 根证书时用 `base-nossl` 之外的 `base` 变体，或自行 COPY `ca-certificates`。
- 加 `labels: org.opencontainers.image.source / revision / licenses`，CI 里出 SBOM（`syft` / `trivy`）并签名（`cosign`）。
- **版本与漏洞扫描**：Helm SDK 会带一堆传递依赖，务必把 `govulncheck` / `trivy fs` 挂进 CI 闸门。

---

## 10.6 安全模型（最重要的一节）

渲染服务 = **一个能被远程调用的模板引擎 + 一个能拉任意 chart 的客户端**。威胁面比普通内部 API 大得多。

| # | 威胁 | 具体风险 | 缓解措施 |
|---|---|---|---|
| S1 | **任意 chart 拉取（SSRF / 供应链）** | 调用方指定 `repo` 去拉内网地址或恶意 chart | **只允许白名单**：`repo`/`chart`/`version` 必须在服务端配置里；请求里不允许自由传 `repo`；出站 NetworkPolicy 只放行 `ghcr.io` 与内部镜像仓库 |
| S2 | **post-renderer = 任意命令执行** | Helm 的 post-renderer 是**本地二进制 exec**，一旦暴露就是 RCE | **绝不提供 post-renderer 参数**；服务端固定 post-renderer（如统一 kustomize patch）由服务端配置决定 |
| S3 | **`lookup` 信息泄露** | `dryRunOption=server` 时会读集群对象；渲染结果可能带出 Secret/ConfigMap 内容 | 只读 SA + namespace 受限；渲染结果做敏感字段过滤；默认用 `client` 模式 |
| S4 | **DoS（模板/values 放大）** | 超大 values、超大 chart、模板死循环、`tpl` 二次渲染放大 | 请求体上限 + 渲染超时 + 并发信号量 + 内存 limit + chart 大小上限；`tpl` 结果大小检查 |
| S5 | **错误信息泄露** | 模板报错会把 values 内容吐回给调用方 | 错误信息截断 + 脱敏（只回 `chart/文件/行号`，不回 values 片段） |
| S6 | **未授权调用** | 任何能访问 Service 的 Pod 都能渲染任意白名单 chart | mTLS / Token 鉴权；调用方按 namespace 白名单；审计日志记录"谁渲染了什么" |
| S7 | **"渲染即生效"的误解** | 有人以为调完 API 集群就变了 | 文档与 API 响应里明确 `manifest 是输出，不会被自动 apply`；apply 只由 GitOps 做 |
| S8 | **helm SDK 自身的 CVE** | Helm 依赖链较重，历史 CVE 不算少 | 固定版本 + 定期升级 + CI 安全扫描 + 最小镜像 |

**白名单配置示例**：

```yaml
# render-api 的 ConfigMap（服务端侧，不可由请求覆盖）
allowedCharts:
  - repo: oci://ghcr.io/agntcy/slim/helm
    chart: slim
    versions: ["v2.9.2"]          # 只允许固定版本
  - repo: oci://example-artifact-registry/charts
    chart: internal-api
    versions: ["1.4.2", "1.5.0"]
allowedNamespaces: ["appteam", "platform"]
maxRequestBytes: 1048576
renderTimeoutMs: 5000
maxConcurrent: 8
```

---

## 10.7 在 GKE 上的落地

| 维度 | 做法 |
|---|---|
| ServiceAccount | 专用 KSA，**只读**（若开 `server` 模式则只给 `get/list/watch`，且限定 namespace）；不需要时 `automountServiceAccountToken: false` |
| 拉私有 chart | 用 **Workload Identity**（GKE 上不需要 service account key）；参考 [07-gke-security-ops.md](07-gke-security-ops.md) `7.1 |
| NetworkPolicy | 入站：只允许业务 Pod（label 选择）访问 8081；出站：只允许 `ghcr.io`/内部 registry + DNS |
| 资源 | 渲染吃 CPU/内存：requests `cpu 250m / memory 256Mi`，limits `memory 1Gi`；HPA 按 QPS + CPU |
| 可用性 | ≥2 副本 + PDB；渲染服务挂掉不能让业务 Pod 集体重启（sidecar 形态尤其注意，见下） |
| 缓存 | 预热常用 chart（启动时拉取并缓存），避免第一次请求超时 |
| 审计 | 记录 `调用方 SA / chart / version / values 的哈希 / 耗时 / 结果大小`，不要记录 values 原文 |

### Sidecar 形态的特别提醒（形态 A）

- 渲染服务作为 sidecar 时，**它崩了业务 Pod 会不会跟着重启？**
  - 普通 sidecar：会（Pod 内任一容器退出 → Pod 重启）。→ 渲染失败会放大成业务抖动。
  - **native sidecar**（`initContainers` + `restartPolicy: Always`）：只有 sidecar 自己重启，业务容器存活。**强烈建议用 native sidecar**。
- 业务侧必须能容忍"渲染服务暂时不可用"：本地缓存上一版渲染结果 + 兜底默认值。
- 渲染服务**不要**在启动时同步渲染并阻塞（否则拖慢 Pod 启动）；应"先起服务，业务按需拉 + 超时兜底"。

---

## 10.8 和 SLIM 的联动（有意思的组合）

既然已经在用 SLIM，可以顺手做一个"**渲染结果变更推送**"：

```
chart 变更 → render-api 渲染 → 发布到 SLIM topic "appteam/render"
                                  ↓ publish
                    各 API Pod 的 slim sidecar 收到 → 触发本地配置热更新（无需轮询）
```

| 收益 | 代价 |
|---|---|
| 配置/清单变更秒级下发 | 引入消息可靠性与顺序问题 |
| 不用轮询渲染服务 | 需要处理"丢消息 → 回退轮询"的兜底 |
| 与 `slimctl` 运维体系一致 | 多一个组件依赖 |

> **务实的建议**：先用"轮询 + ETag"（渲染服务返回 `ETag`，客户端带 `If-None-Match`，304 表示没变），
> 简单且够用；等确实有"秒级下发"需求再上 SLIM 推送。

---

## 10.9 落地步骤（PoC 计划）

| Step | 内容 | 验收 |
|---|---|---|
| 0 | 明确"为什么不能 CI 期渲染"（写一句话） | 写不出来 ⇒ 回到 [04](04-helm-render-pipeline.md) 的 CI 渲染 |
| 1 | 写最小 Go SDK 渲染函数 + 单测（对比 `helm template` 输出逐字节一致） | 单测通过，输出与 CLI 一致 |
| 2 | 包成 HTTP 服务（只支持白名单内的一个 chart） | `curl` 拿到 SLIM 的 Deployment YAML |
| 3 | 构建 distroless 镜像，推到 Artifact Registry | 镜像无 shell、`trivy` 无高危 |
| 4 | 部署到 GKE（形态 B 独立 Deployment），配 NetworkPolicy + 只读 SA | `kubectl auth can-i --list` 只读；出站被限制 |
| 5 | 业务侧接入（`If-None-Match` 缓存 + 超时兜底） | 业务 Pod 启动/运行正常，渲染服务挂掉不影响业务 |
| 6 | （可选）接入 GitOps：渲染产物写回仓库 → Argo CD apply | 变更可审计、可回滚 |

---

## 10.10 什么时候**不要**做渲染服务

- chart 变动频率低 ⇒ CI 期渲染更简单、更安全。
- 只是想"少写 CI 脚本" ⇒ 直接在 CI 里跑 `helm template`。
- 需要结果**自动生效** ⇒ 用 Argo CD / Flux，不是渲染 API。
- 需要强多租户隔离 ⇒ 渲染服务要按租户拆实例（共享进程 = 共享故障域与缓存键空间）。
- 组织还没有 CI 渲染的基线 ⇒ **先补基线**，别一步跳到服务化。

---

## 10.11 参考

| 内容 | 链接 |
|---|---|
| Helm Go SDK（v3） | https://pkg.go.dev/helm.sh/helm/v3/pkg/action |
| Helm Go SDK（v4） | https://pkg.go.dev/helm.sh/helm/v4/pkg/action |
| Helm Releases（版本线） | https://github.com/helm/helm/releases |
| Helm `template` 命令实现（可参考其 DryRun 配置） | https://github.com/helm/helm/blob/main/cmd/helm/template.go |
| OCI registry client（Helm） | https://pkg.go.dev/helm.sh/helm/v3/pkg/registry |
| SLIM Dockerfile（distroless base） | https://github.com/agntcy/slim/blob/main/Dockerfile |
| distroless 镜像 | https://github.com/GoogleContainerTools/distroless |
| Kustomize `helmCharts`（另一种"渲染即服务"） | https://kubectl.docs.kubernetes.io/references/kustomize/kustomization/helmcharts/ |
| Kyverno mutate（另一种"注入即服务"） | https://kyverno.io/docs/writing-policies/mutate/ |
| GKE Workload Identity | https://cloud.google.com/kubernetes-engine/docs/concepts/workload-identity |

