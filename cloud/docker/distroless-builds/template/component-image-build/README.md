# __COMPONENT__-image-build

> 上游组件 **__COMPONENT__** 的内部再分发仓库：
> 取上游源码 → 依赖治理 → distroless 组装 → 扫描门禁 → 证据归档 → 晋级发布。
>
> 设计依据：`distroless-builds/01-upstream-respin-pattern.md`（通用骨架）+
> `02-cve-violation-remediation-best-practices.md`（CVE/Violation 运营系统）。

## 快速开始（从模板实例化）

```bash
# 1. 复制模板为新仓库
cp -R template/component-image-build ../__COMPONENT__-image-build
cd ../__COMPONENT__-image-build
git init
chmod +x scripts/*.sh tests/smoke/smoke.sh

# 2. 替换全部占位符（__XXX__ 形式），一个都不能剩
grep -rn '__[A-Z_]*__' . --exclude-dir=.git

# 3. 校验（占位符未替换、基础镜像未钉 digest、例外过期都会在这里失败）
make validate

# 4. 本地走一遍候选构建（不推送）
make candidate

# 5. 扫描门禁（需要候选镜像 digest）
make scan IMAGE_REF=<repository>@sha256:<digest>
```

## 实例化检查清单

- [ ] `versions.conf`：上游坐标、校验和、工具链、基础镜像 digest 全部填实
- [ ] 基础镜像 variant 有理由注释（为什么是 static / base / cc）
- [ ] `.github/CODEOWNERS`：`versions.conf` 与 `policy/` 有强制评审人
- [ ] `policy/gate.yaml`：阈值与 SLA 已按团队实际校准
- [ ] `policy/exceptions.yaml`：为空，或每条都有 owner / 审批人 / 到期日
- [ ] `ci/`：Cloud Build 触发器与每日重建已创建（只产候选，不推正式标签）
- [ ] `tests/smoke/`：冒烟命令换成本组件的真实命令
- [ ] `docs/decisions/0001-runtime-variant.md`：variant 选择已记录
- [ ] 部署侧引用 digest，并已配置准入策略（禁 debug、nonroot、签名校验）

## 目录结构

```text
.
├── versions.conf            # ★ 版本事实：唯一允许出现版本号的地方
├── policy/
│   ├── gate.yaml            # 门禁阈值与 SLA
│   ├── exceptions.yaml      # 限时例外（到期自动失效）
│   └── vex/                 # VEX 声明（not_affected 论证）
├── ci/                      # Cloud Build 构建与触发器定义
├── scripts/                 # 六段式流水线（00 校验 → 60 晋级）
│   └── hooks/               # 本组件特有钩子
├── docker/Dockerfile.runtime
├── patches/                 # 源码补丁（每个都要写退出条件）
├── tests/{smoke,contract}/  # 冒烟与契约测试
├── docs/{runbooks,decisions}/
├── evidence/                # 证据说明（大文件落对象存储，不进 Git）
├── Makefile                 # 本地入口：validate / candidate / scan / promote
└── renovate.json            # 依赖更新自动化（只开 PR，不自动合并）
```

## 日常操作

| 场景 | 动作 |
|---|---|
| 修 CVE（L0/L1/L2/L3） | 改 `versions.conf` 一行 → PR → 自动重建候选 → 门禁 → 晋级 |
| 上游未修 | `patches/` 打补丁或内部 fork + replace，写明退出条件 |
| 暂时修不了 | `policy/exceptions.yaml` 加一条，带补偿控制与到期日 |
| 误报 / 不可达 | `policy/vex/` 加一条 not_affected 声明，附证据 |
| 回滚 | 部署指回旧 digest，不要重建旧版本 |

## 已知限制

- 本模板默认上游是 Go module（有依赖缝）。非 Go 上游需改
  `scripts/10-fetch-source.sh` 与 `20-apply-overrides.sh`。
- 运行时需要 git/helm 等工具的组件装不进 distroless，
  需换完整发行版基础镜像，此时 L0（OS 层 CVE）是长期主战场，
  每日重建与基础镜像年龄门禁不可省。
