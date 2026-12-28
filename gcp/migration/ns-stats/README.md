# Namespace 采集与统计（ns-stats）

迁移**盘点阶段**用的 GKE namespace 信息采集与资源统计脚本。这里回答三个问题：
迁移前有哪些 namespace、每个 namespace 里有什么资源、总共要搬多少。

## 脚本

| 文件 | 说明 |
|:---|:---|
| [get-ns-info.sh](get-ns-info.sh) · [get-ns-info.md](get-ns-info.md) | GKE namespace 信息采集（循环版，文档与脚本） |
| [get-ns-info-fast.sh](get-ns-info-fast.sh) · [get-ns-info-fast.md](get-ns-info-fast.md) | 基于 JSON 解析的加速版采集脚本 |
| [get-ns-stats.sh](get-ns-stats.sh) · [get-ns-stats.md](get-ns-stats.md) | namespace 资源统计（迁移视角） |
| [get-ns-stats-optimized.sh](get-ns-stats-optimized.sh) · [get-ns-stats-optimized.md](get-ns-stats-optimized.md) | 统计脚本的快速执行优化版 |
| [get-ns-stats-gemini.sh](get-ns-stats-gemini.sh) | 统计脚本的 Gemini 增强版本 |
| [get-ns-stats-kiro-enhance.sh](get-ns-stats-kiro-enhance.sh) | 统计脚本的 Kiro 增强版本 |

## 相关

- [迁移（Migration）](../README.md)
- 统计报告存档见 [migration-info/](../migration-info/)
- 实际搬迁工具见 [pop-migrate/](../pop-migrate/)
