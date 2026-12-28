# Artifact Registry

## 文档

| 文件 | 内容 |
|:--|:--|
| [cleanup-policy-assessment.md](cleanup-policy-assessment.md) | Cleanup policy 评估报告：参数模型、调整方式（CLI/控制台/Terraform）、删除时间逻辑、镜像使用情况判定、风险矩阵与 Runbook |
| [gar-container.md](gar-container.md) | GAR 容器镜像（container）仓库的构建、推送与使用说明 |
| [cleanup-policy-design.md](cleanup-policy-design.md) | 清理策略**设计稿**：在用集合三层采集、发布侧 tag 规范与策略映射、非生产范围与生产隔离、S0–S8 门禁式执行流程（dry run 评审 → 关闭 dry run → 验证留痕）、风险登记与待确认问题 |

## 相关文档

| 文件 | 内容 |
|:--|:--|
| [04-nexus-dev-to-prd-promotion.md](../../devops/docker/docs/04-nexus-dev-to-prd-promotion.md) | Nexus Dev → Nexus PRD → GAR → GKE 的镜像晋级链路：digest 无损复制、扫描/签名/审批四层门禁、审计留痕与巡检（本目录的 GAR 只作为「消费端」，不是构建源） |

## 脚本

| 文件 | 用途 |
|:--|:--|
| [scripts/cleanup-policy-audit.sh](scripts/cleanup-policy-audit.sh) | 只读评估脚本：导出仓库策略 → 盘点版本 → 离线推演"谁会被删/何时删" → 与 GKE 工作负载镜像引用交叉比对（标 ⚠ 仍被引用） |

```bash
gcp/compute/artifact-registry/scripts/cleanup-policy-audit.sh \
  --project example-project --location us-central1 --repository example-repo \
  --kube-context my-cluster --json
```
