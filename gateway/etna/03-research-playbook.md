# 考证方法论：10 分钟确认一个陌生网关项目

> 来自 2026-12-01 "Etna" 考证的实战复盘。
> 目标：拿到一个陌生的技术名词（只有名字 + 一句模糊描述），
> 判定它**是否存在**、**是什么**、**是不是我以为的那个**。

---

## 1. 五步法

| 步骤 | 动作 | 目标 | 典型耗时 |
|---|---|---|---|
| 1 | **本地库先搜** | 排除"知识库里早就记过" | 5 秒 |
| 2 | **代码托管精确搜** | 确认是否开源项目、拿到真实仓库名 | 30 秒 |
| 3 | **包生态横查** | Go/Python/npm/crates/Rust/镜像，找出真实身份 | 60 秒 |
| 4 | **社区 / 新闻索引** | 看是否被讨论过（HN Algolia、Wikipedia） | 30 秒 |
| 5 | **精确短语搜索** | 排掉同名噪音，锁定是否为同一物 | 60 秒 |

**顺序很关键：先窄后宽。** 本地 → 精确短语 → 包生态 → 泛搜索。
反过来做（先泛搜）会被同名噪音淹没——本次 `etna` 一词在泛搜索里 90% 的结果是火山。

---

## 2. Step 1：本地库（最容易被跳过，却最省事）

```bash
cd /Users/lex/git/knowledge

# ⚠️ 陷阱：用 "etna" 子串搜会命中 "datasetName"（datas + etNa + me）
git ls-files -z | xargs -0 grep -rinw --include='*.md' etna      # 词边界才对
git ls-files -z | xargs -0 grep -rin --include='*.md' -E '\bEtna\b'

# 同义 / 近形词一起搜，别只搜原词
git ls-files -z | xargs -0 grep -rin --include='*.md' -iE '\b(etna|etn|ztna)\b'
```

**踩坑记录**：本次 `grep -iE 'etna'` 命中了 BigQuery 文档里的 `datasetName`，
输出被上万行 HTML 淹没 —— 一定要加 `-w` 或 `\b`。

---

## 3. Step 2：代码托管

```bash
# gh CLI（已登录时最省事，可直接拿 description/stars/license）
gh search repos etna --sort stars --limit 100 --json fullName,description,stargazersCount,updatedAt
gh repo view <owner>/<repo> --json nameWithOwner,description,stargazerCount,homepageUrl,licenseInfo

# 代码搜索：找"名字出现在真实工程里"的地方
gh search code '"Etna" ingress' --limit 30 --json repository,path
gh search code 'etna' --filename 'values.yaml' --limit 30 --json repository,path

# 重定向（旧名 → 新名，是"名字对不上"的常见解释）
curl -s -o /dev/null -w '%{http_code} %{url_effective}\n' -L https://github.com/envoyproxy/ai-gateway
# → 200 https://github.com/theagentrouter/agent-router
```

**技巧**：`gh search code` 支持 `--repo` / `--owner` / `--filename`，
把检索限制在候选组织（如 `--owner envoyproxy`）里，可快速验证"这个名字是否出现在该生态"。

---

## 4. Step 3：包生态 + 镜像（识别"只发镜像不发码"的项目）

```bash
curl -s 'https://pkg.go.dev/search?q=etna'      | head -c 2000
curl -s 'https://crates.io/api/v1/crates?q=etna' | head -c 1000
curl -s 'https://registry.npmjs.org/-/v1/search?text=etna&size=10'
curl -s 'https://hub.docker.com/v2/search/repositories/?query=etna&page_size=10'

# 直接看镜像里是什么（config: Env / Cmd / Labels / history）
TOKEN=$(curl -s "https://auth.docker.io/token?service=registry.docker.io&scope=repository:NS/REPO:pull" | jq -r .token)
MAN=$(curl -s -H "Authorization: Bearer $TOKEN" -H "Accept: application/vnd.oci.image.index.v1+json"       https://registry-1.docker.io/v2/NS/REPO/manifests/TAG)
DIG=$(echo "$MAN" | jq -r '.manifests[]|select(.platform.architecture=="amd64").digest')
CFG=$(curl -sL -H "Authorization: Bearer $TOKEN" https://registry-1.docker.io/v2/NS/REPO/blobs/$DIG | jq -r .config.digest)
curl -sL -H "Authorization: Bearer $TOKEN" https://registry-1.docker.io/v2/NS/REPO/blobs/$CFG   | jq -r '.config.Env, .config.Cmd, .config.Labels, (.history[]?.created_by)'
```

本次用这招确认了 `etnaagent/etna` 其实是 **UCSF 火山数据应用**
（PATH 里全是 `/etna`、Ruby 3.4、label `edu.ucsf.mountetna.version`），与网关无关。

---

## 5. Step 4/5：社区索引与精确短语

```bash
# Hacker News（Algolia 公开 API，无需 key）
curl -s 'https://hn.algolia.com/api/v1/search?query=Etna&restrictSearchableAttributes=title&tags=story&hitsPerPage=50'
curl -s 'https://hn.algolia.com/api/v1/search?query=etna%20gateway&tags=comment&hitsPerPage=30'

# Wikipedia 消歧义
curl -s 'https://en.wikipedia.org/w/api.php?action=query&list=search&srsearch=etna&format=json&srlimit=20'

# 精确短语（rightdao = Bing 系索引，支持 site: 与引号短语）
curl -s 'https://rightdao.com/search?q=%22Etna%22+%22API+gateway%22'   # → returns no result
```

**"精确短语零结果"是最强的否定证据**：泛搜索会给你一堆同名噪音，
而 `"Etna" "API gateway"` 这种组合直接归零，说明该组合在公开索引里不存在。

---

## 6. 本机（Pi sandbox）检索通道可用性矩阵

| 通道 | 状态 | 备注 |
|---|---|---|
| GitHub API / `gh` CLI | ✅ 可用 | 已登录（aibangjuxin），含 code search |
| GitLab API | ✅ 可用 | projects 搜索可用 |
| Docker Hub + Registry API | ✅ 可用 | 可拉 config blob 读 labels/history |
| pkg.go.dev / crates.io / npm registry | ✅ 可用 | 包元数据与搜索 |
| Hacker News Algolia API | ✅ 可用 | 无需 key |
| Wikipedia API | ✅ 可用 | 消歧义首选 |
| rightdao（Bing 系） | ✅ 可用 | 支持 `site:`、精确短语；比 Bing HTML 稳 |
| **`dig` / DNS 解析** | ❌ **被劫持** | 任何域名都返回 `198.0.8.x` 假地址 → 判断域名存活只能用 `curl -I` |
| Google | ❌ | 跳转 / JS 校验 |
| Bing HTML | ⚠️ 可访问但**地理偏日文**，与英文查询不符 | 改用 rightdao |
| DuckDuckGo (html / lite) | ❌ | captcha |
| Baidu / Sogou / Yandex / Startpage / Mojeek | ❌ | 验证码 / JS 校验 / 403 |
| SearXNG 公共实例 | ❌ | 连接超时 |
| PyPI 搜索页 | ❌ | 反爬挑战页 |
| Reddit JSON API | ❌ | 被挡 |
| Wayback CDX | ⚠️ | 常返回空，仅作补充 |

---

## 7. 沉淀：把"查不到"也写成资产

查不到结论时，至少留下三样东西：

1. **否定结论 + 置信度**（"公开渠道不存在，置信度高，12 渠道全无果"）
2. **可复现的证据清单**（上面的命令，别人能一键复跑）
3. **同名项全景表**（本次：ETNA 时间序列库 / etnaviv / Avalanche Etna /
   Datadog etna-workloads / npm etna / UCSF Etna / ETNA 学校 / Agent Etna …）
   —— 下次有人再问"Etna 是什么"，直接读表，不必重跑全网检索

另：本次顺手记下一个通用规律 —— **基础设施项目偏爱火山 / 山岳命名**
（Etna、Vulcain、Volcano、Vespa），所以遇到火山系名字，
先默认它是"某个组的私有项目"，而不是公共知名项目。
