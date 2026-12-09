# Buildpacks / CNB 生态

> **一句话结论**:Cloud Native Buildpacks(CNB)是一套「**不写 Dockerfile 也能把源码变成可运行镜像**」的规范,
> `pack` 是它的 CLI,`lifecycle` 是它的参考实现,`imgutil` 是它操作 OCI 镜像的底层库。

---

## 目录

| 文档 | 内容 | 适合谁 |
|---|---|---|
| [lifecycle.md](lifecycle.md) | CNB 规范的**参考实现**:六个构建阶段(analyzer→detector→restorer→extender→builder→exporter)、阶段间的 TOML 数据契约、buildpack 接口(detect/build/exec.d)、层模型(launch/build/cache)、rebase / 缓存 / 可复现构建 / SBOM、退出码分段 | 要读懂 `pack build` 到底怎么造镜像 / 排查构建失败 / 评估 CNB 能不能用 |
| [enterprise-image-build.md](enterprise-image-build.md) | 把 buildpack 逻辑搬进**企业内部**:统一构建基线、批量修 CVE(rebase)、供应链可信(SBOM+签名+可复现)、构建提速、内网离线、**自研内部 buildpack 把合规做成策略单元**;含 Cloud Build / Tekton / kpack 三种接入方式与四阶段落地路线 | 平台团队要统一构建与治理 / 要把「公司规定」从代码仓库挪进构建器 |
| [imgutil.md](imgutil.md) | CNB 官方镜像操作库:三个存储后端(local/remote/layout)、`Image`/`ImageIndex` 接口、层复用与 rebase、可复现构建的时间戳归一化、containerd 快照器回归坑 | 要读 `pack build` 源码 / 自己写镜像改写工具 / 排查导出镜像异常 |

---

## 速查卡

| 维度 | 事实 |
|---|---|
| 规范 | CNB(Cloud Native Buildpacks),CNCF 托管项目(**2026 年已毕业**),buildpacks 官方组织维护 |
| 工具链 | `pack` CLI(本地/CI 构建)、`lifecycle`(analyzer→detector→restorer→extender→builder→exporter)、`kpack`(K8s 控制器)、`buildpacks-community` |
| lifecycle | 规范的**唯一参考实现**;v0.21.31 支持 Platform API 0.7–0.15、Buildpack API 0.7–0.12;详见 [lifecycle.md](lifecycle.md) |
| 镜像底座 | builder 镜像 = build image(工具链)+ run image(运行时)+ 若干 buildpack |
| 镜像层模型 | build 层和 run 层**分开导出**;应用层可从上一版镜像**复用**;基础镜像可整段**rebase** |
| 关键库 | [`imgutil`](imgutil.md) —— 封装 OCI 镜像读写;底层是 `google/go-containerregistry` |
| 与 Dockerfile 的差别 | 构建步骤不写在仓库里,而是写在 buildpack 里;基础 OS/运行时随 builder 版本走 |
| 企业价值 | 构建策略从「每个仓库的 Dockerfile」搬到「一个可版本化的 builder 镜像」;配套见 [enterprise-image-build.md](enterprise-image-build.md) |
| 何时**不该**用 | 需要自定义系统包 / 精细控制多阶段 / 追求最短构建时长 —— 那种场景手写 Dockerfile 更快 |

---

## 30 秒版

```bash
# 用官方 builder 把源码变成镜像(不需要 Dockerfile)
pack build myapp --builder paketobuildpacks/builder-jammy-base:latest myapp:latest

# 换基础镜像(rebase):应用层不变,只换 run image
pack rebase myapp:latest myapp:latest --run-image paketobuildpacks/run-jammy-base:latest

# 用缓存镜像加速(层内容只从 cache 恢复)
pack build myapp --builder <builder> --cache-image <registry>/cache/myapp:latest myapp:latest
```
