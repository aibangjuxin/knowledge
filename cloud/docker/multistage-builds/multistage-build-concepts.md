# 多阶段构建 (Multistage Builds) 与 Distroless 概念笔记

> 本文用途: 澄清 **distroless** 概念 + 记录 POC 目标与结果 + 留存旧 Dockerfile 模板。
> 延伸阅读: [distroless.md](distroless.md) · [multi-stage-summary.md](multi-stage-summary.md) ·
> [multistage-build-analysis.md](multistage-build-analysis.md) · [migration-guide.md](migration-guide.md)

---

## 1. Distroless 是什么:"无发行版",而不是"无操作系统"

**一句话**: Distroless 并不是"无分配的",而是 **"无发行版的"(distro + less)** ——
构建容器镜像时只打包应用及其必需的运行时依赖,去掉完整的 Linux 发行版生态。

### 1.1 词源与引申

- **构词拆解**:`distro`(Linux distribution,发行版,如 Ubuntu、Debian、Alpine)
  + `-less`(没有、不含)。
- **概念由来**:最早由 Google 在容器安全与精简实践中推广
  ([GoogleContainerTools/distroless](https://github.com/GoogleContainerTools/distroless))。
  传统镜像把整个操作系统发行版塞进容器,而 distroless 把"操作系统外壳"剥离掉,
  只留进程能跑起来的最小文件集。
- **类比**:和 "serverless 不等于没有服务器" 是一个梗 —— distroless 不等于"没有 OS",
  内核 ABI、libc、CA 证书、时区数据都还在,少的是"发行版用户态工具链"。

### 1.2 在构建容器时具体代表什么

| 维度 | 表现 |
|---|---|
| **没有 Shell** | 通常没有 `/bin/sh` 或 `/bin/bash`,攻击者即便拿到 RCE 也更难直接起交互式命令 |
| **没有包管理器** | 不包含 apt、yum、apk 等工具,减少系统级组件和 CVE 暴露面 |
| **没有常规命令行工具** | 一般没有 `ls`、`curl`、`ps` 等 coreutils,镜像体积更小、拉取更快 |
| **保留什么** | 你的二进制/字节码产物、必要的动态链接库、CA 证书、时区数据,以及极简运行时(如 Java/Node/Python 对应变体) |

### 1.3 常见误区

- **和 Alpine 的区别**:Alpine 仍属于"有发行版"的轻量镜像(有 `apk` 和 BusyBox/`ash`);
  distroless 连发行版用户态工具链都省去了。但 Alpine 用 musl libc,distroless 保持 glibc,
  兼容 Debian 生态的原生扩展 —— 这是"体积更小"之外选型时的关键差异。
- **调试代价**:线上出问题时很难直接 `docker exec -it` 排查,通常配合
  多阶段构建(multi-stage build)或使用官方提供的 `:debug` 变体镜像。
- **名字容易误解**:它不是"什么都不分发的空镜像",也不是"没有操作系统的镜像"。

### 1.4 落地建议

1. **用多阶段构建收尾**:构建阶段用完整发行版装依赖,运行阶段用 distroless 只放产物。
2. **调试不要靠 prod 镜像**:本地/预发用 `:debug` 变体,生产用 ephemeral debug
   容器(`kubectl debug`)或 sidecar。
3. **非 root 运行**:配合 `:nonroot` 标签与 `runAsNonRoot: true`。
4. **锁定基础镜像版本与 glibc**:构建阶段与运行阶段的 glibc 版本需匹配,
   否则动态链接程序启动即失败(详见 [distroless.md](distroless.md) §6.5)。

---

## 2. POC —— 用 distroless 镜像作为 docker 基础镜像
POC - Use distroless image as base image for docker
我们需要进行一个多阶段构建 (multistage builds)的可行性分析.下面是需要考虑一些方面
Definition of Done - Do a poc to using distroless image and pilot with one or two real API to identify the gap.
Action Requirement/Task
Breakdown/Project Plan
Issue/Feature analysis
Development Task
Testing Task
Deployment Task
Documentation
Demo & Training


Reduced our Docker image size from 588 MB to 47.7 MB.

Original build:
- Full Python 3.9 base image
- Multiple RUN instructions creating excess layers
- No .dockerignore file
- Single stage build with all dependencies

Optimizations applied:
1. Lightweight base image
- Switched to Python 3.9-alpine
- 95% smaller and faster to pull

2. Layer optimization
- Combined related commands
- Reduced redundant RUN instructions

3. .dockerignore file
- Excluded venv, cache, and temp files
- Reduced build context

4. Multi stage builds
- Build stage with dependencies
- Production stage with only required runtime files

Results:
- Image size: 47.7 MB (down from 588 MB)
- Size reduction: −91.89%
- Faster container startup
- Reduced deployment time and storage usage

Small optimizations compound. Every MB saved accelerates every build.

58K+ read my DevOps and Cloud newsletter: https://techopsexamples.com/subscribe

What do we cover: 
DevOps, Cloud, Kubernetes, IaC, GitOps, MLOps




[https://yeasy.gitbook.io/docker_practice/image/multistage-builds](https://yeasy.gitbook.io/docker_practice/image/multistage-builds)

## 3. 旧 Dockerfile 模板(Java)

这个是我们旧的Dockerfile模版
- Dockerfile
````Dockerfile
FROM FROM nus.companydomain:18080/zuljava-jre-Ubuntu-17:latest
# set env
ENV DEBIAN_FRONTEND=noninteractive
ENV API_NAME
ENV API_VERSION
ENV API_NAME=${API_NAME}
ENV API_VERSION=${API_VERSION}
USER root
# apt update
RUN --mount-type=secret,id=auth,target=/etc/apt/auth.conf \
    apt-get update && \
    apt-get install -y --no-install-recommends curl wget gnupg2 && \
    apt-get clean && \
    rm -rf /var/lib/apt/lists/*

COPY ${API_NAME}-${API_VERSION}.jar /opt/apps/
COPY ["wrapper.sh","abc.sh","/opt/"]
RUN chmod +x /opt/wrapper.sh /opt/abc.sh
# Create api admin
RUN groupadd -g 3000 apigroup
RUN useradd -u 3000 -g 3000 -ms /bin/bash apiadmin
RUN chown -R apiadmin:apigroup /opt/
RUN chmod u+s /usr/bin/rm
# start api
WORKDIR /opt
USER apiadmin
CMD ./wrapper.sh ${API_NAME} ${API_VERSION}
# docker build
# docker build -t apiname:latest --build-arg API_NAME=apiname --build-arg API_VERSION=2.0.0 .
````
- `wrapper.sh`
```bash
#!/bin/bash
function start_api() {
  java -jar /opt/apps/$API_NAME-$API_VERSION.jar
}
start_api
```

---

## 4. 本目录相关文档

| 文件 | 内容 |
|---|---|
| `multistage-build-concepts.md` | 本文:Distroless 概念澄清 + POC 目标 + 旧 Dockerfile 模板(Java) |
| `distroless.md` | Distroless 基础镜像说明:镜像列表、EOL 时间线、常见坑、决策树 |
| `multi-stage-summary.md` | 以 cluster-proxy 为例的多阶段构建总结(收益、缓存矩阵、改造点) |
| `multistage-build-analysis.md` | Java 应用的 Multistage + Distroless 迁移方案 |
| `migration-guide.md` | Multistage 迁移步骤与故障排查 |
| `Dockerfile.md` | 多阶段 Dockerfile 逐段详解(Java 版) |
