# ob/ —— SMS Secret Manager Onboarding

用 **配置文件驱动** 的方式，演示 Secret Manager 的 API Onboarding 与 Secret 创建两个流程。

> 当前实现已重构为 **`obflow` 可插拔框架**：
> `main.py` 是入口，步骤是插件（加一个 `.py` 即新增一个步骤），
> 外部系统调用全部收在 `adapters/`，日志同时写本地文件与 Cloud Logging。
>
> **架构说明、目录职责、怎么加新步骤/新模块**见
> [ARCHITECTURE.md](ARCHITECTURE.md)。
>
> **Python 模块加载机制 + 日志流转全过程（import ≠ 干活）**见
> [PYTHON-LOGGING-FLOW.md](PYTHON-LOGGING-FLOW.md)，
> 配套可运行演示 `app/tools/trace_lifecycle.py`。

---

## 1. 目录结构

```
ob/
├── app/                       # ← 镜像里的一切（代码）
│   ├── main.py                # ★ 统一入口（薄壳），容器 ENTRYPOINT
│   ├── obflow/                # ★ 框架
│   │   ├── cli.py             #   编排：参数 → Context → 跑步骤 → 汇总
│   │   ├── job.py             #   ★ Job Spec：一个 JSON 描述整条流程
│   │   ├── config.py          #   配置加载 + 环境变量覆盖 + 必填校验
│   │   ├── context.py         #   RunContext：步骤间共享状态
│   │   ├── logging_setup.py   #   日志：控制台 / 本地文件 / Cloud Logging（流式批量）
│   │   ├── errors.py          #   异常体系（按类型决定退出码）
│   │   ├── adapters/          #   外部系统适配器（gcloud / SM / CR API / 日志 API）
│   │   ├── steps/             #   可插拔步骤，一文件一功能，@step 自注册
│   │   ├── config/            #   配置样例（job.example.json = 单次调用描述）
│   │   ├── tests/             #   零依赖单测
│   │   ├── tools/
│   │   │   └── trace_lifecycle.py # ★ 生命周期演示（import ≠ 干活）
│   │   └── legacy/            #   旧版「子进程调脚本」实现，仅参考
│   └── requirements.txt       # 依赖说明（零依赖也能跑）
│
├── docker/                    # ← 构建 + 运行工具（不进镜像）
│   ├── Dockerfile
│   ├── entrypoint.sh
│   ├── build.sh               # 构建（layered / bundle）
│   ├── auth.sh                # 授权（产出 Python SDK 可用的 ADC）
│   ├── run.sh                 # 运行封装
│   └── README.md              # ★ Docker 化方案 + 流程评估
│
├── ARCHITECTURE.md            # ★ 架构说明（目录职责 / 设计决策 / 怎么扩展）
├── PYTHON-LOGGING-FLOW.md     # ★ 模块加载机制 + 日志流转全过程
└── README.md
```

> **Docker 化方案、流程评估、完整 docker run 命令**见
> [docker/README.md](docker/README.md)。

### 文档索引

| 文档 | 内容 |
|:---|:---|
| [ARCHITECTURE.md](ARCHITECTURE.md) | 框架架构、目录职责、设计决策、怎么扩展 |
| [PYTHON-LOGGING-FLOW.md](PYTHON-LOGGING-FLOW.md) | **模块加载机制 + 日志流转全过程**，从日志反推调用链 |
| [docker/README.md](docker/README.md) | Docker 化方案、凭据处理、完整命令 |

---

## 2. 怎么跑

### 2.1 最小可跑命令

**一条命令跑完整条流程**（推荐）：

```bash
cd /Users/lex/git/knowledge/gcp/security/secret-manager/ob

# 本机
python3 app/main.py --job app/config/job.example.json

# 容器（零参数，容器跑完即销毁）
cp app/config/job.example.json app/config/job.json   # 改好内容
./docker/run.sh
# 等价于：
#   docker run --rm -v "$PWD/app/config:/app/config:ro" \
#     -v "$HOME/.config/gcloud-jumpbox:/root/.config/gcloud:ro" \
#     -e GOOGLE_APPLICATION_CREDENTIALS=/root/.config/gcloud/application_default_credentials.json \
#     sms-secret-onboarding:1.2.3
```

**调试用（单步执行）**：

```bash
python3 app/main.py steps                                   # 有哪些步骤
python3 app/main.py run --config-dir app/config --dry-run   # 演练
python3 app/main.py env                                    # 解析后的最终配置
python3 app/main.py run --only auth                         # 交互式 gcloud 登录
python3 app/main.py run --only validate-cr --cr-file app/config/change_request.example.json

# 单元测试
cd app && python3 -m unittest discover -s tests -v
```

**不需要 pip install 任何东西**——没装 GCP SDK 时会自动降级成「模拟模式」，
把所有将要执行的 API 调用打印出来。

### 2.2 job 文件：一个 JSON 描述整条流程

```json
{
  "jobName": "onboard-testapi-dev",
  "steps": ["preflight", "validate-cr", "onboarding", "create", "log-upload"],
  "config": {
    "targetEnv": "dev", "region": "uk", "teamName": "team123",
    "apiName": "testapi", "ticketNum": "CR-2026-0001",
    "keyNameList": ["agent-username"],
    "secretProjectId": "example-project",
    "logProjectId": "example-log-project"
  },
  "changeRequest": {
    "id": "CR-2026-0001", "targetEnv": "dev",
    "secrets": [{"name": "agent-username", "value": "xxx"}]
  },
  "auth": {"mode": "adc", "interactive": false},
  "log": {"projectId": "example-log-project", "logName": "obflow"}
}
```

- `steps` 显式列出要跑哪些步骤、按什么顺序；省略则用默认列表。
- `changeRequest` **内联**——容器不再需要调外部 CR API，完全自包含。
- job 发现顺序：`--job` > `JOB_FILE` 环境变量 > `./job.json` > `/app/config/job.json`。
- 未知字段直接报错（字段名打错必须立刻暴露）。

### 2.3 常用参数

| 参数 | 作用 |
|---|---|
| `--job <file>` | job 文件（一次调用的完整描述） |
| `--config <file>` | 配置文件路径（JSON）；不给则从 `--config-dir` 找 |
| `--config-dir <dir>` | 配置目录（默认 `app/config`） |
| `--project <id>` | 覆盖配置里的 project id |
| `--only <a,b>` | 只跑指定步骤 |
| `--skip <a,b>` | 跳过指定步骤 |
| `--dry-run` | 只打印动作，不调 API |
| `-v / --verbose` | 打印 DEBUG 日志 |
| `--keep-going` | 某步失败后继续执行后续步骤 |
| `--no-cloud-log` | 不写 Cloud Logging（只写本地文件） |
| `--log-dir <dir>` / `--log-file <f>` | 本地日志位置 |
| `--cr-id` / `--cr-file` / `--cr-path` | change request 来源 |
| `--auth-mode adc\|cli\|both` | 登录方式（默认 adc） |
| `--payload-from-file <file>` | 从 `key=value` 文件读真实 payload |

### 2.4 典型用法

```bash
# 1) 先 dry-run 看流程
python3 app/main.py --job app/config/job.example.json --dry-run -v

# 2) 交互式登录（会打印授权 URL，浏览器授权后粘 verification code）
python3 app/main.py run --only auth

# 3) 校验 change request
python3 app/main.py run --only validate-cr --cr-file app/config/change_request.example.json

# 4) 用真实 payload 创建 secret
cat > /tmp/payload.txt <<'EOF'
agent-almjiratoken=REAL_TOKEN_ABC
agent-dspusername=real_user
EOF
python3 app/main.py run --only create \
  --payload-from-file /tmp/payload.txt

# 5) 换环境
TARGET_ENV=prod python3 app/main.py run --only create
```

---

## 3. 配置字段说明

### 3.1 `ob.example.json`（onboarding 用）

| 字段 | 类型 | 必填 | 说明 |
|---|---|---|---|
| `targetEnv` | string | ✅ | 目标环境（dev / uat / prod） |
| `region` | string | ✅ | 区域（uk 等） |
| `teamName` | string | ✅ | 团队名，用于推导 secret id / group 名 |
| `apiName` | string | ✅ | API 名 |
| `ticketNum` | string | ✅ | 工单号，会写进 secret labels |
| `keyNameList` | string[] | ✅ | 需要纳入管理的 secret key 列表 |
| `iamEnable` | bool | ❌ | 是否给 RT GSA 绑 IAM 管理员角色 |
| `eimAppId` | string | ❌ | EIM 应用 ID |
| `changeFileName` | string | ❌ | API 元数据 yaml 的相对路径 |
| `updateSecretAccess` | bool | ❌ | 是否刷新已有 accessor |
| `triggerJobTimeout` | int | ❌ | 触发下游任务的超时（秒） |
| `sourceVersion` | int | ❌ | 元数据版本号 |
| `jenkinsProjectName` | string | ❌ | 下游 Jenkins project |

### 3.2 `secret.create.json`（create 用）

| 字段 | 类型 | 必填 | 说明 |
|---|---|---|---|
| `targetEnv` | string | ✅ | 目标环境 |
| `region` | string | ✅ | 区域 |
| `teamName` | string | ✅ | 团队名 |
| `apiName` | string | ✅ | API 名 |
| `ticketNum` | string | ✅ | 工单号 |
| `secretProjectId` | string | ✅ | secret 所在的 GCP project |
| `projectGcpSa` | string | ❌ | 运行期读取 secret 的 SA（绑 accessor 用） |
| `keyNameList` | string[] | ✅ | 要写入的 key 列表 |
| `updateSecretAccess` | bool | ❌ | 是否刷新已有 accessor |
| `grantGroupAccessor` | bool | ❌ | 是否给 Group 绑 accessor |

### 3.3 字段 → 代码的映射

```
config 字段            脚本                                效果
──────────────────────────────────────────────────────────────────────────
targetEnv/region      两个脚本都读                        拼 secret id / 打标签
teamName              两个脚本都读                        → secret id 前缀 + group 名
apiName               两个脚本都读                        → secret id + RT SA 名
ticketNum             两个脚本都读                        → secret label
keyNameList           两个脚本都读                        → create 时逐个写 version
secretProjectId       create 读（onboarding 没有）        → SM 的 parent project
projectGcpSa          create 读                           → accessor 绑定对象
iamEnable             onboarding 读                       → 是否绑 IAM admin
updateSecretAccess    两个脚本都读                        → 是否刷新 accessor
grantGroupAccessor    create 读                           → 是否给 group 绑 accessor
changeFileName        onboarding 读                       → 元数据 yaml 路径
triggerJobTimeout     onboarding 读                       → 触发下游超时
jenkinsProjectName    onboarding 读                       → 下游任务
eimAppId              onboarding 读                       → EIM 应用
sourceVersion         onboarding 读                       → 元数据版本
```

**secret id 推导规则**（在 `obflow/adapters/secret_manager.py` 的 `build_secret_id()`）：

```python
SECRET_ID_TEMPLATE = "{team}-{api}-{env}"
# team123 + testapi + dev → "team123-testapi-dev"
```

---

## 4. 流程

```
┌──────────────────────────────────────────────────────────────┐
│ step: onboarding                                              │
├──────────────────────────────────────────────────────────────┤
│ STEP 1  创建专用 RT GSA        rt-sa-{api}-{env}            │
│ STEP 2  初始化空 payload secret  {team}-{api}-{env}         │
│ STEP 3  分配 IAM 角色           group → admin, GSA → viewer │
│ STEP 4  更新 API 元数据          changeFileName 指向的 yaml  │
│ STEP 5  触发下游 Jenkins 任务    jenkinsProjectName          │
└──────────────────────────────────────────────────────────────┘
                            ↓
┌──────────────────────────────────────────────────────────────┐
│ step: create                                                  │
├──────────────────────────────────────────────────────────────┤
│ STEP 1  检查 secret 是否存在     不存在则 create_secret      │
│ STEP 2  按 keyNameList 写 version  每个 key 一个 version      │
│ STEP 3  绑定 accessor           SA / Group                  │
│ STEP 4  汇总输出                                        │
└──────────────────────────────────────────────────────────────┘
```

> 这个顺序对应 `../onboarding.md` 里的 "Once per API onboarding" 流程
> （建 RT GSA → 初始化空 secret → 分配角色 → 更新元数据）。

---

## 5. 代码结构：config 是怎么传进来的

这是本 POC 最想说明的部分。

```
命令行
  │  python3 main.py run --only create --config secret.create.json
  ▼
argparse（obflow/cli.py build_parser）
  │  args.config = "secret.create.json"
  ▼
obflow.config.load_config(path)
  │  json.load() → dict
  │  顺手塞一个 _configPath 方便报错定位
  ▼
obflow.config.require(cfg, *REQUIRED)    ← 前置校验，缺字段直接退出码 2
  │
  ▼
run_create(cfg, args, log)
  │  cfg["targetEnv"] / cfg["keyNameList"] / ...
  ▼
SecretManagerAdapter(project, dry_run=ctx.dry_run)   # obflow/adapters/
  │
  ▼
sm.create_secret(...) / sm.add_secret_version(...) / sm.set_iam_policy(...)
```

**要点**：

1. **配置内容不硬编码在脚本里**。脚本只认「字段名」，字段值全来自 JSON。
2. **前置校验**。缺字段在跑第一步之前就报错退出，不会跑到一半才炸。
   退出码约定：`0` 成功、`1` 执行异常、`2` 配置错误、`130` 被中断。
3. **命令行可以覆盖配置**：`--project` > 配置里的 `secretProjectId` > `GOOGLE_CLOUD_PROJECT` 环境变量。
4. **真实/模拟同一套代码路径**。`SecretManagerAdapter` 内部判断能不能建真实客户端，
   不能就降级成打印。dry-run 强制走打印分支。

### SecretManagerAdapter 的降级逻辑

```python
SecretManagerAdapter(project, dry_run=False)
  ├─ dry_run=True          → "dry-run" 模式，全部打印
  ├─ 能 import SDK 且有凭据 → "real" 模式，真调 API
  └─ 否则                  → "simulate" 模式，打印 API 调用
```

```
[17:27:11] WARN  未能初始化真实客户端(ModuleNotFoundError: No module named 'google')，降级为模拟模式
[17:27:11] INFO    → API create_secret(secret_id=team123-testapi-dev, labels={...}, replication=['automatic'])
```

---

## 6. 怎么接真实 GCP API

### 6.1 装依赖

```bash
pip install -r requirements.txt
# 或
pip install google-cloud-secretmanager
```

### 6.2 配认证

三种方式，任选其一：

```bash
# A. Application Default Credentials
export GOOGLE_APPLICATION_CREDENTIALS=/path/to/adc.json

# B. gcloud 本地登录
gcloud auth application-default login

# C. Docker / 跳板机：挂载 gcloud 凭据目录
#    详见 ../../gke/gcloud-auth-login-docker.md
```

### 6.3 验证切到 real 模式

```bash
python3 main.py run --only create --project my-proj
# 期望看到：
#   [INFO] SecretManager 模式: REAL (project=my-proj)
# 而不是：
#   [WARN] 未能初始化真实客户端(...)，降级为模拟模式
```

---

## 7. 还没实现的（POC 边界）

明确一下这个 demo **故意没做**的事，避免误用：

| 没做的 | 真实实现里应该是 |
|---|---|
| payload 用占位字符串 | 从 EIM / KMS / CI 变量取真实密文 |
| IAM 绑定只是打印 | 真的调 `iam.serviceAccounts.setIamPolicy` |
| 建 SA 只是打印 | 真的调 `iam.serviceAccounts.create` |
| yaml 只读不写 | 真的更新 API 元数据 |
| 不触发 Jenkins | 真的调 Jenkins API |
| 没有重试 / 幂等 | secret 已存在应复用而不是重建 |
| payload 明文进日志 | **真实实现里绝对不能打印 payload**（POC 为了演示才打印） |

> ⚠️ **安全问题**：POC 里 `add_secret_version` 会打印 payload 前 32 字节。
> 真实实现**必须去掉**这个日志，否则密钥会进 CI 日志。

---

## 8. Docker 化

见 [docker/README.md](docker/README.md)。要点：

- 入口是 `app/main.py`（容器 ENTRYPOINT），步骤是 `app/obflow/steps/` 下的可插拔插件
- **镜像默认动作就是「跑完整条流程」**（`CMD ["run"]`），
  job 文件通过 `-v` 挂到 `/app/config/job.json`，entrypoint 自动发现
- 镜像 immutable：代码进镜像，配置靠 `-v` 挂载 / `-e` 覆盖
- ⚠️ **Python SDK 只读 ADC json，不读 gcloud CLI 的 `credentials.db`** →
  授权要用 `gcloud auth application-default login`（`./docker/auth.sh` 已封装）。
  容器里不做登录（没有浏览器），只挂载凭据。

```bash
./docker/build.sh --version 0.1.0    # 构建
./docker/auth.sh                     # 授权（一次性，在宿主机做）
cp app/config/job.example.json app/config/job.json
./docker/run.sh                      # ★ 一条命令跑完，容器自动销毁
./docker/run.sh --dry-run            # 干跑
```

---

## 9. 相关文档

- [../onboarding.md](../onboarding.md) — SMS Onboarding 完整流程（含 Mermaid 时序图）
- [../gcp-secret.md](../gcp-secret.md) — Secret Manager 基础
- [../gcp-secret-manage-rotate.md](../gcp-secret-manage-rotate.md) — 密钥轮换
- [../add-sa-to-manager.md](../add-sa-to-manager.md) — SA 授权
- [../../gke/gcloud-auth-login-docker.md](../../../compute/gke/gcloud-auth-login-docker.md) — Docker 里跑 gcloud 的凭据方案
- [docker/README.md](docker/README.md) — Docker 化方案：main.py 入口 / immutable 镜像 / ADC 凭据
- [docker/release-ob-flow.html](docker/release-ob-flow.html) — 发布与运行流程图（交互式 HTML）
