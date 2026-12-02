# 08 —— 路径 F：渲染产物回写 Git（"提交者模式"）

> **定位**：渲染仍然由别的路径执行（A / B / C 都可以），但**产物回写进版本库**，
> 让"渲染结果"变成可评审、可回滚、可 diff 的代码。
> 这是**审计友好度最高**的一种产物投递方式。

---

## 1. 流程

```
 触发（Git push / 审批流 / 定时）
        │
        ▼
 渲染器（路径 A/B/C）
        │
        ▼
 产物 diff 对比现有 renders/*.yaml
        │
        ├── 有变化 ──► 提交 PR / 直接 commit 到专用分支
        │                （GitHub App / Cloud Build VCS 连接 / git push 凭据）
        │                      │
        │                      ▼
        │              人工评审 → 合并
        │                      │
        │                      ▼
        │              GitOps 控制器读到新产物 → apply 到集群
        │
        └── 无变化 ──► 结束（幂等）
```

**这条路径的独特价值**：它把"渲染"从**部署链路**里拆出来，变成
**"生成一份可评审的变更"**。人类看到的是一份 YAML diff，而不是一个自动发生的集群变更。

---

## 2. 产物目录约定

```
renders/
  appteam/
    slim/
      chart.yaml              # 记录 chart 来源与版本（可复现的关键）
      values.yaml             # 本次渲染用的 values（已脱敏）
      rendered.yaml           # 渲染产物（多文档）
      rendered.sha256         # 产物摘要
      meta.json               # 渲染器版本、Helm 版本、渲染时间、触发来源
```

`meta.json` 示例：

```json
{
  "chart": { "repository": "oci://ghcr.io/agntcy/slim/helm/slim", "name": "slim", "version": "v2.9.2" },
  "valuesSha256": "9f2c...",
  "renderedSha256": "1a7e...",
  "renderer": "helm-renderer:1.0.0",
  "helmVersion": "v4.3.1",
  "renderedAt": "2026-12-02T17:13:22Z",
  "trigger": { "type": "cloud-build", "buildId": "b-1a2b3c" }
}
```

---

## 3. 三种回写方式

| 方式 | 做法 | 优点 | 缺点 |
|:---|:---|:---|:---|
| **① PR 回写** | 渲染器用 GitHub App 权限创建分支 + 开 PR | 有人工评审门禁；符合"人审后生效" | 需要 GitHub App + 权限配置；PR 机器人账号要小心权限边界 |
| **② 直推专用分支** | `git push` 到 `renders/auto` 分支 | 简单；分支保护只保护 main | 绕过评审（但产物分支不直接被控制器消费，仍需人工提升） |
| **③ Cloud Build 内置 VCS 连接** | build 里用 `gcloud builds submit` + VCS 连接写文件并提 PR | 不需要自建 git 凭据管理 | 依赖 Cloud Build 的仓库连接能力 |

**最稳的组合**：**② 直推 `renders/auto` 分支 + 人工/机器人提 PR 到 `main`**。
渲染器只需要"推分支"的权限，**不能直推 main**。

---

## 4. Cloud Build 实现回写（示例步骤）

```yaml
steps:
  - id: render
    name: alpine/helm:4.3.1
    entrypoint: /bin/sh
    args:
      - |
        set -euo pipefail
        helm pull oci://ghcr.io/agntcy/slim/helm/slim --version "${_CHART_VERSION}" -d /tmp/chart
        helm template slim /tmp/chart/slim-${_CHART_VERSION}.tgz \
          -n "${_NAMESPACE}" --values /workspace/values/prod.yaml \
          --output-dir /out
        cat /out/slim/templates/*.yaml > /workspace/rendered.yaml
        sha256sum /workspace/rendered.yaml | cut -d' ' -f1 > /workspace/rendered.sha256

  - id: diff
    name: gcr.io/cloud-builders/gcloud
    entrypoint: bash
    args:
      - |
        set -euo pipefail
        if cmp -s /workspace/rendered.yaml /workspace/existing/rendered.yaml; then
          echo "NO_CHANGE"; exit 0
        fi
        echo "CHANGED"

  - id: commit
    name: gcr.io/cloud-builders/git
    entrypoint: bash
    args:
      - |
        set -euo pipefail
        git config user.name  "cloud-build-renderer"
        git config user.email "cloud-build-renderer@example-project.iam.gserviceaccount.com"
        git checkout -b "renders/auto/${SHORT_SHA}" || git checkout "renders/auto/${SHORT_SHA}"
        cp /workspace/rendered.yaml "renders/${_NAMESPACE}/slim/rendered.yaml"
        cp /workspace/rendered.sha256 "renders/${_NAMESPACE}/slim/rendered.sha256"
        git add renders/
        git diff --cached --quiet || git commit -m "render(slim): ${SHORT_SHA}"
        git push origin "renders/auto/${SHORT_SHA}"
```

> 上面只是骨架。生产上还要处理：**并发 push 冲突**、**分支保护**、
> **凭据管理**（用 GitHub App 或 Cloud Build 的仓库连接，而不是长期 PAT）、
> **幂等**（同一 commit 重跑不产生新提交）。

---

## 5. 优缺点

| 优点 | 缺点 |
|:---|:---|
| 审计链路最完整：谁在何时渲染了什么，一目了然 | 多一跳延迟；产物进版本库后**会变成"陈旧真相"**——集群实际状态可能已被手改 |
| 天然支持人工评审门禁 | 需要额外的 Git 写权限管理 |
| 可 diff：改了什么一眼可见 | 产物大时仓库膨胀（用 gzip / 分环境目录 / 定期归档） |
| 可回滚：revert 一次提交即可回到上一份渲染 | 回滚的是"渲染产物"，不是集群状态——仍需控制器 reconcile |
| 与 GitOps 控制器天然衔接（控制器直接读仓库里的产物） | 需要处理"集群被手改"与"仓库产物"的漂移（控制器 reconcile 会覆盖手改） |

---

## 6. "陈旧真相"问题（必须处理）

产物进 Git 后，它描述的是**渲染那一刻**的状态。之后：

- 集群里的对象可能被手改 → 控制器 reconcile 会覆盖手改 → Git 里的产物又"对上了"。
- 但如果控制器不 reconcile（比如用的是 [A Job](03-in-cluster-render-job.md) 手动 apply），
  Git 里的产物会**永久停留在渲染时刻**，与集群实际状态脱节。

**处理办法（三选一）**：

| 办法 | 做法 |
|:---|:---|
| **让控制器持续收敛** | 用 [D](06-gitops-render-controllers.md)，仓库产物即期望态，永远不会陈旧 |
| **定期重渲染** | CronJob / 定时 Cloud Build 定期重渲染并回写，产物保持新鲜 |
| **声明产物时效** | `meta.json` 里写 `renderedAt`，并在 CI 里检查"产物是否超过 N 天未更新"，超期告警 |

---

## 7. 什么情况下选它

- ✅ 企业要求"**任何生产变更都要有可评审的 diff**"。
- ✅ 渲染结果需要**跨团队共享**（一份产物，多个消费者）。
- ✅ 需要保留历史版本以便**回滚与对比**。
- ❌ 只是要一份当前配置下的 YAML → [B](04-render-service-api.md) 直接拿，不入库。

---

## 8. 坑

| 现象 | 原因 | 处理 |
|:---|:---|:---|
| 并发 push 被拒 | 两个 build 同时推同名分支 | 分支名带 commit SHA；或加锁（Cloud Build 队列 / 幂等标记） |
| 提交里混入凭据 | values 含明文密钥 | 渲染前脱敏；产物只存引用 |
| 仓库体积暴涨 | 每次渲染都提交大 YAML | gzip、只保留最近 N 个版本、环境分目录、定期归档到 GCS |
| 产物与集群不一致 | 集群被手改 / 控制器未 reconcile | 见 §6；CI 里加"漂移检测"（`kubectl diff`） |
| PAT 泄漏 | 长期个人令牌存在构建配置里 | 用 GitHub App / Cloud Build 仓库连接；令牌短期化 + 最小 scope |
| 回滚了 Git 但集群没变 | 只 revert 了产物，没触发 reconcile | 触发控制器 sync；或确认控制器 watch 生效 |
