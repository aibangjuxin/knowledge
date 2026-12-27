# distroless-builds/ · 上游组件的内部再分发（定制镜像构建）

> **这个目录在做什么**
>
> 把上游开源组件（Gatekeeper/OPA、Argo CD、……）**编译成我方定制镜像**、
> **按天自动重建**、**快速修 CVE** 的一整套方法论。
>
> 起点问题：
> **"上游修得慢时，我们怎么在内部先修？仓库里的文件该怎么组织？"**

---

## 0. 一页速览

| 问题 | 答案 |
|---|---|
| **每个上游都要重新设计一套吗？** | ❌ 不需要。一副**通用骨架**（六段式流水线 + 四条正交轴），差异被压缩进 **4 个变量**：是不是 Go / 源码怎么取 / 产物形态 / 运行时需要什么 |
| **Git 仓库结构怎么定？** | **一个仓库 = 一个组件**，固定 6 类目录/文件：版本事实 / 工序单 / 构建脚本 / 补丁 / 镜像定义 / 证据 |
| **版本号放哪？** | ★ **只允许出现在 `versions.conf` 一处**（版本轴与执行轴分离） |
| **怎么快速修 Go CVE？** | ★ **依赖缝**：在主模块里 `go mod edit -require` 抬版本 → `go mod tidy` → **断言覆盖生效** → 编译 → 归档最终 `go.sum` |
| **上游还没修怎么办？** | 内部 fork + `replace` 指向私有模块（配 `GOPRIVATE` / `GONOSUMDB`），并自己钉 `h1:` |
| **基础镜像怎么选？** | 纯静态 → distroless（OS 层 CVE ≈ 0）；需要 git/helm/证书 → 完整发行版（OS 层 CVE 是主战场） |

---

## 1. 文档清单

| # | 文档 | 内容 |
|---|---|---|
| 01 | [01-upstream-respin-pattern.md](01-upstream-respin-pattern.md) | ★ **通用骨架 / 4 个变量 / 四条轴 / Git 仓库模板 / Go 专属机制（CVE 修复命令序列）/ 决策树 / 反模式** |
| 02 | [02-cve-violation-remediation-best-practices.md](02-cve-violation-remediation-best-practices.md) | ★ **CVE / Violation 运营系统：六层归类 / 分诊 / 八条修复路线 / 仓库结构扩展 / 四道门禁 / VEX 与限时例外 / 晋级回滚 / 度量** |
| 模板 | [template/component-image-build/](template/component-image-build/) | ★ **组件仓库模板骨架（30 个文件）：versions.conf / policy / 六段式 scripts / Cloud Build / Dockerfile / runbook，复制后替换占位符即可实例化** |

---

## 2. 相关文档（同仓库）

| 文档 | 关系 |
|---|---|
| [../multistage-builds/distroless.md](../multistage-builds/distroless.md) | ★ distroless 镜像家族、EOL 时间线、迁移 playbook |
| [../multistage-builds/multistage-build-concepts.md](../multistage-builds/multistage-build-concepts.md) | 多阶段构建与 distroless 的概念澄清 |
| [../byoc/dockerfile-templates.md](../byoc/dockerfile-templates.md) | Go / Python / Node / ML 的 Dockerfile 模板 |
| [../../develop/go/Dockerfile](../../../develop/go/Dockerfile) | 真实 Go 多阶段构建：`go mod download` 单独分层做缓存 |
| [../../develop/go/go.mod](../../../develop/go/go.mod) | 真实 `go.mod`：主依赖 + 一堆 `// indirect` |

---

## 3. 两个已完成案例（在另一个仓库 `gcp`）

| 案例 | 文档 |
|---|---|
| **A · Gatekeeper（OPA）** | `gcp/compute/gke/opa-gatekeeper/build/` —— 完整流水线 + 可运行 POC |
| **B · Argo CD** | `gcp/platform/gitops/argocd-topics/build/` —— 同一个骨架下的另一个组件 |

> 本目录是**把两个案例抽象成可复用方法论**的那一层。
