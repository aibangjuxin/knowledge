# evidence/ —— 证据轴

每次构建的证据由 `scripts/50-collect-evidence.sh` 生成到 `evidence/out/`，
**不进 Git**（已在 .gitignore），上传到对象存储并设置保留期。

## 证据包内容（全部绑定镜像 digest）

| 文件 | 内容 |
|---|---|
| `manifest.txt` | 组件、上游版本、镜像 digest、基础/builder digest、Git 修订、构建时间 |
| `sbom.cyclonedx.json` | SBOM（归层与审计的事实源） |
| `scan-*.json` | 主力扫描器报告 |
| `govulncheck.txt` | Go 可达性检查输出 |
| `go.mod.resolved` / `go.sum.resolved` | 覆盖生效后的最终依赖清单 |
| `versions.conf.snapshot` 等 | 构建时的事实与策略快照 |
| `SHA256SUMS` | 证据包完整性校验 |

## 纪律

- 证据只留在 CI 日志 = 没有证据（日志会过期）。
- 归档失败视同发布失败，不晋级。
- 签名与 provenance（SLSA）由 CI/平台生成，与本证据包互补，
  准入闸（G4）验的是签名，审计查的是本证据包。
- 保留期：至少覆盖正式镜像的生命周期 + 审计要求，写进对象存储策略。
