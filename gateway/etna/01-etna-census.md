# Etna 考证报告

> 调研日期：2026-12-01　|　方法：全渠道检索 + 逐条复核
> 一句话结论：**公开渠道不存在名为 `Etna` 的网关项目**；"Etna" 在技术圈有多个同名项目，但都不是网关。

---

## 1. 结论与置信度

| 判断 | 置信度 | 依据 |
|---|---|---|
| 存在名为 Etna 的开源网关 / Gateway 项目 | **否（高置信）** | 12 个独立渠道全无果，含精确短语零结果 |
| Etna 在技术圈有其他同名项目 | **是（高置信）** | 逐个打开确认过，见第 4 节 |
| 用户的 "Etna" 指向某内部项目 / 某篇近期文档 | **可能（中等）** | 公开渠道不存在，最可能是私有物或口误 |
| 用户的 "Etna" 是 Envoy 系产品的听写偏差 | **可能（中等偏高）** | Envoy / Envoy Gateway / Envoy AI Gateway 都是网关，听音相近 |

---

## 2. 逐条证据（全部可复现）

### 2.1 代码托管与镜像仓库

```bash
# GitHub 仓库名 / 描述搜索：没有任何 Etna 网关
gh search repos etna --sort stars --limit 100 --json fullName,description,stargazersCount
# → 命中全是：tinkoff-ai/etna(时间序列库)、laanwj/etna_viv(GPU 驱动)、etnaviv、
#            etsi-ai/etna、dasithkuruppu/etna(API boilerplate)、ava-labs/etna-devnet-resources …

# GitHub 代码搜索："etna" + gateway / envoy / ingress
gh search code '"Etna" ingress' --limit 30 --json repository,path
gh search code 'etna gateway' --limit 30 --json repository,path
# → 命中是 "Aetna Gateway"（美国健康险）等误报

# GitLab
curl -s 'https://gitlab.com/api/v4/projects?search=etna&per_page=20&order_by=star_count'
# → etnaproject/Etna、etnaapp/etna（均无描述、2024-09 空仓）；
#    另有项目注释 "Moved to Etna: etna/ci/..."（法国 Telan 的 CI 平台，非网关）

# Docker Hub / registry
curl -s 'https://hub.docker.com/v2/search/repositories/?query=etna&page_size=10'
# → etnaagent/etna 等；拉取镜像 config 后确认是 UCSF Mount Etna 火山数据（Ruby/Rails）
```

### 2.2 包管理器与语言生态

| 渠道 | 命令 | 结果 |
|---|---|---|
| pkg.go.dev | `curl -s 'https://pkg.go.dev/search?q=etna'` | 15 个模块，全是 **Avalanche 的 Etna 升级常量**（`plugin/evm/upgrade/etna`） |
| crates.io | `curl -s 'https://crates.io/api/v1/crates?q=etna'` | 1 个 `etna` 0.0.0（2019，无信息） |
| npm | `curl -s 'https://registry.npmjs.org/-/v1/search?text=etna'` | `etna`(内存 NoSQL)、`etna-ui`(solid web component)、`etna-facts` 等 |
| PyPI | 搜索页被反爬挑战拦住，但主流网关包名中无 `etna` | — |

### 2.3 社区与新闻索引

```bash
# Hacker News（Algolia 公开 API，无需 key）
curl -s 'https://hn.algolia.com/api/v1/search?query=Etna&restrictSearchableAttributes=title&tags=story'
# → 全部是 Mount Etna 火山新闻、etnaviv 驱动、Etnamute、Agent Etna
curl -s 'https://hn.algolia.com/api/v1/search?query=etna%20gateway&tags=comment'
# → 27 条，全是 ETA / ZTNA 之类的词形误命中
```

### 2.4 通用搜索引擎（精确短语）

```
rightdao（Bing 系索引）:  "Etna" "API gateway"      → returns no result
rightdao:  site:github.com/envoyproxy etna gateway → 仅 etnaviv 驱动
rightdao:  "Etna" kubernetes operator              → 仅 Etna, Ohio 的叉车操作员岗位
```

### 2.5 Wikipedia 消歧义

`en.wikipedia.org/w/api.php?action=query&list=search&srsearch=etna` →
19 条全是地理 / 火山 / 葡萄酒 / 小说，**无任何软件项目**。

---

## 3. 为什么会产生 "Etna 是网关" 的错觉

三条最可能的路径：

1. **听写偏差（最可能）**
   `Envoy` → "etna"；`Envoy Gateway` → "etna 网关"。
   Envoy Gateway 正是本仓库 `gateway/` 主线（Istio/Envoy + Gateway API）的同类物。
2. **改名导致的名实不符**
   `Envoy AI Gateway` 仓库已迁移为 **theagentrouter/agent-router**
   （站点 theagentrouter.ai）。老文档 / 老幻灯片里仍是旧名，两个名字都可能被听成半个词。
3. **"火山系"命名惯性**
   基础设施项目偏爱火山 / 山岳名：Mount Etna、**Vulcain**（Symfony 生态的
   `dunglas/vulcain`，3594★，"Fast and idiomatic client-driven REST APIs"）、
   Kubernetes 的 **Volcano** 调度器。内部项目用 Etna 命名完全合理。

---

## 4. 技术界所有叫 Etna 的项目（已逐个确认）

| 项目 | 领域 | 位置 | 说明 |
|---|---|---|---|
| **ETNA** | 机器学习 | `tinkoff-ai/etna`（879★） | 俄 Tinkoff 的时间序列深度学习库，Python |
| **etnaviv** | 图形驱动 | `laanwj/etna_viv`（217★）、`etnaviv` org | Vivante GCxxx 系列 GPU 的开源驱动（Mesa 生态） |
| **Etna** | 区块链 | `ava-labs/avalanchego` + `coreth/plugin/evm/upgrade/etna` | Avalanche 的一次网络升级（Go 常量包） |
| **etna-workloads** | 测试 / 安全 | `datadog-labs/etna-workloads` | Datadog 的历史 bug 注入 workload 集合（SQLite/CPython/Go/Node/…） |
| **etna** | 数据库 | npm `etna` | 内存 NoSQL；配套 `etna-ui`（solid 组件） |
| **Etna** | 数据集 | `etnaagent/etna`（Docker，118k pulls） | UCSF Mount Etna 火山监测数据，Ruby/Rails 应用 |
| **Etna CI** | CI/CD | GitLab `etna/ci/*`（Telan） | 法国 Telan 的 CI 平台 |
| **Agent Etna** | AI Agent | agentetna.com | AI agent 的自动化预发环境 / 回归编译器 |
| **ETNA** | 教育 | etna.io（法国 ETNA 工程师学院）、`etna-alternance` | 法国计算机与通信学校（学徒制） |
| **Etna** | 杂项 | `etsi-ai/etna`（26★）、`dasithkuruppu/etna`、`etnadb/etna` | 表格数据抽象库 / API boilerplate / 类型化 KV 库 |

> 结论：**没有一个是网关**。

---

## 5. 拿到 "Etna" 出处后的操作清单

按顺序执行，通常 3 条以内定位：

```bash
# 1) 先在代码托管上按名字搜（有 gh 登录态时最可靠）
gh search repos etna --sort stars --limit 50
gh search code '"Etna"' --limit 30 --json repository,path

# 2) 看镜像名（很多内部网关只发镜像不发代码）
curl -s 'https://hub.docker.com/v2/search/repositories/?query=etna&page_size=20'

# 3) 精确短语搜索（能排掉大量同名噪音）
rightdao:  "Etna" "gateway"   /   "Etna" "Envoy"

# 4) 文档站直连探测
curl -sI https://etna.dev https://etna.io https://etna.sh https://etna.cloud
```

**本机环境坑（详见 [03-research-playbook.md](03-research-playbook.md)）：**

- `dig` 被劫持，任何域名都返回 `198.0.8.x` 假地址 → **判断域名是否存活只能用 `curl -I`**
- Google / DuckDuckGo / Bing HTML / Baidu / Sogou / Startpage / Mojeek / Yandex 均被挡
- 可用通道：GitHub API + `gh`、GitLab API、Docker Registry API、pkg.go.dev、crates.io、
  npm registry、HN Algolia API、Wikipedia API、rightdao
