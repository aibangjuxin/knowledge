# 04 · GCP 与 Kubernetes 实操方案（VS Code Agent 视角）

> 读者：需要在 VS Code 里让 Agent 安全地访问 GCP Project 与 GKE 集群的人。
> 前提：Agent 跑在**你的机器**上（本地会话），凭据由你本机的 gcloud / kubectl 持有，**不由模型传递**。

---

## 1. 核心设计原则

1. **凭据不出磁盘**。Agent 只调用 `gcloud` / `kubectl` 这类 CLI，
   认证由 CLI 自己做（读 `~/.config/gcloud/`、`~/.kube/config`）。
   **永远不要**把 token、service account JSON、kubeconfig 内容贴进聊天或写进 skill。
2. **默认只读**。所有“查看类”命令可自动放行；所有“变更类”命令必须人工审批。
3. **上下文显式**。每次操作前先自检当前 project / account / context，避免“打错项目”。
4. **可审计**。所有终端命令留痕（聊天记录 + 可选 hook 日志）。

---

## 2. 三层方案总览

| 层 | 方案 | 成熟度 | 适合 | 风险 |
| --- | --- | --- | --- | --- |
| **L1（首选）** | 终端工具 + GCP/GKE skill | ✅ 立刻可用 | 绝大多数运维场景 | 低（受审批与沙箱约束） |
| **L2** | MCP server（kubernetes / gcp） | ⚠️ 第三方，需评审 | 需要结构化参数、批量资源查询 | 中（第三方代码 + 凭据可达性） |
| **L3** | VS Code 原生配置（审批规则、沙箱、BYOK 模型） | ✅ 配套使用 | 所有层的“安全带” | 低 |

> **推荐组合**：L1 为主，L3 做安全带，L2 仅在确实需要时引入。

---

## 3. L1：终端工具 + Skill（主路径）

### 3.1 Agent 如何执行命令

- Copilot harness 的默认 **shell 工具**在本机执行命令（不是集成终端）。
  命令在**会话所在机器**上跑；本地会话 = 你的电脑。
- 每次命令调用都会出现在对话里，可展开查看输入与输出 —— 这是审计入口。
- 是否弹审批由**权限级别 + 终端审批规则 + 已保存批准**共同决定（见 L3）。

### 3.2 认证链路（Agent 需要“已登录”，但不需要“拿到 token”）

| 目标 | 命令 | 凭据落点 |
| --- | --- | --- |
| 用户 OAuth 登录（人） | `gcloud auth login` | `~/.config/gcloud/credentials.db` |
| 应用默认凭据（给库/MCP 用） | `gcloud auth application-default login` | `~/.config/gcloud/application_default_credentials.json` |
| 服务账号模拟（CI/代理） | `gcloud auth activate-sa-account --impersonate-service-account=SA` | `~/.config/gcloud/credentials.db` |
| 集群凭据 | `gcloud container clusters get-credentials CLUSTER --region R --project P` | `~/.kube/config` |

> **核心洞察**：Agent 只要执行这些 CLI，就能使用**你已有的凭据**，
> 无需把凭据本身交给模型。这就是“让 Agent 登录 GCP 集群”的正确含义。

**一次性准备（人来做，Agent 不参与）**：

```bash
gcloud auth login
gcloud auth application-default login          # 需要 ADC 时
gcloud config set project <PROJECT_ID>
gcloud config set compute/region <REGION>
chmod 600 ~/.kube/config ~/.config/gcloud/application_default_credentials.json
```

### 3.3 项目切换（对应你原来的“skills 切换 GCP project”）

```bash
# 查看当前上下文
gcloud config list
gcloud config get-value project
gcloud auth list --filter=status:ACTIVE --format='value(account)'

# 切换（两种）
gcloud config set project <PROJECT_ID>                  # 改默认配置
gcloud config configurations activate <CONFIG_NAME>      # 切换具名配置（推荐：可随时切回）

# 单条命令临时指定，不改默认
gcloud --project <PROJECT_ID> container clusters list
```

> **强烈建议用“具名配置（configurations）”而不是反复 set project**：
> `gcloud config configurations create <NAME> --project <ID>` 之后用 `activate` 切换，
> 出问题可以立刻切回原配置，且上下文清晰可审计。

### 3.4 GKE 集群发现与登录

```bash
# 列集群
gcloud container clusters list --project <PROJECT_ID>

# 详情（含 endpoint、区域、节点、状态）
gcloud container clusters describe <CLUSTER>   --region <REGION> --project <PROJECT_ID>

# 取凭据 → 写入 kubeconfig
gcloud container clusters get-credentials <CLUSTER>   --region <REGION> --project <PROJECT_ID>

# 验证
kubectl config get-contexts
kubectl config current-context
kubectl get ns
```

其它常用登录方式：

| 场景 | 命令 |
| --- | --- |
| Private cluster（无公网 endpoint） | `gcloud container clusters get-credentials ...` + IAP 隧道：`gcloud compute start-iap-tunnel <INSTANCE> 22` |
| 跳板机 / 堡垒机 | `gcloud compute ssh <jump> --tunnel-through-iap -- -L 6443:127.0.0.1:6443` 后写 kubeconfig endpoint |
| 私有 endpoint + 自签 CA | 需把 CA 证书写入 kubeconfig 的 certificate-authority-data |

### 3.5 kubectl 只读白名单（Agent 默认可用）

```bash
kubectl version --client
kubectl config get-contexts
kubectl config current-context
kubectl get nodes
kubectl get ns
kubectl get all -n <NS>
kubectl describe pod <POD> -n <NS>
kubectl logs <POD> -n <NS> --tail=200
kubectl get events -n <NS> --sort-by=.lastTimestamp
kubectl explain deployment.spec
```

### 3.6 高危命令清单（必须人工审批，不进自动放行规则）

| 命令 | 风险 |
| --- | --- |
| `kubectl delete` | 删资源（namespace/deployment/pvc…） |
| `kubectl apply / patch / replace` | 改集群状态 |
| `kubectl edit` | 改集群状态 |
| `kubectl exec / cp` | 进 Pod、改文件、可能拿到凭据 |
| `kubectl port-forward` | 暴露内网服务 |
| `kubectl drain / cordon` | 影响调度 |
| `kubectl rollout undo/restart` | 影响线上发布 |
| `gcloud ... delete` | 删云资源 |
| `gcloud ... create/update/set` | 改云资源、IAM、密钥 |
| `gcloud iam service-accounts keys create` | 产生长期凭据（最敏感） |

### 3.7 输出格式规范（写进 skill，减少来回）

- 每次回答先给一行**上下文**：当前 account / project / region / kube-context。
- 表格化输出（kubectl 用 `-o wide`、`--show-labels` 按需）。
- 结论先行：**结论 → 证据（命令+关键输出）→ 建议动作**。
- 不确定就说不确定，并给出可自行验证的命令。


### 3.8.1 需要本机凭据时（第三方 token 等）

如果某条命令需要**本机文件里存放的凭据**（而不是 ADC / kubeconfig），
用配套的 `gcp-agent-credentials` skill + `with-agent-env.sh`：
Agent 在使用的那一刻显式加载本地文件，把值注入子进程，**值不回显到对话里**。
详见 [05 章 `4.9](05-环境变量与密钥影响评估.md)。

### 3.8 Skill 模板位置

- `templates/skills/gcp-project-switch/SKILL.md` —— 项目/账号切换与上下文自检
- `templates/skills/gke-cluster-ops/SKILL.md` —— 集群发现、取凭据、kubectl 排障

两个模板都设置了 `disable-model-invocation: true` 的建议（见模板内的说明），
**变更类 skill 一定要手动调用**。

---

## 4. L2：MCP Server（可选增强）

### 4.1 什么时候需要 MCP

| 需求 | 用 L1 够吗 | MCP 的增量价值 |
| --- | --- | --- |
| 查 pod / 事件 / 日志 | ✅ 够 | 无 |
| 批量跨集群对比 | 够但脚本啰嗦 | 结构化参数、返回 JSON |
| 让模型直接操作 BigQuery / Logging | 需要写脚本 | 现成 tool（免写脚本） |
| 需要“工具级权限”而非“命令级” | ❌ | MCP tool 可单独禁用/授权 |

> **判断准则**：能用 CLI 表达的，就别上 MCP（MCP 引入第三方代码 + 更宽的凭据可达面）。

### 4.2 Kubernetes MCP（候选，均为第三方）

| 实现 | 安装 | 特点 |
| --- | --- | --- |
| mcp-server-kubernetes（npm 4.2.5） | npx -y mcp-server-kubernetes | 直接调 kubectl，生态最常见 |
| kubernetes-mcp-server（pypi 0.2.0） | uvx kubernetes-mcp-server | 对 OpenShift 支持较好 |
| mcp-server-kubernetes（pypi 0.1.6） | uvx mcp-server-kubernetes | Python 实现 |

### 4.3 GCP MCP（候选，均为第三方）

| 实现 | 安装 | 特点 |
| --- | --- | --- |
| google-cloud-mcp（pypi 1.0.0） | uvx --from google-cloud-mcp google-cloud-mcp | BigQuery / Cloud Logging / GCS / GCE，走 ADC |
| gcp-mcp-server（npm 1.4.0） | npx -y gcp-mcp-server | “与你的 GCP 资源对话” |
| w-whiz（npm 1.0.0） | npx -y w-whiz | 基于 gcloud CLI 给 AI 实时访问 |

### 4.4 MCP 配置（放在 `~/.copilot/mcp-config.json`，全局）

```json
{
  "mcpServers": {
    "kubernetes": {
      "type": "stdio",
      "command": "npx",
      "args": ["-y", "mcp-server-kubernetes"],
      "env": { "KUBECONFIG": "${HOME}/.kube/config" },
      "tools": ["*"]
    },
    "gcp-bigquery": {
      "type": "stdio",
      "command": "uvx",
      "args": ["--from", "google-cloud-mcp", "google-cloud-mcp"],
      "env": { "GOOGLE_APPLICATION_CREDENTIALS": "${HOME}/.config/gcloud/application_default_credentials.json" },
      "tools": ["*"]
    }
  }
}
```

规则（官方）：

- 用 `{NAME}` 引用环境变量（**不要**写裸 `$NAME`）；`{NAME:-default}` 可给非密默认值。
- 变量必须存在于**运行 server 的主机环境**里；远程会话 = 远程主机/容器。
- **不要**把密钥写进配置文件；个人配置文件不是密钥库。
- `tools: ["*"]` 会放开该 server 的全部工具，建议改成白名单。
- 工作区共享用工作区根 `.mcp.json`（需开 `chat.mcp.workspaceRootConfig.enabled`）。

> ⚠️ **凭据可达性提醒**：stdio MCP server 由 Agent Host 拉起，继承宿主环境，
> 因此能读 `~/.kube/config` 与 ADC 文件。这是它方便的原因，也是它的风险点——
> 引入前应做第三方代码评审，并优先只给只读身份。

### 4.5 MCP 提供 skill（实验特性）

开启 `chat.agentHost.mcpSkills.enabled` 后，MCP server 可同时提供 skill，
模型可从 server 拉取指令（`/<server>:<skill>` 调用，需显式授权）。
对“公司统一维护 GCP 操作规范”的场景很有用：规范由服务端下发，无需本地复制。

---

## 5. L3：VS Code 原生配置（安全带）

### 5.1 终端自动放行规则（只放行只读）

User settings（注意：必须是 **User** 级，不是 Workspace）：

```json
{
  "chat.tools.terminal.autoApprove": {
    "gcloud config list": true,
    "gcloud config get-value": true,
    "gcloud auth list": true,
    "gcloud container clusters list": true,
    "gcloud container clusters describe": true,
    "kubectl version": true,
    "kubectl config": true,
    "kubectl get": true,
    "kubectl describe": true,
    "kubectl logs": true,
    "kubectl explain": true
  }
}
```

反例（**必须显式确认**，用 `false` 表示“要问但不要自动跑”）：

```json
{
  "chat.tools.terminal.autoApprove": {
    "kubectl delete": false,
    "kubectl apply": false,
    "kubectl exec": false,
    "kubectl port-forward": false,
    "/--force\\b/": { "approve": false, "matchCommandLine": true }
  }
}
```

匹配规则要点：

- 键是命令前缀，`npm run lint` 匹配 `npm run lint -- --fix`，但**不匹配** `npm run deploy`。
- 默认按子命令分别匹配；需要看整行时用 `matchCommandLine: true`。
- 显式 `ask` 规则优先于 allow 规则与已保存批准。

### 5.2 权限级别与沙箱

| 级别 | 行为 | 建议 |
| --- | --- | --- |
| Manual（默认） | 只对未被规则/已保存批准覆盖的动作询问 | **日常使用** |
| Assisted | 由一个模型判断是否需要你审 | 熟悉后可用，需给它审阅指令 |
| Allow all | 跳过常规确认 | 仅在受控沙箱 + 只读工作区使用 |

沙箱（`chat.agent.sandbox.enabled` + 会话里 “Sandboxing for terminal” 开关）：

- macOS 需 macOS 15+；Linux 需 bubblewrap/slirp4netns/util-linux。
- 沙箱**默认不限制外网**；要限制需单独配网络策略。
- 沙箱进程仍以你的账号运行，**不是虚拟机、不是账号隔离**。
- 公司若托管策略强制沙箱且环境不支持，命令会直接跑不起来 —— 需要提前确认基线。

用 `/sandbox policy` 查看当前会话的实际限制（这是给 IT 出证据的好材料）。

### 5.3 模型接入（把 opencode 里的 MiniMax 迁到 VS Code）

你现在的 `~/.config/opencode/opencode.json` 用的是 Anthropic 兼容端点
（`https://api.minimaxi.com/anthropic/v1`）。VS Code 的 **Custom Endpoint** provider
支持 **Anthropic Messages API**，可以原样迁过来：

1. 命令面板 → **Chat: Manage Language Models** → Add Models → **Custom Endpoint**。
2. 填 group name（例：MiniMax）、API key、API type = **Messages**。
3. VS Code 打开 `chatLanguageModels.json`，按下面形态补全：

```json
[
  {
    "name": "MiniMax",
    "vendor": "customendpoint",
    "apiKey": "{input:minimaxApiKey}",
    "apiType": "messages",
    "models": [
      {
        "id": "MiniMax-M3.1-Flash",
        "name": "MiniMax M3.1 Flash",
        "url": "https://api.minimaxi.com/anthropic/v1/messages",
        "toolCalling": true,
        "vision": true,
        "maxInputTokens": 1000000,
        "maxOutputTokens": 524288
      }
    ]
  }
]
```

要点：

- **toolCalling 必须为 true**，否则该模型不会出现在 Agent 的模型选择器里。
- API key 用 `{input:xxx}` 走 VS Code 的提示输入流程，不要写明文。
- Copilot harness 还需要开启 `chat.agentHost.byokModels.enabled`（1.150+）；
  旧版本用 `github.copilot.chat.customOAIModels`（已弃用）。
- BYOK 只作用于 chat 与工具类任务；行内补全、语义检索仍需 GitHub 账号。
- ⚠️ 公司策略可能禁止 BYOK 或第三方模型端点 —— 落地前确认。

---

## 6. 合规与安全基线（交给 IT/安全复核用）

| 控制项 | 配置 | 说明 |
| --- | --- | --- |
| 最小权限 | 用只读 IAM 角色 / 自定义 role | Agent 用的账号不应有 cluster-admin |
| 默认只读 | autoApprove 白名单 | 只放行 get/describe/logs |
| 变更需人批 | 权限级别 Manual + 危险命令规则 | 模型的“建议”必须由人执行或确认 |
| 凭据不出盘 | ADC + kubeconfig | 不把 token 写进 skill / 聊天 / 仓库 |
| 留痕 | 聊天记录 + hook 审计日志 | 事后可追溯 |
| 隔离 | 沙箱 / Dev Container / 远程会话 | 限制文件与网络可达面 |
| 数据边界 | 不把生产 kubeconfig 提交到仓库 | `.gitignore` 加 `.kube/` |

---

## 7. 排障速查

| 现象 | 原因 | 修复 |
| --- | --- | --- |
| `gcloud: command not found` | Agent 的 shell 环境 PATH 不含 gcloud | 用绝对路径；或在 skill 里写 `export PATH="/opt/homebrew/bin:$PATH"` |
| `gcloud auth list` 为空 | 未登录 / 凭据在别的用户下 | `gcloud auth login`（Agent 侧不代做，需人工） |
| `Unable to connect to server` | 私有集群无公网 endpoint | IAP 隧道 / 跳板机 / VPN |
| `kubectl context 指向错集群 | kubeconfig 残留旧 context | `kubectl config use-context <name>`；必要时重取凭据 |
| `You don't have permission` | 账号权限不足 | 换账号/角色；不要让 Agent 反复重试 |
| `The connection to the server was refused` | 代理/VPN 未生效 | 确认 Agent shell 里的代理环境变量（见 05 章） |
| 命令不弹审批直接跑了 | Allow all 或规则命中 | 检查权限级别与 autoApprove 规则 |
| 模型不调用 GCP skill | description 关键词不匹配 / 未启用 | 改 description；见 02 章 1.3 |

---

## 8. 本章验收标准

- [ ] Agent 能执行 `gcloud config get-value project` 并读到正确 project。
- [ ] Agent 能列出 GKE 集群并对指定集群执行 `get-credentials`，随后 `kubectl get ns` 成功。
- [ ] 变更类命令（apply/delete/exec）会弹审批；只读命令不弹。
- [ ] 聊天记录与 skill 文件中**没有任何** token / key / kubeconfig 内容。
- [ ] `/sandbox policy` 的输出可作为合规证据留存。
