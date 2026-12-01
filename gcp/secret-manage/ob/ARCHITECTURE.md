# obflow —— 架构说明

> 本文是 `app/obflow/` 这套框架的设计说明：**目录怎么分、每层负责什么、
> 为什么这么分、新增一个步骤/模块要动哪些文件**。
> 面向「接手某个模块的人」，也是分工的依据。

---

## 1. 一句话概览

`main.py` 是入口，`obflow/` 是框架，**步骤是可插拔插件**：
加一个新步骤 = 加一个 `.py` 文件 + 一行 import，**不改 runner 任何逻辑**。

**一个 JSON 进，整条流程跑完** —— 这是对外的唯一契约：

```bash
docker run --rm \
  -v "$PWD/app/config:/app/config:ro" \
  -v "$HOME/.config/gcloud-jumpbox:/root/.config/gcloud:ro" \
  -e GOOGLE_APPLICATION_CREDENTIALS=/root/.config/gcloud/application_default_credentials.json \
  sms-secret-onboarding:1.2.3
```

容器起来 → 自动发现 `/app/config/job.json` → 按 job 里的步骤列表依次执行
→ 日志边跑边写（控制台 + 本地文件 + Cloud Logging）→ 容器销毁。
**调用方不需要拼任何子命令。**

```
main.py  ──▶  obflow/cli.py  ──▶  steps/xxx.py  ──▶  adapters/yyy.py
（入口）      （编排）          （业务步骤）        （外部系统）
                 │
                 ├── job.py           ★ 一次调用的完整描述（一个 JSON）
                 ├── config.py        配置
                 ├── logging_setup.py 日志
                 ├── context.py       步骤间共享状态
                 └── errors.py        异常体系
```

依赖方向严格单向：`steps → context → adapters → 标准库/SDK`。
任何一层都不反向 import 上层，所以每个人改自己那一层就够了。

---

## 2. 目录结构

```
app/
├── main.py                    # ★ 入口薄壳，只做 sys.path + 调 cli.main()
├── obflow/
│   ├── __init__.py
│   ├── errors.py              # 异常体系（按类型决定退出码）
│   ├── config.py              # 配置加载 + 环境变量覆盖 + 必填校验
│   ├── logging_setup.py       # 日志装配：控制台 / 本地文件 / Cloud Logging
│   ├── context.py             # RunContext：一次 run 的共享状态
│   ├── cli.py                 # 编排：参数 → Context → 跑步骤 → 汇总
│   ├── job.py                 # ★ Job Spec：一个 JSON 描述整条流程
│   ├── adapters/
│   │   ├── gcloud.py          # gcloud CLI 封装 + ADC 探测 + 交互式登录
│   │   ├── secret_manager.py  # Secret Manager（真实/模拟双模）
│   │   ├── change_request.py  # change request 拉取 + 校验规则
│   │   └── cloud_logging.py   # Cloud Logging 客户端
│   ├── steps/
│   │   ├── __init__.py        # ★ 步骤注册表（@step 装饰器）
│   │   ├── preflight.py       # 开跑前体检（凭据/project/配置/数据来源）
│   │   ├── auth_login.py      # gcloud auth login（输出 URL）
│   │   ├── validate_change_request.py  # change request 校验
│   │   ├── secret_onboarding.py         # API 级 onboarding
│   │   ├── secret_create.py             # 创建/写入 secret
│   │   └── log_upload.py     # 本地日志补传到 Cloud Logging
│   ├── config/
│   │   ├── job.example.json   # ★ 单次调用的完整描述（一份就够）
│   │   ├── ob.example.json
│   │   ├── secret.create.json
│   │   └── change_request.example.json  # CR 校验样例（可跑测试）
│   ├── tests/
│   │   └── test_change_request.py
│   └── legacy/                # 旧版「子进程调脚本」实现，仅参考
│       ├── common.py
│       ├── main_subprocess.py
│       └── steps/
└── requirements.txt
```

---

## 3. 关键设计决策

### 3.0 Job Spec：一个 JSON 描述整条流程

`obflow/job.py` 是「一次调用」的完整描述。调用方给一个 JSON，
框架负责解析 → 校验 → 按序执行 → 汇总 → 退出。

```json
{
  "jobName": "onboard-testapi-dev",
  "steps": ["preflight", "validate-cr", "onboarding", "create", "log-upload"],
  "config": { "targetEnv": "dev", "region": "uk", "teamName": "team123",
              "apiName": "testapi", "ticketNum": "CR-2026-0001",
              "keyNameList": ["agent-username"],
              "secretProjectId": "example-project" },
  "changeRequest": { "id": "CR-2026-0001", "targetEnv": "dev",
                     "secrets": [{"name": "agent-username", "value": "xxx"}] },
  "auth": { "mode": "adc", "interactive": false },
  "log":  { "projectId": "example-log-project", "logName": "obflow" },
  "dryRun": false
}
```

几个刻意的设计：

- **`steps` 是显式列表**，不是「跑全部」。调用方能精确控制跑哪几步、
  按什么顺序跑。省略时用默认列表。
- **`changeRequest` 可内联**。这是关键的一步：容器里如果还要调外部
  CR API，就多了一个网络依赖和一个失败点。把 CR 数据放进 job JSON，
  容器就变成完全自包含的——只需一个 JSON + 一份凭据。
- **未知字段直接报错**（不是忽略）。job 是机器可读的契约，
  字段名打错必须立刻暴露，否则会静默用默认值跑出错的结果。
- **job 与旧配置文件兼容**。`--config` 走老路径（读 `app/config/*.json`），
  `--job` 走新路径。两套并存，老脚本不用改。

**job 发现顺序**（让 `docker run <image>` 零参数可用）：
1. `--job <path>` 命令行
2. `JOB_FILE` 环境变量
3. `./job.json`（当前目录）
4. `/app/config/job.json`（容器挂载惯例）

### 3.1 为什么日志是「逐步写 + 批量刷」

你问的核心问题：**日志是每产生一部分就写，还是全部跑完再写？**

| 方案 | 问题 |
|:---|:---|
| 每条一次 API 调用 | 一次 onboarding 几百条日志 = 几百次 `writeEntries`，延迟高、撞配额 |
| 跑完再一次性写 | 中途挂掉/被 kill → **一行日志都没有**，而 onboarding 恰恰是长任务、中途失败很常见 |
| **逐步写 + 定期批量提交**（采用） | 单条日志延迟上界 = flush 间隔（默认 5s 或 20 条触发），API 调用量可控；中途挂掉也已有日志落地 |

实现：`logging_setup.py` 里 `CloudLoggingHandler`
- 后台线程消费内存队列，`batch_size=20` 或 `flush_interval=5s` 任一满足就提交；
- 提交失败**不抛异常、不阻塞主流程**（最多重试 1 次），日志故障绝不能拖垮业务；
- 进程退出前 `close_handlers()` 强制 flush 残余。

日志级别：你说「不需要分级，只记录到就行」——框架内部保留了 level
（Python 标准 `logging` 的机制，DEBUG/INFO/WARNING/ERROR），
但**云端写入统一用 `severity=DEFAULT`**，不按级别分流。
本地文件会记录级别，方便排查。

### 3.2 「逐步写」和「结束后补传」是两条路，不冲突

- **运行中**：流式写 Cloud Logging（保证中途挂了也有）。
- **运行后**：`log-upload` 步骤把本地日志文件**整份补传**一次，
  得到一份完整快照（含 banner、配置摘要等上下文）。
  两批数据都带 `run_id` label，检索时按 label 过滤即可去重。

本地日志文件是**同步写 + 立即 flush** 的，所以它永远是完整现场。

### 3.3 `gcloud auth login` 与 ADC 是两件事

这是最容易踩的坑，框架里已经拆开：

| 命令 | 写到哪 | 谁读 |
|:---|:---|:---|
| `gcloud auth login` | `$CLOUDSDK_CONFIG/credentials.db` | 只有 gcloud CLI |
| `gcloud auth application-default login` | `$CLOUDSDK_CONFIG/application_default_credentials.json` | Python SDK（google-auth） |

所以「只跑 `gcloud auth login`，Python 脚本仍然拿不到凭据」。
`auth` 步骤默认做 **ADC**（`--auth-mode cli|adc|both` 可切换）。

交互式流程在 `adapters/gcloud.py`：
`gcloud ... login --no-launch-browser` 会打印一个 URL，
用户去浏览器授权拿到 verification code 粘回终端。
框架用 `Popen` + 管道实现：识别到 URL 就立刻回调 `on_url(url)`
（**你可以把这个 URL 推给 IM 机器人 / 写入日志 / 存到 Web 页面**），
然后提示用户粘贴 code 并写回子进程 stdin。

### 3.4 步骤注册表：为什么用装饰器而不是配置表

```python
@step("onboarding", desc="...", requires_auth=True, order=30)
def run(ctx):
    ...
```

好处：
- **步骤自己声明元信息**，新增步骤不需要改任何中心文件；
- `order` 控制执行顺序，`requires_auth` 让框架在跑之前统一检查 ADC，
  不用每个步骤各写一遍；
- `ctx.artifacts` 让步骤之间传数据（例如 CR 校验出的 secret 列表
  直接喂给 `create` 步骤，不用重复调 API）。

`cli.py` 只认识注册表，不认识任何具体步骤。

### 3.5 change request：技术细节与业务规则分离

`adapters/change_request.py` 里分成两个类：
- `ChangeRequestClient` —— **怎么拿数据**（HTTP、认证、超时、错误映射）
- `ChangeRequestValidator` —— **什么算合法**（必填字段、枚举值、
  secret 名称正则、跨字段一致性）

业务同学改规则只需要动 `REQUIRED_FIELDS` / `VALID_ENVS` / 正则，
不用碰 HTTP 代码。规则有单测（`tests/test_change_request.py`，
零依赖，`python3 -m unittest discover -s tests` 即可跑）。

### 3.6 降级策略

框架「零第三方依赖也能跑」：
- 没装 `google-cloud-secretmanager` → Secret Manager 走模拟模式（打印将要执行的调用）；
- 没装 `google-cloud-logging` 或没凭据 → 跳过云端日志，只写本地；
- 没有任何 change request 来源 → `validate-cr` 跳过并告警
  （`--require-cr` 可强制失败）。

---

## 4. 怎么加一个新步骤

以「新增一个 IAM 检查步骤」为例：

1. 新建 `app/obflow/steps/iam_check.py`：

```python
from ..errors import ValidationError
from . import step

@step("iam-check", desc="检查 API 的 IAM 绑定", requires_auth=True, order=50)
def run(ctx):
    log = ctx.log
    project = ctx.project
    log.info("检查 project={} 的 IAM".format(project))
    # ... 调 ctx.gcloud / ctx.secret_manager ...
    ctx.artifacts["iamCheck"] = {"ok": True}
    return 0
```

2. **不需要改 cli.py**。`steps/__init__.py` 的 `load_all()` 会自动扫描并注册。

3. 跑 `python3 main.py steps` 确认注册成功，然后
   `python3 main.py run --only iam-check`。

约定：
- 步骤函数签名固定为 `run(ctx) -> int`（返回 0 表示成功）；
- 失败**抛异常**（`ValidationError` / `AuthError` / `ConfigError` /
  `AdapterError`），不要自己 `sys.exit`；
- 产出写 `ctx.artifacts[...]`，供后续步骤用；
- 只依赖 `ctx`，不要直接读全局环境。

---

## 5. 怎么加一个新模块（适配器）

以「接一个新的内部 API」为例：

1. 新建 `app/obflow/adapters/xxx_api.py`，封装 HTTP 调用，
   把错误映射成 `AdapterError`；
2. 如果它也要发日志/被步骤调用，在 `adapters/__init__.py` 里导出；
3. 步骤里通过 `ctx` 或直接 import 适配器使用。

**边界**：适配器不碰业务规则，不直接写日志业务语义，只做「调用 + 错误映射」。

---

## 6. 命令一览

### 6.1 生产用法（一条命令跑完）

```bash
# 本机
python3 main.py --job config/job.example.json

# 容器（推荐：调用方零心智负担）
docker run --rm \
  -v "$PWD/app/config:/app/config:ro" \
  -v "$HOME/.config/gcloud-jumpbox:/root/.config/gcloud:ro" \
  -e GOOGLE_APPLICATION_CREDENTIALS=/root/.config/gcloud/application_default_credentials.json \
  sms-secret-onboarding:1.2.3
```

### 6.2 调试用法（单步执行）

```bash
python3 main.py steps                     # 列出所有步骤
python3 main.py env                       # 打印解析后的配置（CI 自检）
python3 main.py run --only preflight      # 只做体检
python3 main.py run --only auth           # 只做 gcloud 登录（交互式）
python3 main.py run --only validate-cr --cr-file config/change_request.example.json
python3 main.py run --dry-run -v          # 演练，不调 API
python3 main.py run --keep-going          # 某步失败后继续
python3 main.py run --no-cloud-log        # 不写 Cloud Logging
python3 main.py run --log-dir /app/logs   # 指定本地日志目录
```

退出码：`0` 成功 / `1` 异常 / `2` 配置错 / `3` 认证失败 / `4` 校验不通过 / `130` 中断。

---

## 6.5 两种执行方式对比：一次跑完 vs 分多条命令

这是你这次的核心问题，逐项核对：

| 维度 | A. 一次跑完（job + 单条 docker run） | B. 分多条命令（每步一次） |
|:---|:---|:---|
| **调用方心智负担** | ✅ 给一个 JSON，零子命令 | ❌ 要知道有哪些步骤、顺序、参数 |
| **容器模型** | ✅ 一次 `docker run --rm`，跑完即毁 | ❌ 每次起一个容器，状态难跨容器传递 |
| **失败定位** | ⚠️ 靠日志里的 STEP 标记定位 | ✅ 知道是哪一条命令失败的 |
| **部分重跑** | ⚠️ 要靠 `--only` 重跑单个步骤 | ✅ 天然支持 |
| **中间状态可见性** | ⚠️ 只在日志里 | ✅ 每步单独输出，可人工检查 |
| **CI 适配** | ✅ 一个 job = 一个退出码 | ❌ 多条命令要串，还要合并退出码 |
| **幂等/重试** | ⚠️ 整条重跑（步骤内部幂等性要保证） | ✅ 只重跑失败那步 |
| **调试期 vs 稳定期** | 初期不友好 | 友好 |
| **改动成本** | 加步骤 = 加文件 + 改 job 的 `steps` 列表 | 加步骤 = 加文件 + 改编排脚本 |

**结论与建议：两者不是二选一，而是分层的。**

框架同时支持两条路径，因为它们解决的是不同阶段的问题：

- **稳定后（生产/CI）用 A**：一次 `docker run --rm`，一个 JSON 进去，
  日志边跑边写云端，跑完容器销毁。这正是你要的目标形态。
- **开发期用 B**：`--only <step>` 单步跑，配合 `--dry-run` 和 `-v`。
  这是排错手段，不是交付形态。

**所以流程编排时要注意的一点**：走 A 路径时，**步骤之间的数据传递必须
走 `ctx.artifacts`（进程内），不能依赖「上一个容器留下的文件」**。
现在 `validate-cr` → `onboarding`/`create` 就是靠 `ctx.artifacts` 传的，
所以单容器单进程跑完是完全自洽的。

另外 A 路径依赖 `preflight` 步骤：它在最前面把「没凭据 / 没 project /
配置缺字段 / 没有 CR 数据」一次性暴露出来，避免跑一半才发现。
**这正是 B 路径做不到的事**——B 路径里你是跑一步看一步，
天然不会「跑到一半才炸」。

---

## 7. 容器里怎么跑

### 7.1 凭据：容器内不做登录，只挂载

容器内没有浏览器，所以 `auth` 步骤在容器里跑不通——
**授权在宿主机 / 跳板机上做**（`docker/auth.sh` 负责产出 ADC），
容器只挂载凭据。这是刻意的设计：凭据不进镜像。

容器里 `auth` 步骤用**非交互模式**（`auth.interactive=false`）：
只探测 ADC 在不在，不在就明确报错并提示先在宿主机授权。

### 7.2 完整命令

```bash
# 0. 一次性：宿主机授权，产出 ADC
./docker/auth.sh

# 1. 准备 job（一份 JSON 就够）
cp app/config/job.example.json app/config/job.json
$EDITOR app/config/job.json

# 2. 一条命令跑完，容器自动销毁
docker run --rm \
  -e RELEASE_VERSION=1.2.3 -e RELEASE_BY="$(whoami)" \
  -v "$PWD/app/config:/app/config:ro" \
  -v "$HOME/.config/gcloud-jumpbox:/root/.config/gcloud:ro" \
  -e GOOGLE_APPLICATION_CREDENTIALS=/root/.config/gcloud/application_default_credentials.json \
  sms-secret-onboarding:1.2.3

# 或者用封装脚本（自动处理平台/挂载/环境变量透传）
./docker/run.sh
```

容器内日志同时写三处：控制台（stdout，CI 直接收集）、
本地文件（`/app/logs/`）、Cloud Logging（增量写 + 结束后补传）。

---

## 8. 分工建议

| 角色 | 主要改动范围 |
|:---|:---|
| 流程编排负责人 | `cli.py`、`steps/__init__.py`（注册表/顺序） |
| Secret Manager 负责人 | `adapters/secret_manager.py`、`steps/secret_*.py` |
| 认证负责人 | `adapters/gcloud.py`、`steps/auth_login.py` |
| 日志负责人 | `logging_setup.py`、`adapters/cloud_logging.py` |
| change request 负责人 | `adapters/change_request.py`（业务规则部分） |

新人第一次上手：**先读 `steps/__init__.py`（注册表）→ 挑一个步骤读 → 读对应适配器**。
