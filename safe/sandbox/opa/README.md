# OPA 策略 Bundle（受限运维操作沙箱）

> 这是 [../docs/07-restricted-ops-sandbox.md](../docs/07-restricted-ops-sandbox.md) §5「命令白名单的工程实现」
> 中 **P2 操作准入** 控制面的**可运行实现**：一份可直接打包成 OPA bundle 的 Rego 策略，
> 配套单元测试、示例输入和构建脚本。
>
> 定位：**准入判定**，不是隔离本身。策略负责回答「这个动作该不该做」，
> 真正的边界仍然由文件系统视图、namespace、seccomp、网络策略和凭证代理提供。
> 策略被绕过 ≠ 沙箱失效；策略漏了 = 沙箱放行，二者职责不同。

---

## 1. 快速开始

```bash
# 需要 OPA 1.x（Rego v1）
OPA=/path/to/opa bash scripts/build.sh
```

脚本会依次完成：

1. 组装 bundle 目录（`policy/` + `tests/` + `data.json` + `.manifest`）；
2. `opa check --bundle` —— 编译检查；
3. `opa test --bundle` —— 跑单元测试（21 条用例）；
4. 对 `examples/` 下每个输入跑一次 `opa eval`，打印决策结果；
5. 产出 `dist/sandbox-policy-bundle.tar.gz`。

单条评估：

```bash
opa eval --bundle dist/sandbox-policy-bundle.tar.gz \
  --input examples/02-denied-kubectl-exec.json \
  --format pretty 'data.sandbox.action.decision'
```

---

## 2. 目录结构

```
opa/
├── README.md
├── scripts/
│   └── build.sh                       # 构建 + 检查 + 测试 + 评估
├── bundle/
│   ├── data/sandbox/config.json       # 策略即数据：白名单、命名空间、出网、审批
│   ├── policy/sandbox/
│   │   ├── action.rego                # 决策入口（主入口）
│   │   ├── common/
│   │   │   ├── normalize.rego         # argv 解析：动词、位置参数、flag、资源、命名空间
│   │   │   ├── safety.rego            # 通用护栏：禁用二进制、shell 元字符、绝对路径
│   │   │   └── guard.rego             # 公共校验：flag 白/黑名单、命名空间、审批上下文
│   │   └── tools/
│   │       ├── kubectl.rego           # 工具级策略（动词/资源/命名空间）
│   │       ├── helm.rego
│   │       ├── gcloud.rego
│   │       ├── git.rego
│   │       ├── curl.rego
│   │       └── terraform.rego
│   └── tests/action_test.rego         # 单元测试
├── examples/                          # 示例输入（5 个：允许/拒绝/需审批各若干）
└── dist/                              # 构建产物（gitignore）
```

**分层职责**：

| 层 | 回答的问题 | 变更频率 |
|:---|:---|:---|
| `common/normalize` | 这个 argv 到底是什么动作？ | 低 |
| `common/safety` | 这个动作本身危险吗？（解释器、shell 元字符…） | 低 |
| `common/guard` | flag / 命名空间 / 审批上下文是否合规？ | 中 |
| `tools/*` | 这个**工具**允许做什么动词、什么资源？ | 高 |
| `action` | 汇总所有拒绝理由，产出最终决策 | 低 |

---

## 3. 输入契约

策略只接受结构化输入，**不做 shell 解析**——调用方必须传 execve 风格的 argv 数组。

```json
{
  "action": {
    "tool": "kubectl",
    "argv": ["/usr/bin/kubectl", "get", "pods", "-n", "example-namespace"]
  },
  "principal": {
    "id": "user@example.com",
    "groups": ["appteam"],
    "mfa": true,
    "namespaces": ["example-namespace", "example-app"]
  },
  "context": {
    "approval_ticket": "TICKET-1234",
    "approved_by_group": "appteam"
  }
}
```

| 字段 | 必填 | 说明 |
|:---|:---|:---|
| `action.argv` | 是 | **execve 风格**的完整参数数组，`argv[0]` 必须是绝对路径 |
| `action.tool` | 否 | 声明的工具名；与 `argv[0]` 不一致会被拒绝 |
| `principal.id` | 是 | 审计归属，禁止共享账号 |
| `principal.namespaces` | 否 | 与策略允许的命名空间**取交集**；不填则退化为策略集合 |
| `principal.mfa` | 否 | 写操作要求为 true |
| `context.approval_ticket` | 否 | 审批票据号，写操作必需 |
| `context.approved_by_group` | 否 | 审批人所属组，必须在 `approver_groups` 内 |

> **不要**把用户输入拼成字符串再传进来。字符串拼接意味着重新引入
> 分词、引用、变量展开这一整类歧义——沙箱里没有 shell，策略也不该有。

---

## 4. 输出契约

`data.sandbox.action.decision` 的结构：

| 字段 | 说明 |
|:---|:---|
| `allow` | 最终结论（true / false） |
| `deny_reasons` | 全部拒绝理由（排序后的数组），**不是第一条** |
| `requires_approval` | 该动作是否需要人工审批 |
| `approval_present` | 审批上下文是否有效 |
| `approval_missing` | 需要审批但缺审批 |
| `tool` / `verb` / `resources` / `namespace` / `flags` | 规范化后的动作要素 |
| `normalized` | 解析细节（argv、位置参数、flag 取值），便于排障 |
| `policy_version` | 策略版本（来自 config.json），用于审计对齐 |

**默认拒绝**：任何未在白名单内的情况都会产生一条 `deny_reasons`，`allow` 为 false。

---

## 5. 配置即数据

`bundle/data/sandbox/config.json` 是**策略的业务配置**，与代码分离：

| 配置段 | 作用 |
|:---|:---|
| `allowed_namespaces` / `allowed_projects` | 目标范围 |
| `egress.allowed_schemes/hosts/methods` | 出网白名单（`https`、主机、方法） |
| `approval.approver_groups` | 哪些组可以批 |
| `approval.required_for_verbs` | 哪些动词必须走审批 |
| `tools.<tool>.read_verbs/write_verbs/denied_verbs` | 动词三分类：读、写、禁止 |
| `tools.<tool>.read_resources/write_resources` | 资源类型白名单 |
| `tools.<tool>.allowed_flags/denied_flags/value_flags` | flag 白名单、黑名单、带值 flag |
| `tools.<tool>.bin` | 该工具在沙箱内的绝对路径 |

好处：调白名单不需要改 Rego，配置可以走独立的评审与灰度流程
（对应 [../docs/08-roles-and-decisions.md](../docs/08-roles-and-decisions.md) 第 9 节的策略变更评审规则）。

---

## 6. 扩展指南

### 6.1 加一个新工具

1. 在 `config.json` 的 `tools` 下加一段（`bin` / 动词 / 资源 / flag）。
2. 新建 `bundle/policy/sandbox/tools/<name>.rego`，参照 `kubectl.rego`：
   `applies` 判定、`deny_reasons` 收集、`require_approval`、`allow`。
3. 在 `common/normalize.rego` 的 `tool_map` 里登记工具名。
4. 在 `action.rego` 的 `tool_policies` 列表里加入新策略。
5. 在 `bundle/tests/action_test.rego` 补用例（至少：允许 1 条、拒绝 2 条）。
6. 在 `examples/` 补一个示例输入。

### 6.2 加一条护栏

- **通用护栏**（对所有工具生效）→ 加到 `common/safety.rego`，例如新的禁用二进制。
- **工具级护栏**（只对某工具生效）→ 加到对应 `tools/<name>.rego`。
- **配置项** → 加到 `config.json`，并在 `config.json` 里写清楚取值含义。

### 6.3 加一个新动词

`config.json` 里把动词加进 `read_verbs` 或 `write_verbs`；
若它会改状态，记得同步加进 `approval.required_for_verbs`。

---

## 7. 集成方式

| 场景 | 做法 |
|:---|:---|
| 独立策略服务 | `opa run --server --bundle dist/sandbox-policy-bundle.tar.gz`，沙箱在 execve 前 POST `/v1/data/sandbox/action/decision` |
| K8s 准入 | 包装成 Gatekeeper `ConstraintTemplate`，在 `violations` 里取 `deny_reasons` |
| CI 门禁 | 在流水线里跑 `opa eval`，返回码非 0 即阻断 |
| 本地调试 | `opa eval --bundle ... --input examples/xx.json 'data.sandbox.action.decision'` |

**调用方必须做的事**：把拒绝理由原样呈现给用户，并在审计日志里记录
`decision` 全文 + `principal.id` + 时间戳。策略没有日志就没有审计。

---

## 8. 已知边界

1. **参数解析只覆盖常见形态**。`--flag value` 与 `--flag=value` 都支持，
   但依赖工具自身语法的复杂解析（如 `kubectl --context x -- get pods`）仍可能被误判。
   对高危工具建议再加一层「工具自身的 dry-run 校验」。
2. **argv[0] 是路径，不是身份**。策略判断的是路径字符串，
   真正的「这个二进制是什么」要靠沙箱的文件系统视图保证（rootfs 里只放白名单二进制）。
3. **策略不是隔离**。它拦的是「不该做的动作」，拦不住内核级逃逸。
   两者都要做，见 [../docs/02-isolation-technologies.md](../docs/02-isolation-technologies.md)。
4. **默认值必须安全**。配置里漏写一个动词，等于该动词被禁止（默认拒绝）；
   配置里漏写一个 flag 白名单，等于该 flag 被禁止——这是有意的保守方向，
   误拦的成本由 [../docs/08-roles-and-decisions.md](../docs/08-roles-and-decisions.md) 第 5 节的档位设计来消化。
5. **审批票据目前只校验「存在 + 组匹配」**，未校验时效与动作一致性，
   这两项在真实系统里应由票据系统保证（见 08 文档第 7 节）。

---

## 9. 测试与 CI

```bash
OPA=/path/to/opa bash scripts/build.sh   # 编译 + 测试 + 评估
```

CI 建议把这一步设为**必过项**：策略变更如果没有伴随用例，等于没写。
新增用例放在 `bundle/tests/action_test.rego`，用 `with input as {...}` 构造输入。

## 参考

- OPA 文档 — <https://www.openpolicyagent.org/docs/latest/>
- Rego v1 语法 — <https://www.openpolicyagent.org/docs/latest/policy-language/>
- OPA bundles — <https://www.openpolicyagent.org/docs/latest/bundles/>
- Gatekeeper — <https://open-policy-agent.github.io/gatekeeper/>
