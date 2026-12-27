# 数据与存储（Data）

本分类收录 GCP **数据与存储** 的实操笔记：数据仓库、NoSQL 文档库、对象存储、消息队列、关系库，以及 Kubernetes 上的持久化卷方案。

- 全部文件：**154**（其中 Markdown **113**）
- 覆盖产品：BigQuery · Firestore · Cloud Storage · Pub/Sub · Cloud SQL · GKE Storage（PV/PVC / NAS / NFS / Bucket）

## 子目录

| 子目录 | 说明 | 文件数 |
|:---|:---|:---|
| [bigquery/](bigquery/) | BigQuery 基础实践、建表与 schema、插入更新、跨项目复制与 CMEK | 7（7 md） |
| [firestore/](firestore/) | Firestore 使用与备份文档、租户设计、数据导出，含 [docs/](firestore/docs/) 与 [scripts/](firestore/scripts/) | 16（9 md） |
| [gcs/](gcs/) | GCS 存储桶批量创建、权限绑定、版本生命周期、迁移与校验脚本 | 19（13 md） |
| [pub-sub/](pub-sub/) | Pub/Sub 消息模型、ack 与死信队列、流式拉取、跨项目排查，含 [css2/](pub-sub/css2/)、[pub-sub-cmek/](pub-sub/pub-sub-cmek/) | 57（52 md） |
| [sql/](sql/) | Cloud SQL for PostgreSQL 概念与数据同步脚本 | 4（3 md） |
| [storage/](storage/) | 存储方案对比（Bucket / NAS / NFS）、GKE PV/PVC 与 StorageClass 设计、备份与传输，含 [buckets/](storage/buckets/)、[nas/](storage/nas/)、[nfs/](storage/nfs/) | 51（29 md） |

## 重点内容

- [storage/STORAGE-3-PROTOCOLS-COMPARISON.md](storage/STORAGE-3-PROTOCOLS-COMPARISON.md)：SMB / NFS / Bucket 三种挂载协议对照总表，选型先读这篇。
- [storage/pv-with-pvc.md](storage/pv-with-pvc.md)：PV 与 PVC 的作用域概念澄清（集群级 vs namespace 级）。
- [storage/nas/ADR-009-gke-pod-mount-internal-nas-security-review.md](storage/nas/ADR-009-gke-pod-mount-internal-nas-security-review.md)：GKE Pod 挂载 NAS 的安全与架构影响评估（ADR-009 主体）。
- [storage/buckets/ADR-011-gke-pod-cross-project-bucket-security-review.md](storage/buckets/ADR-011-gke-pod-cross-project-bucket-security-review.md)：GKE Pod 跨项目访问 Bucket 的安全与架构影响评估（ADR-011 主体）。
- [firestore/README.md](firestore/README.md)：Firestore 知识库入口与索引。
- [firestore/docs/tenant-design.md](firestore/docs/tenant-design.md)：Firestore 多租户数据集成与分析架构设计。
- [gcs/README.md](gcs/README.md)：GCS 存储桶批量创建与权限绑定脚本用法。
- [pub-sub/pub-sub-summary.md](pub-sub/pub-sub-summary.md)：Pub/Sub 核心概念总览。
- [pub-sub/dlq.md](pub-sub/dlq.md)：死信队列（DLQ）处理。
- [bigquery/create-table-schema.md](bigquery/create-table-schema.md)：BigQuery 建表与 schema 实践。
- [sql/gcp-postgresql.md](sql/gcp-postgresql.md)：Cloud SQL PostgreSQL 基础概念。

## 相关

- 上级：[GCP 知识库](../README.md)
- 兄弟分类：[计算资源](../compute/README.md) · [平台工程](../platform/README.md) · [架构决策记录](../adr/README.md)
- 相关 ADR：[ADR-009 / ADR-011 索引](../adr/README.md)
