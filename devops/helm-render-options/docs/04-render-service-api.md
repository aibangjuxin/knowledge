# 04 —— 路径 B：常驻渲染服务 API（"API 形态"的标准解）

> **定位**：把渲染能力做成一个**可被任意系统调用的 HTTP 服务**。
> 这是"API 形式实现渲染"最标准的解法，也是路径 A 的升级版：
> 用**常驻进程**摊薄冷启动成本，用**请求参数**替代 values 文件改动。

---

## 1. 两种实现形态（先做这个选择）

| 形态 | 做法 | 优点 | 缺点 |
|:---|:---|:---|:---|
| **B-1：exec `helm` 二进制**（推荐起步） | 容器内装 helm，HTTP handler 里 `exec.Command("helm", "template", ...)` | 简单、行为与命令行 100% 一致、升级 helm 只需换镜像 tag | 每次调用 fork 一个进程（几十 ms，可接受） |
| **B-2：Helm Go SDK** | 直接 `import "helm.sh/helm/v4/pkg/action"` 渲染 | 无子进程、可深度定制（自定义 post-renderer、复用缓存） | **Helm 4 的 SDK import 路径与 API 相对 v3 有破坏性变更**，需按版本调 |

> **建议**：先用 **B-1** 上线跑通（半天工作量），确认"API 契约"稳定后再决定要不要换 B-2 做性能/定制优化。
> 如果直接上 B-2，会同时面对"SDK 版本漂移"和"API 契约变更"两个变量，排查成本翻倍。

---

## 2. HTTP 契约

### 2.1 请求

```http
POST /v1/render
Content-Type: application/json

{
  "chart": {
    "repository": "oci://ghcr.io/agntcy/slim/helm/slim",
    "chart": "slim",
    "version": "v2.9.2",
    "digest": "sha256:REPLACE_WITH_DIGEST"      // 可选：强校验
  },
  "release": {
    "name": "slim",
    "namespace": "appteam"
  },
  "values": {                                    // 直接传 values，等价于 -f
    "replicaCount": 2,
    "controller": { "endpoint": "slim-control-plane.appteam.svc.cluster.local:46358" }
  },
  "options": {
    "includeCRDs": false,
    "serverDryRun": false,                       // true → 需要集群读权限
    "kubeVersion": "1.31"                        // 可选：覆盖能力探测
  }
}
```

### 2.2 响应

```http
HTTP/1.1 200 OK
Content-Type: application/json

{
  "renderId": "r-20261202-1713-a3f9",
  "meta": {
    "chart": "slim",
    "chartVersion": "v2.9.2",
    "chartDigest": "sha256:...",
    "renderer": "helm-renderer:1.0.0",
    "helmVersion": "v4.3.1",
    "renderedAt": "2026-12-02T09:13:22Z"
  },
  "manifests": [
    { "source": "slim/templates/deployment.yaml", "kind": "Deployment", "name": "slim", "yaml": "apiVersion: apps/v1\n..." },
    { "source": "slim/templates/service.yaml",    "kind": "Service",    "name": "slim", "yaml": "apiVersion: v1\n..." }
  ],
  "warnings": []
}
```

**错误响应**（务必结构化，不要只回一行 stderr）：

```http
HTTP/1.1 422 Unprocessable Entity

{
  "error": {
    "code": "RENDER_FAILED",
    "message": "template: slim/templates/deployment.yaml:41:22: executing \"slim.controller.endpoint\" at <.Values.controller.endpoint>: nil pointer evaluating interface {}.endpoint",
    "chart": "slim", "chartVersion": "v2.9.2", "source": "slim/templates/deployment.yaml",
    "valuesPath": "controller.endpoint"
  }
}
```

### 2.3 错误码约定

| HTTP | code | 含义 |
|:---|:---|:---|
| 400 | `BAD_REQUEST` | 请求体不合法 |
| 404 | `CHART_NOT_FOUND` | chart / 版本不存在 |
| 409 | `CHART_DIGEST_MISMATCH` | 传入的 digest 与实际不符 |
| 422 | `RENDER_FAILED` | 模板渲染失败（values 缺失等） |
| 429 | `RATE_LIMITED` | 限流 |
| 500 | `INTERNAL` | 渲染器自身异常 |
| 503 | `NO_CLUSTER_ACCESS` | 请求了 `serverDryRun` 但服务无集群权限 |

---

## 3. B-1 实现骨架（exec helm）

```go
package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"os/exec"
	"strings"
	"time"
)

type RenderRequest struct {
	Chart struct {
		Repository string `json:"repository"`
		Chart      string `json:"chart"`
		Version    string `json:"version"`
		Digest     string `json:"digest"`
	} `json:"chart"`
	Release struct {
		Name      string `json:"name"`
		Namespace string `json:"namespace"`
	} `json:"release"`
	Values  map[string]any `json:"values"`
	Options struct {
		IncludeCRDs  bool   `json:"includeCRDs"`
		ServerDryRun bool   `json:"serverDryRun"`
		KubeVersion  string `json:"kubeVersion"`
	} `json:"options"`
}

func render(w http.ResponseWriter, r *http.Request) {
	defer r.Body.Close()
	var req RenderRequest
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		http.Error(w, `{"error":{"code":"BAD_REQUEST","message":"invalid json"}}`, http.StatusBadRequest)
		return
	}
	if req.Chart.Version == "" || req.Chart.Version == "latest" {
		http.Error(w, `{"error":{"code":"BAD_REQUEST","message":"version must be pinned"}}`, http.StatusBadRequest)
		return
	}

	ctx, cancel := context.WithTimeout(r.Context(), 60*time.Second)
	defer cancel()

	// values 走临时文件，不进命令行（避免长度限制与 shell 注入）
	vf, err := os.CreateTemp("", "values-*.yaml")
	if err != nil { /* 500 */ }
	defer os.Remove(vf.Name())
	enc := json.NewEncoder(vf)
	enc.SetIndent("", "  ")
	if err := enc.Encode(req.Values); err != nil { /* 500 */ }
	vf.Close()

	args := []string{
		"template", req.Release.Name,
		fmt.Sprintf("%s/%s", strings.TrimSuffix(req.Chart.Repository, "/"), req.Chart.Chart),
		"--version", req.Chart.Version,
		"--namespace", req.Release.Namespace,
		"--values", vf.Name(),
	}
	if req.Options.ServerDryRun {
		args = append(args, "--dry-run=server")
	}
	if !req.Options.IncludeCRDs {
		args = append(args, "--skip-crds")
	}
	if req.Options.KubeVersion != "" {
		args = append(args, "--kube-version", req.Options.KubeVersion)
	}

	cmd := exec.CommandContext(ctx, "helm", args...)
	var stdout, stderr bytes.Buffer
	cmd.Stdout, cmd.Stderr = &stdout, &stderr
	if err := cmd.Run(); err != nil {
		// 422：渲染失败（模板问题）；stderr 原文放进 message 便于定位
		w.WriteHeader(http.StatusUnprocessableEntity)
		json.NewEncoder(w).Encode(map[string]any{
			"error": map[string]any{
				"code": "RENDER_FAILED", "message": stderr.String(),
				"chart": req.Chart.Chart, "chartVersion": req.Chart.Version,
			},
		})
		return
	}

	// 输出多文档 YAML → 拆成 manifest 列表
	docs := splitYAMLDocuments(stdout.String())
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(map[string]any{
		"renderId": newRenderID(),
		"meta": map[string]any{
			"chart": req.Chart.Chart, "chartVersion": req.Chart.Version,
			"renderer": os.Getenv("RENDERER_VERSION"), "helmVersion": helmVersion(),
			"renderedAt": time.Now().UTC().Format(time.RFC3339),
		},
		"manifests": docs,
	})
}

func main() {
	mux := http.NewServeMux()
	mux.HandleFunc("/v1/render", render)
	mux.HandleFunc("/healthz", func(w http.ResponseWriter, r *http.Request) {
		w.Write([]byte("ok"))
	})
	srv := &http.Server{Addr: ":8080", Handler: mux, ReadHeaderTimeout: 5 * time.Second}
	srv.ListenAndServe()
}
```

> 上例为骨架：YAML 拆分、renderID 生成、错误分支按需补全。
> **安全提醒**：`exec` 用参数数组、不拼 shell 字符串；chart repository / name 需做白名单校验
> （防止被当成 SSRF / 任意 OCI 拉取通道）。

---

## 4. B-2 实现骨架（Helm SDK，注意 v4 变更）

Helm 4 的 Go 模块路径是 **`helm.sh/helm/v4/...`**（v3 为 `helm.sh/helm/v3/...`），
官方 SDK 示例见 [10-references](10-references.md)。

```go
import (
	"helm.sh/helm/v4/pkg/action"
	"helm.sh/helm/v4/pkg/chart/loader"
	"helm.sh/helm/v4/pkg/cli"
	"helm.sh/helm/v4/pkg/getter"
	"helm.sh/helm/v4/pkg/registry"
)

// settings 提供 Helm 的全局配置（KUBECONFIG、namespace、仓库配置等）
settings := cli.New()

// actionConfig 是 action 层的依赖注入容器：需要 Releases 存储、KubeClient、Capabilities
// —— 对"纯渲染"而言，Capabilities 与 KubeClient 可不注入（相当于 ClientOnly）。
actionConfig := new(action.Configuration)

// Install action 的关键字段（Helm 4）：
//   DryRunStrategy: "none" | "client" | "server"   ← 取代 v3 的 DryRun/ClientOnly 布尔对
//   WaitStrategy:   "watcher" | ...                  ← v4 引入的显式等待策略
//   PostRenderer:   可选的自定义后处理器
inst := action.NewInstall(actionConfig)
inst.ReleaseName = req.Release.Name
inst.Namespace = req.Release.Namespace
inst.Version = req.Chart.Version
inst.DryRunStrategy = "client"      // 只渲染不落集群
inst.WaitStrategy = ""              // dry-run 下不等待

// OCI 拉取需要 registry client
rc, err := registry.NewClient()
if err != nil { /* 500 */ }
inst.SetRegistryClient(rc)

// 定位并加载 chart
chartPath, err := inst.ChartPathOptions.LocateChart(ref, settings)
if err != nil { /* 404 CHART_NOT_FOUND */ }
ch, err := loader.Load(chartPath)
if err != nil { /* 500 */ }

// 执行渲染
rel, err := inst.Run(ch, req.Values)
// rel.Manifest 即渲染结果；rel.Info.Description 记录了本次渲染参数
```

> ⚠️ **版本对齐提醒**：Helm 4 的 `action` 包字段名与 v3 有实质差异
> （`DryRunStrategy` / `WaitStrategy` / `PostRenderer` 的引入，
> `helm upgrade` 默认改用 server-side apply）。
> **写完务必对照你所选 Helm 版本的 `pkg/action/install.go` 编译验证**，
> 不要照抄网上 v3 的示例。Helm 4.0.0 起 SDK 为 v4，v3 的 import 路径不会自动兼容。

---

## 5. 部署形态

### 5.1 集群内（GKE）

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: helm-render-api
  namespace: appteam
spec:
  replicas: 2                    # 多副本摊薄并发
  selector:
    matchLabels: { app: helm-render-api }
  template:
    metadata:
      labels: { app: helm-render-api }
    spec:
      serviceAccountName: helm-renderer       # 只读权限
      containers:
        - name: api
          image: example-registry/helm-render-api:1.0.0
          ports: [{ containerPort: 8080 }]
          readinessProbe:
            httpGet: { path: /healthz, port: 8080 }
          resources:
            requests: { cpu: 100m, memory: 128Mi }
            limits:   { cpu: 500m, memory: 512Mi }
---
apiVersion: v1
kind: Service
metadata:
  name: helm-render-api
  namespace: appteam
spec:
  selector: { app: helm-render-api }
  ports: [{ port: 80, targetPort: 8080 }]
```

**集群内部署的独有价值**：`serverDryRun=true` 时能读真实集群状态（`lookup`、capabilities），
这是 Cloud Run 版做不到的（除非额外打通网络与凭据）。

### 5.2 Cloud Run（GCP 受管）

```bash
gcloud run deploy helm-render-api \
  --image=example-registry/helm-render-api:1.0.0 \
  --region=REGION \
  --service-account=helm-render-api@example-project.iam.gserviceaccount.com \
  --no-allow-unauthenticated \
  --min-instances=0 --max-instances=20 \
  --cpu=1 --memory=512Mi
```

**取舍**：Cloud Run 免运维、审计在 GCP 内、但**默认无集群访问**。
若要 `serverDryRun`，需要给 SA 授 GKE 集群读权限 + 配置集群内网可达（VPC / Direct VPC egress）。

---

## 6. 安全要点

| 要点 | 做法 |
|:---|:---|
| **谁能调用** | 集群内：NetworkPolicy 限制来源；Cloud Run：去掉 `--allow-unauthenticated`，用 IAM 调 |
| **chart 白名单** | 只允许预置的 repository + chart 名，杜绝"任意 OCI 拉取"被当成 SSRF 通道 |
| **values 注入** | values 里若含 Secret，**只接受引用占位**（如 `gcp://secretmanager/...`），由下游在 apply 前解析 |
| **版本锁定** | 拒绝 `latest`；支持传入 digest 做强校验 |
| **资源上限** | 渲染超时（30~60s）、并发上限、请求体大小上限 |
| **输出规模** | manifest 很大时走 GCS 链接返回，而不是塞进响应体 |

---

## 7. 优缺点

| 优点 | 缺点 |
|:---|:---|
| 天然的"API 形态"，任何系统都能调 | 要自己写服务、自己运维、自己做鉴权 |
| 参数化程度最高 | 每次调用都 fork helm 进程（B-1），高并发下 CPU 开销明显 |
| 集群内部署时可读真实集群状态 | 集群内服务 = 又一个需要升级/打补丁的工作负载 |
| 返回结构化结果，便于调用方做 diff/policy 检查 | 状态是无状态的，调用方需自己保存 renderId → 结果的关联 |
| 可与准入策略组合（先渲染再校验） | —— |

---

## 8. 什么情况下选它

- ✅ 需要"**带参数、即时、反复**"渲染同一张 chart（多环境试参数）。
- ✅ 渲染结果要给**多个不同系统**消费（部署平台 / 配置中心 / 合规扫描）。
- ✅ 想把渲染能力做成**平台级服务**供多团队复用。
- ❌ 只是想把 SLIM 部署上去 → 直接用 [D GitOps 控制器](06-gitops-render-controllers.md)，别自己造服务。
- ❌ 一次性出份 YAML → 用 [A Job](03-in-cluster-render-job.md)。

---

## 9. 坑

| 现象 | 原因 | 处理 |
|:---|:---|:---|
| SDK 编译不过 | Helm 4 import 路径/`action` 字段变了 | 对照目标版本的 `pkg/action/install.go`；或退回 B-1 |
| 渲染结果和命令行不一致 | SDK 默认值与 CLI flag 默认值不同 | 显式设置所有关键字段（namespace、kubeVersion、includeCRDs） |
| `lookup` 恒为空 | 服务无集群访问或未开 `serverDryRun` | 给 SA 授集群读权限；请求带 `serverDryRun: true` |
| 偶发超时 | OCI 拉取慢 / chart 依赖多 | 加镜像缓存层（预 `helm pull`）；或用本地 chart 目录 |
| 大 chart 响应体过大 | manifest 太大 | 返回 GCS 链接 + sha256，调用方按需拉取 |
| 渲染服务被当成部署通道 | 调用方直接 apply | 契约层禁止 apply：接口只返回 YAML，不提供写集群端点 |
