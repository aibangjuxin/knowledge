# Docker 知识库

## 目录描述
本目录包含Docker容器化技术相关的知识、实践经验和解决方案。

## 目录结构
```
docker/
├── docs/                     # Markdown文档
├── multistage-builds/        # 多阶段构建相关内容
├── byoc/                     # Bring Your Own Container 模式（Vertex AI / Cloud Run / SageMaker / ...）
├── distroless-builds/        # 上游组件的内部再分发（定制镜像构建 / CVE 快速修复）
├── scripts/                  # Shell脚本
└── README.md                 # 本说明文件
```

## 子目录说明 (按功能分类)
### byoc/ - BYOC 模式
- `README.md` — 概念、适用场景、平台一览
- `best-practices.md` — 镜像设计、体积、安全、可观测、CI/CD 集成的工程实践
- `platforms.md` — Vertex AI / Cloud Run / SageMaker / GitHub Actions / Cloudflare Containers 的 BYOC 特例
- `dockerfile-templates.md` — Python / Node / Go / ML / Static site 五个经过验证的模板

### distroless-builds/ - 上游组件的内部再分发
- `README.md` — 一页速览 + 索引
- `01-upstream-respin-pattern.md` — **通用骨架**（六段式流水线 + 四条轴）、4 个决定差异的变量、
  **Git 仓库标准结构**、**Go 专属机制**（go.mod / MVS / replace / 修 Go CVE 的完整命令序列）、决策树、反模式

### docs/ - 文档
- `Dockeffile-user-pass-violation.md`: Dockerfile用户密码违规相关
- `Docker-annotations.md`: Docker注解相关知识
- `docker-image-lifecycle.md`: Docker镜像生命周期
- `Docker-prune.md`: Docker清理相关
- `docker-python.md`: Docker与Python相关
- `docker-sepcial.md`: Docker特殊用法
- `docker-utf8.md`: Docker UTF-8编码相关
- `java-version.md`: Java版本相关
- `mac-Docker-nas.md`: Mac Docker与NAS相关
- `merged-scripts.md`: 合并脚本相关
- `network-multitool.md`: 网络多工具相关
- `how-to-mini-dockerfile.md`: 如何构建最小 Docker 镜像（scratch / distroless / buildx 全面指南）
- `utf-8.md`: UTF-8编码相关

### scripts/ - 脚本
- `debug-java-pod.sh`: 调试Java Pod的脚本

## 快速检索
- Docker镜像构建: 查看 `multistage-builds/` 目录及相关构建文档
- Docker网络: 查看 `docs/` 目录中的 `network-multitool.md`
- Docker优化: 查看 `docs/` 目录中的 `Docker-prune.md`
- 特殊配置: 查看 `docs/` 目录中的 `Docker-annotations.md`
- **BYOC 模式（Vertex AI / Cloud Run / SageMaker / ...）**: 查看 `byoc/` 目录
- **把上游开源组件编成我方定制镜像 / 快速修 CVE / 每天重建**: 查看 `distroless-builds/` 目录
- 脚本: 查看 `scripts/` 目录