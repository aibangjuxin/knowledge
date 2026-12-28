# Redis 跨项目迁移（redis-migration）

GCP Memorystore（Redis）实例在跨项目场景下的迁移方案：借助 VPC 对等与中转机打通网络，
再完成数据搬迁与切换。

## 文件

| 文件 | 说明 |
|:---|:---|
| [migrate-gcp-redis.md](migrate-gcp-redis.md) | GCP Redis 实例跨项目迁移方案（VPC 对等 + 中转机） |

## 相关

- [迁移（Migration）](../README.md)
- 网络连通性设计见 [network/vpc/](../../network/vpc/)
