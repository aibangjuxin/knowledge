# 04 · Helm 渲染管线（"渲染 helm 对应的资源"怎么落地）

## 4.1 `helm template` 的正确用法

```bash
# 渲染 SLIM chart（OCI）
helm template slim oci://ghcr.io/agntcy/slim/helm/slim \
  --version v2.9.2 \
  --namespace appteam \
  --values slim-values.yaml

# 只看某一个模板（便于抽取 sidecar 片段）
helm template slim oci://ghcr.io/agntcy/slim/helm/slim \
  --version v2.9.2 -n appteam \
  --show-only templates/deployment.yaml

# 输出成文件 + 校验能否被 API Server 接受
helm template slim oci://ghcr.io/agntcy/slim/helm/slim --version v2.9.2 -n appteam > slim.yaml
kubectl apply --dry-run=server -f slim.yaml

# 渲染时允许访问集群（lookup 生效）
helm template slim oci://ghcr.io/agntcy/slim/helm/slim --version v2.9.2 -n appteam --dry-run=server
```

关键点：

| 点 | 说明 |
|---|---|
| `template` 默认**不连集群** | `lookup` 函数返回空 → 依赖集群状态的模板会渲染成"空"结果 |
| `--dry-run=server` | 渲染时连集群，`lookup` 生效，同时做 schema 校验 |
| `--api-versions` / `--kube-version` | chart 里有 `Capabilities.KubeVersion` 判断时必须指定，否则用 helm 内置默认值 |
| `--include-crds` | 需要把 CRD 一起渲染时加上 |
| `--show-only` | 精确取某个模板，**sidecar 抽取就靠它** |
| `helm lint` | CI 里对 chart 和 values 做静态检查 |

---

## 4.2 "渲染 → 抽取 sidecar" 的三种做法

### 做法 1：`--show-only` + yq 抽取（推荐）

```bash
# 1) 渲染 Deployment 模板
helm template slim oci://ghcr.io/agntcy/slim/helm/slim \
  --version v2.9.2 -n appteam \
  --show-only templates/deployment.yaml > slim-deploy.yaml

# 2) 抽出容器定义（去掉 Helm 注入的字段：resources/probes/env 由我们自定义）
yq '.spec.template.spec.containers[0]' slim-deploy.yaml > slim-container.yaml

# 3) 抽出 ConfigMap 内容（渲染后的 config.yaml）
helm template slim oci://ghcr.io/agntcy/slim/helm/slim \
  --version v2.9.2 -n appteam \
  --show-only templates/configmap.yaml \
  | yq '.data."config.yaml"' > slim-config.yaml
```

### 做法 2：Kustomize `helmCharts`（一条命令搞定"渲染 + 合并"）

Kustomize 内置 Helm 支持（需要本机有 `helm` 二进制）：

```yaml
helmCharts:
  - repo: ghcr.io/agntcy/slim/helm
    chart: slim
    releaseName: slim
    version: 2.9.2
    namespace: appteam
    valuesFile: slim-values.yaml
    includeCRDs: true
helmGlobals:
  chartHome: charts
  helmHome: .helm-home
```

### 做法 3：Go SDK（把 Helm 当库用）

Go 里直接调用 Helm 引擎，做"渲染成 API 对象"：

```go
import (
    "helm.sh/helm/v3/pkg/chart/loader"
    "helm.sh/helm/v3/pkg/chartutil"
    "helm.sh/helm/v3/pkg/engine"
)

// 1) 载入 chart
ch, err := loader.Load("charts/slim")

// 2) 构造 values
vals, err := chartutil.ToRenderValues(ch, userValues, chartutil.ReleaseOptions{
    Name:      "slim",
    Namespace: "appteam",
    Revision:  1,
    IsInstall: true,
}, nil)

// 3) 渲染
out, err := engine.Render(ch, vals)
```

**什么时候用 Go SDK**：

- 需要"渲染 + 二次处理 + 生成新资源"（比如把 Deployment 的容器抽出来塞进别的 Deployment）。
- 需要把渲染能力嵌入自己的 CLI / CI 工具。
- 需要批量渲染多份 values。

代价：引入 helm 库依赖（`helm.sh/helm/v3` 体积不小），但**镜像里不需要 helm 二进制**。

---

## 4.3 后处理钩子：Helm post-renderer / Flux postRenderers / Argo CD

### Helm post-renderer（渲染后处理，最通用）

```bash
helm upgrade --install api ./charts/api \
  --namespace appteam \
  --post-renderer ./scripts/inject-sidecar.sh
```

```bash
#!/usr/bin/env bash
# post-renderer: stdin = 渲染后的 YAML, stdout = 改过的 YAML
set -euo pipefail
tmp_in=$(mktemp); tmp_out=$(mktemp)
cat > "$tmp_in"

if command -v yq >/dev/null 2>&1; then
  yq eval-all '
    select(.kind == "Deployment") |
      .spec.template.spec.containers += [load("/etc/slim/sidecar-container.yaml") ]
  ' "$tmp_in" > "$tmp_out"
else
  cp "$tmp_in" "$tmp_out"
fi

cat "$tmp_out"
```

> post-renderer 的输入是**完整渲染结果**（多文档 YAML），输出必须仍是合法的多文档 YAML。

### Flux HelmRelease postRenderers

```yaml
apiVersion: helm.toolkit.fluxcd.io/v2beta1
kind: HelmRelease
metadata:
  name: api
  namespace: appteam
spec:
  interval: 5m
  chart:
    spec:
      chart: api
      version: 1.4.2
      sourceRef:
        kind: HelmRepository
        name: internal-charts
  postRenderers:
    - kustomize:
        patches:
          - target:
              kind: Deployment
              name: api
            patch: |-
              apiVersion: apps/v1
              kind: Deployment
              metadata:
                name: api
              spec:
                template:
                  spec:
                    containers:
                      - name: slim
                        image: ghcr.io/agntcy/slim:3.4.6
                        command: ["/slim"]
                        args: ["--config", "/etc/slim/config.yaml"]
```

### Argo CD

Argo CD 没有 Flux 那种 `postRenderers`，但可以用 **Kustomize 集成**（`kustomize.yaml` / Application 里的 kustomize 配置）
在 Argo CD 侧做同样的 patch；注意 Argo CD 的 kustomize 默认**不启用 helm inflation**，需要显式开启。

---

## 4.4 渲染期 vs 运行期

| 维度 | 渲染期（CI） | 运行期（Pod 内） |
|---|---|---|
| 延迟 | 部署时一次 | 每次启动 |
| 失败面 | 部署失败（可回滚） | Pod 起不来 / 业务降级 |
| 权限 | CI 身份 | Pod 身份（可能需要写 API Server） |
| 可审计 | Git diff | 难 |
| 幂等 | 天然幂等 | 需要自己保证 |
| 网络依赖 | 需要访问 chart 仓库 | 需要访问 chart 仓库（或镜像内烤 chart） |
| **推荐** | ✅ | ❌（除非要动态渲染） |

**结论**：除非确有"运行期按租户/按请求渲染"的诉求，否则一律在 CI 期渲染。

> 想把`运行期渲染`做成一个 HTTP 服务（sidecar / 独立 Deployment / 与 GitOps 组合）的完整设计，
> 见 [10-render-as-api-service.md](10-render-as-api-service.md)。

---

## 4.5 渲染产物落库的组织方式

推荐把"渲染产物"和"源"分开：

```
git repo
├── charts/                    # 源：自己的 helm chart
│   └── api/
├── manifests/                 # 渲染产物（可由 CI 自动生成并提交）
│   ├── base/
│   │   ├── api-deployment.yaml
│   │   └── slim-sidecar.yaml
│   └── overlays/
│       └── production/
└── scripts/
    ├── render-slim.sh         # helm template → 抽 container/config
    └── inject-sidecar.sh      # post-renderer
```

好处：GitOps 工具（Argo CD / Flux）只认 YAML，不认 chart 语义；
出问题时可以直接 diff 两份 YAML 定位是 chart 变了还是注入逻辑变了。

