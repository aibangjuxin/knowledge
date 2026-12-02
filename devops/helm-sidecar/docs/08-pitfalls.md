# 08 · 反模式与踩坑清单

> 每条都写明"**你看到的现象**"，方便对号入座。

## 8.1 渲染相关

| # | 反模式 | 现象 | 正确做法 |
|---|---|---|---|
| R1 | `helm template` 不带 `--dry-run=server` 却期望 `lookup` 生效 | 模板里条件分支渲染成"空"，资源少了或字段为空 | 需要集群状态就加 `--dry-run=server` |
| R2 | 渲染出的 Deployment 直接当成 sidecar 用 | 集群里多出一套 SLIM Deployment + Service，和你想要的"塞进 API Pod"完全不是一回事 | 抽取 **container spec**，见 [04](04-helm-render-pipeline.md) §4.2 |
| R3 | 把 `helm template` 的完整输出 patch 进业务 Deployment | 出现重复的 ServiceAccount / Role / ConfigMap，命名冲突 | 只取需要的片段 |
| R4 | 渲染产物不入库、只在 CI 内存里跑 | GitOps 工具（Argo CD/Flux）看不到期望状态，drift 无法察觉 | 产物落库或交给 Argo CD 渲染 |

## 8.2 注入相关

| # | 反模式 | 现象 | 正确做法 |
|---|---|---|---|
| I1 | 用 strategic merge patch 只写新增 container | **原有容器被删掉**，Pod 起不来 | JSON Patch `add` 到 `/containers/-`；或写全量 containers |
| I2 | 以为 Kyverno/Gatekeeper 能在准入时执行 helm | 策略写 `exec helm template` 之类的动态逻辑 → 策略校验失败或被拒 | 注入器只能注入**静态 YAML**；渲染放 CI |
| I3 | 用 Gatekeeper 做注入 | Gatekeeper 只做 validate，没有 mutate | 注入用 Kyverno / 自研 webhook |
| I4 | sidecar 没有设 resources | 节点被挤爆，Pod 随机驱逐；或无限吃 CPU | requests/limits 必设 |
| I5 | sidecar 忘了设 `readinessProbe` | 端口没起来业务连不上，且没有信号 | 配 startupProbe + readinessProbe |
| I6 | 在业务 chart 里把 sidecar 容器名写死且 chart 被多个团队共用 | 升级冲突 | 容器名统一约定（如 `slim`），配置走 values |

## 8.3 SLIM 特有

| # | 反模式 | 现象 | 正确做法 |
|---|---|---|---|
| S1 | sidecar 化后仍期望 chart 的 Service 生效 | `kubectl get endpoints` 为空；客户端连不上 | sidecar 走 `localhost`；要用 Service 就单独建只选 sidecar Pod 的 Service（见 [05](05-slim-chart-anatomy.md) §5.4） |
| S2 | 给业务 Pod 打上 `app.kubernetes.io/name=slim` 标签来"迁就" Service | 所有副本都成了 endpoint，没有 sidecar 的副本连接被拒 | 用专属标签 + 独立 Service |
| S3 | sidecar 里还留着 `peers.discovery.type=kubernetes` | SLIM 启动时尝试 watch EndpointSlice；没挂 token 就报错，有 token 就多一份无用的 RBAC | sidecar 场景去掉 peer discovery 或改 `static` |
| S4 | `node_id` 写死 | 多副本 node_id 冲突 → Controller 里节点互相顶替 | `node_id: ${env:SLIM_NODE_ID}` |
| S5 | 生产用 `tls.insecure: true` | 中间人可窃听/篡改 SLIM 消息 | SPIRE + mTLS，或至少 shared_secret 鉴权 |
| S6 | 业务侧把 SLIM 当强依赖 | SLIM 抖动 → 业务全挂 | 设计降级（丢消息/本地缓冲/快速失败），并单独告警 |
| S7 | sidecar 没做重试连接 | 冷启动时首批消息丢失 | SDK 指数退避重连 |

## 8.4 "把 helm 塞进 sidecar" 专属反模式

| # | 反模式 | 现象 | 正确做法 |
|---|---|---|---|
| H1 | sidecar 里跑 `helm install` | `another operation (in progress)` / `cannot re-use a name that is still in use` | 别在业务 Pod 里装 chart；用 Flux/Argo CD |
| H2 | 为此给 Pod 授 `create deployments` 权限 | 安全审计不通过；一旦 Pod 被攻破 = 集群沦陷 | sidecar 零 API 权限 |
| H3 | 以为 helm install 的资源会随 Pod 消失而清理 | Pod 删了，Deployment/Service 还在，孤儿资源堆积 | 有 ownerReference 的才有；helm release 在集群 Secret 里，Pod 挂了不会自动 uninstall |
| H4 | 运行期从公网拉 chart | Pod 启动依赖外网；拉不到就起不来；供应链风险 | chart 烤进镜像 / 构建期固定版本 / 内部 chart 仓库 |
| H5 | 多副本各自 `helm install` 不同 release 名 | 集群里出现 N 套重复资源 | 要么单副本 Job，要么交给 GitOps |

## 8.5 通用运维坑

| # | 现象 | 根因 | 处理 |
|---|---|---|---|
| C1 | 滚动更新时偶发"业务连不上 SLIM" | 新 Pod 里 sidecar 还没就绪，业务已接流量 | readinessProbe + 业务侧重连；或 native sidecar 保证先启动 |
| C2 | `kubectl logs` 看不到 slim 日志 | 日志采集只抓 main 容器 | 采集器配置按容器抓；或 `kubectl logs -c slim` |
| C3 | Pod 频繁重建 | sidecar OOM / liveness 探针太严 | 调大 memory limit、`initialDelaySeconds`；加 startupProbe |
| C4 | 升级 SLIM 版本后业务炸了 | sidecar 镜像跟着业务 chart 走，版本耦合 | 固定版本 + 灰度；或改回独立 Deployment 形态解耦 |
| C5 | 节点资源紧张，Pod 一直 Pending | sidecar 的 requests 叠加过高 | 调低 sidecar requests；或减少副本 |

