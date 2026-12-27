# Python 模块加载与日志流转 —— 完整机制说明

> 这份文档回答一个问题：
>
> **「我 `import` 了一个模块，它就已经在工作了吗？日志又是怎么从代码流到 Cloud Logging 的？」**
>
> 答案不是「import 完就好了」。Python 里模块的**加载**、日志的**装配**、
> 代码的**执行**是三件独立的事，各自有各自的触发时机。
> 把这条链路讲清楚，你就能从**日志输出反推模块的调用关系**——
> 这在排查「这个功能到底走了哪些代码路径」时非常有用。

配套的可运行演示：`app/tools/trace_lifecycle.py`

```bash
cd app && python3 tools/trace_lifecycle.py
```

---

## 目录

1. [核心心智模型：三个阶段](#1-核心心智模型三个阶段)
2. [阶段一：import 到底做了什么](#2-阶段一import-到底做了什么)（含 **§2.7 两种入口形态**：`python main.py` vs `python -m pkg.mod`）
3. [阶段二：日志装配 —— 给 logger 挂管道](#3-阶段二日志装配--给-logger-挂管道)
4. [阶段三：运行期 —— 一条日志的完整旅程](#4-阶段三运行期--一条日志的完整旅程)
5. [日志的三路输出](#5-日志的三路输出)
6. [从日志反推模块调用链](#6-从日志反推模块调用链)
7. [本项目的完整启动时序](#7-本项目的完整启动时序)
8. [关键机制补充](#8-关键机制补充)
9. [常见误解澄清](#9-常见误解澄清)
10. [动手验证](#10-动手验证)

---

## 1. 核心心智模型：三个阶段

用一个类比：**剧组**。

| 阶段 | 类比 | 发生了什么 | 日志状态 |
|:---|:---|:---|:---|
| **① 导入期** | 演员进场、拿到剧本 | Python 读源码 → 编译 → **执行模块顶层代码** → `def` 只是登记了函数 | ❌ 无处可去 |
| **② 装配期** | 打开灯、布好录音 | `build_logger()` 给 logger 挂上 handler | ✅ 管道就绪 |
| **③ 运行期** | 正式开演 | 业务代码**真的调用**了某个函数 → 函数体执行 → `log.info()` | ✅ 日志产生 |

关键结论：

```
import ≠ 干活       import 只是「把函数准备好」
装配 ≠ 干活         装配只是「把日志的管道准备好」
真的调用函数         这才叫「干活」，日志此时才产生
```

**导入一个模块，执行的是模块的顶层代码，不是函数体。**

```python
# secret_onboarding.py 顶层
@step("onboarding", desc="...", order=30)
def run(ctx):          # ← 这一行在 import 时执行：定义函数 + 执行装饰器
    log.info("...")    # ← 这一行只有 run() 被调用时才执行
```

`@step(...)` 是**顶层代码**，import 时就会执行 → 往 `REGISTRY` 里写一条。
`run()` 的函数体是**延迟执行**的，要等 CLI 真的去调它。

---

## 2. 阶段一：import 到底做了什么

### 2.1 完整机制

```python
import obflow.cli
```

背后发生这一串事情：

```
1. 检查 sys.modules —— 已经有？直接返回，不再执行（Python 的模块缓存）
2. 没找到 → 定位文件
   └─ 找 obflow/ 包 → 找 obflow/cli.py
3. 编译：源码 → AST → code object
4. 创建模块对象 ModuleType("obflow.cli")
5. 放进 sys.modules["obflow.cli"]     ★ 先入缓存，再执行体
6. 执行模块顶层代码（module body）
   └─ 这一步会触发该模块的所有 import 语句，递归加载依赖模块
7. 把模块顶层定义的 name 绑定到模块命名空间
```

**第 5 步很关键**：模块先进 `sys.modules` 再执行体。
这是为了处理**循环 import** —— A import B，B 又 import A 时，
A 已经在 `sys.modules` 里了，B 拿到的是「半成品」的 A（还没执行完体）。
循环 import 是设计上的痛点，也是为什么本项目坚持**单向依赖**。

### 2.2 `import` 语句的两种形态

```python
from obflow.cli import main          # 形式 A
import obflow.cli as cli_mod         # 形式 B
```

| | 形式 A | 形式 B |
|:---|:---|:---|
| 绑定到当前命名空间 | `main`（函数本身） | `cli_mod`（模块对象） |
| 用法 | `main()` | `cli_mod.main()` |
| 差别 | A 会先 import 整个 `obflow.cli` 模块，再取其中 `main` 属性 | 直接绑定模块 |

底层等价：`from X import Y` ≈ `import X` + `Y = getattr(X, "Y")`。

### 2.3 本项目的实际导入链

`main.py` 只有两行有效代码：

```python
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from obflow.cli import main
```

`sys.path.insert` 是为了让 `import obflow` 能找到 `app/obflow/` 这个包
（因为脚本运行时 `sys.path[0]` 是脚本所在目录 `app/`，本来就能找到，
这行是为了从别的 cwd 也能跑）。

然后 `from obflow.cli import main` 触发整条链：

```
main.py
 └─ import obflow.cli
     ├─ import os, sys, json, time, traceback        (标准库)
     ├─ from .adapters.cloud_logging import ...       (相对导入)
     │   └─ import obflow.adapters.cloud_logging
     │       └─ (在函数内) from google.cloud import logging   ← 延迟到调用时才 import
     ├─ from .config import ...
     ├─ from .context import RunContext
     │   └─ from .adapters import GcloudAdapter, SecretManagerAdapter, ...
     ├─ from .errors import ...
     ├─ from .job import load_job
     ├─ from .logging_setup import build_logger, close_handlers
     └─ from .steps import describe, load_all, ordered
         └─ import obflow.steps
             └─ (只有 REGISTRY / step 装饰器 / load_all 函数本身)
```

**注意最后一条**：`obflow.steps` 被导入了，但 `obflow/steps/` 下的
6 个步骤模块**一个都没被导入**。因为它们是在 `load_all()` 里被动态加载的。

### 2.4 `load_all()` —— 运行时动态导入

`obflow/steps/__init__.py`：

```python
def load_all():
    """导入 steps/ 下所有模块，触发注册。"""
    here = os.path.dirname(os.path.abspath(__file__))
    for _, modname, _ in pkgutil.iter_modules([here]):
        if modname.startswith("_"):
            continue
        importlib.import_module("{}.{}".format(__name__, modname))
    return REGISTRY
```

`pkgutil.iter_modules()` 扫目录，`importlib.import_module()` 逐个导入。
**这一步是运行期发生的**（在 `cmd_run()` 开头调用），不是 import 期。

这带来两个可观察的效果：

1. `import obflow.cli` 之后，`REGISTRY` 是**空的**
2. `load_all()` 调用之后，`REGISTRY` 里出现 6 个步骤

演示脚本把这两点都打印出来了：

```
import 刚完成时的注册表：
  REGISTRY = {}
  → 注意！此时是空的。

显式调用 load_all() 之后：
  - auth             module=obflow.steps.auth_login
  - create           module=obflow.steps.secret_create
  - log-upload       module=obflow.steps.log_upload
  - onboarding       module=obflow.steps.secret_onboarding
  - preflight        module=obflow.steps.preflight
  - validate-cr      module=obflow.steps.validate_change_request
```

**这是「导入 ≠ 干活」最直白的证据**：注册表里的条目是 import 期的副作用，
而每个步骤的业务逻辑一行都还没跑。

### 2.5 `sys.modules` —— 模块缓存

```python
>>> import obflow.cli
>>> import obflow.cli          # 第二次
>>> sys.modules["obflow.cli"]  # 同一个对象，模块体不会重复执行
```

**推论**：
- 模块顶层代码**在一个进程里只执行一次**
- 所以顶层不要写「每次都要跑」的逻辑（比如别在顶层写 `log.info("启动")`）
- 想每次都跑，就把代码放进函数里，在运行时调用

### 2.6 相对导入 vs 绝对导入

本项目统一用相对导入：

```python
# obflow/cli.py 里
from .adapters.cloud_logging import CloudLoggingAdapter    # 相对
from .errors import ConfigError                            # 相对
```

```python
# obflow/adapters/cloud_logging.py 里
from ..errors import AdapterError                          # 相对（.. = 上一级包）
```

含义：

| 写法 | 含义 |
|:---|:---|
| `from . import x` | 同包 `obflow.x` |
| `from .mod import x` | 同包 `obflow.mod` |
| `from ..pkg import x` | 上一级包 `obflow.pkg` |
| `from ..pkg.mod import x` | 上一级包下的 `obflow.pkg.mod` |

**为什么用相对导入**：包被改名或换安装位置时，相对导入依然成立。
绝对导入（`from obflow.errors import ...`）在包被改名后会断。

### 2.7 两种入口形态：`python main.py` vs `python -m pkg.mod`

除了本项目用的「脚本入口」，Python 还有一种同样常见的「模块入口」：

```bash
python3 main.py --job job.json                    # 脚本入口
python3 -m common.utils.cloud_logging --upload-file x.jsonl   # 模块入口
```

`-m` 的语义**不是**「找到文件然后当脚本跑」，它有一组自己的规则。
下面是实测结果（Python 3.15）：

| | `python -m pkg.mod` | `python path/to/mod.py` |
|:---|:---|:---|
| `__name__` | `__main__` | `__main__` |
| **`__package__`** | **`pkg`**（父包名） | **`None`** |
| **`sys.path[0]`** | **当前工作目录（CWD）** | **脚本所在目录** |
| 相对导入 `from . import x` | ✅ 正常 | ❌ `attempted relative import with no known parent package` |
| `sys.argv[0]` | 模块文件路径 | 脚本路径 |

三个后果：

**① `if __name__ == "__main__":` 守卫在两种方式下都成立**
`-m` 是**以 `__main__` 的身份执行该模块**，所以模块里的 `main()` 会被触发。
（注意：此时模块在 `sys.modules` 里的键是 `__main__`，不是 `pkg.mod`——
所以模块内不要依赖 `sys.modules["pkg.mod"]` 找自己。）

**② 相对导入只在 `-m` 下可用**
这是最实际的一条差异。若 `common/utils/cloud_logging.py` 里有
`from ..helpers import x`，用 `-m` 跑没问题；直接 `python common/utils/cloud_logging.py`
会直接报错，因为此时 `__package__` 是 `None`，Python 不知道"上一级包"是谁。

**③ `sys.path[0]` 不同 → 能不能找到包，取决于你在哪个目录敲命令**

```
$ cd /tmp && python3 -m common.utils.cloud_logging
Error while finding module specification for 'common.utils.cloud_logging'
(ModuleNotFoundError: No module named 'common')

$ cd /tmp && PYTHONPATH=/tmp/mtest python3 -m common.utils.cloud_logging   # OK
```

因为 `-m` 把 **CWD** 放进 `sys.path[0]`，所以 `-m` 方式**必须在项目根目录执行**。
这既是约束，也是它的好处：`common` 包能被找到，说明你确实在正确的项目上下文里。

> **对比三种入口形态**：
>
> | 形态 | 谁是入口 | `sys.path[0]` | 典型用途 |
> |:---|:---|:---|:---|
> | `python main.py` | `main.py` 里的 `main()` | 脚本所在目录 | 应用入口（本项目） |
> | `python -m pkg.mod` | 模块里的 `if __name__ == "__main__"` | CWD | 工具/CLI 入口 |
> | `console_scripts`（pip 安装） | 包装脚本调 `pkg.mod:main()` | 安装环境 | 发布到 PyPI 的库 |
>
> 三者的**装配期位置不同**：`main.py` 适合当应用总开关；
> `-m` 适合做成可复用工具（因为它不假设"我是唯一入口"）；
> `console_scripts` 适合对外发布。

### 2.8 `-m` 方式下的模块化协作

`-m` 入口常常配合「共享工具包」的组织方式：

```
项目根/
├── common/                     ← 共享层：无业务语义，可被多个项目引用
│   ├── __init__.py
│   └── utils/
│       ├── __init__.py
│       └── cloud_logging.py    ← python -m common.utils.cloud_logging
└── release-logs/
    └── <RELEASE_UUID>.jsonl    ← 别的进程产出的产物
```

注意 `common/` 这个命名本身就在表达一个设计意图：
**它被放在"所有项目都能引用"的位置，不属于任何单一业务。**
`utils/` 下的模块提供的是**能力**（读文件、传日志、算 hash），
不是**业务**（建 secret、发工单）。

判断一个东西该不该进 `common/`：
- 它是否**不含任何业务语义**？（含业务就不该进）
- 它是否**被 ≥2 个地方用**？（只用一次就别进公共包）

---

## 3. 阶段二：日志装配 —— 给 logger 挂管道

### 3.1 为什么必须「装配」这一步

`logging` 库的设计是：**logger 本身不知道日志去哪**，它只负责生成 `LogRecord`，
然后把 record 交给挂在它身上的 handler。

没有 handler 的 logger 调 `info()` —— 什么都不会发生（记录被丢弃）。

```python
bare = logging.getLogger("demo-bare")
bare.info("这行去哪了？")
print(bare.handlers)   # []   → 无处可去
```

Python 标准库只在 **root logger** 上默认装了一个
`logging.lastResort` handler（级别 WARNING，且输出到 stderr）。
所以：
- `logger.info()` 在没 handler 时 → 静默丢弃
- `logger.warning()` 在没 handler 时 → 打到 stderr

这就是为什么 `build_logger()` 必须在业务代码跑之前完成。

### 3.2 装配做了什么

`obflow/logging_setup.py`：

```python
def build_logger(name="obflow", level=logging.INFO, verbose=False,
                 log_file=None, cloud_client=None, log_project=None,
                 log_name="obflow", batch_size=20, flush_interval=5.0):
    logger = logging.getLogger(name)
    logger.setLevel(logging.DEBUG if verbose else level)
    logger.propagate = False        # ★ 阻止往 root 冒泡
    logger.handlers = []             # ★ 清空，避免重复装配叠加

    fmt = logging.Formatter(LOG_FORMAT, DATE_FORMAT)

    # 1) 控制台
    ch = logging.StreamHandler(sys.stdout)
    ch.setLevel(logging.DEBUG if verbose else logging.INFO)
    logger.addHandler(ch)

    # 2) 本地文件（同步）
    if log_file:
        fh = LocalFileHandler(log_file)
        fh.setLevel(logging.DEBUG)
        logger.addHandler(fh)

    # 3) Cloud Logging（异步批量）
    if cloud_client and log_project:
        clh = CloudLoggingHandler(cloud_client, log_project, log_name,
                                  batch_size=batch_size, flush_interval=flush_interval)
        clh.setLevel(logging.INFO)
        logger.addHandler(clh)

    return logger, handlers
```

三个关键参数：

| 参数 | 作用 | 不设置会怎样 |
|:---|:---|:---|
| `propagate = False` | 不往 root logger 传 | 记录会冒到 root，被 root 的 handler 再打一遍 → **日志重复** |
| `handlers = []` | 清空旧的 | 重复调用 `build_logger()` 会叠加 handler → **日志重复 N 倍** |
| `setLevel` | 过滤级别 | DEBUG 记录会污染 INFO 级别的输出 |

### 3.3 装配时机：为什么在 `main()` 里而不是各模块里

```python
# cli.py main()
logger, handlers = build_logger(verbose=..., log_file=log_file)
log = logger
```

放在 `main()` 里的三个理由：

1. **最早的失败也要留痕**。参数解析失败、job 文件格式错误 —— 这些都发生在
   业务代码之前，但正是最需要日志的时候。装配放在参数解析之后、跑步骤之前。
2. **配置集中**。日志级别、文件路径、云端 project 全部在一处决定，
   各业务模块不需要知道「日志怎么配」。
3. **依赖方向干净**。`steps/` 里的模块只管 `ctx.log.info(...)`，
   完全不 import `logging_setup`，不知道日志最终去了哪。

### 3.4 两次装配：先本地，再加云端

```python
# 第一次：控制台 + 本地文件
logger, handlers = build_logger(verbose=..., log_file=log_file)
log = logger

# 决定用哪个 project
project = (logProjectId or secretProjectId or --project or $SECRET_PROJECT_ID)

# 创建云端连接（SDK 不可用 → client=None → available=False）
client = CloudLoggingAdapter(project, log_name=log_name, log=log)
if client.available:
    # 第二次：整体重建，加上云端 handler
    logger, handlers = build_logger(..., cloud_client=client, log_project=project, ...)
    log = logger
```

为什么是「先装配一次，再重建一次」而不是「先探测再装配一次」：

- 探测云端可用性本身要创建 SDK client，这一步可能失败
- 如果把探测放在第一次装配之前，探测期间的错误就没日志可记
- 先装配保证「任何时刻都有日志去处」

`build_logger()` 内部会 `logger.handlers = []` 清空，所以第二次是**替换**不是**追加**。

### 3.5 降级：云端不可用时不是运行时判断，而是「装配期不挂」

```python
# cloud_logging.py
class CloudLoggingAdapter:
    def __init__(self, project_id, log_name=None, log=None):
        self._client = None
        try:
            from google.cloud import logging as gcp_logging
            self._client = gcp_logging.Client(project=project_id)
        except Exception as e:
            if log:
                log.warning("Cloud Logging 不可用({}: {})，日志只写本地文件".format(...))

    @property
    def available(self):
        return self._client is not None
```

SDK 没装 / 凭据不对 / 网络不通 → 抛异常 → 被 catch → `self._client = None`
→ `available` 为 False → **云端 handler 根本不会被挂上**。

主流程完全不受影响，日志只落本地和控制台。

**这是「装配期决策」而不是「运行时判断」**：
运行时每次写日志都判断一次 client 是否可用，是没必要的开销。

---

## 4. 阶段三：运行期 —— 一条日志的完整旅程

### 4.1 完整调用栈

```python
# 业务代码（steps/secret_onboarding.py）
log.info("目标 project: {}".format(project))
```

展开成标准库的调用：

```
log.info(msg)
  └─ logging.Logger.info(msg)
       └─ Logger._log(level, msg, args, **kwargs)
            └─ Logger.findCaller()        ← 找到调用者文件/行号（用于 %(filename)s）
            └─ Logger.makeRecord()        ← 生成 LogRecord
            └─ Logger.handle(record)
                 └─ Logger.callHandlers(record)
                      └─ 遍历 logger.handlers:
                           │
                           ├─▶ [H1] StreamHandler.emit(record)
                           │      └─ format(record) → stream.write() → flush()
                           │
                           ├─▶ [H2] LocalFileHandler.emit(record)
                           │      └─ format(record) → self._fh.write() → self._fh.flush()
                           │
                           └─▶ [H3] CloudLoggingHandler.emit(record)
                                  └─ 转成 Cloud Logging entry 格式
                                  └─ self._q.put_nowait(entry)     ← 只入队
```

### 4.2 `LogRecord` 里有什么

`makeRecord()` 生成的记录对象包含：

| 属性 | 内容 | 用途 |
|:---|:---|:---|
| `msg` | 原始消息 | — |
| `levelno` / `levelname` | 级别 | `%(levelname)s` |
| `name` | logger 名 | `%(name)s` |
| `pathname` / `filename` / `lineno` | 调用者位置 | 排查时定位 |
| `funcName` | 调用者函数名 | — |
| `created` | 时间戳 | `%(asctime)s` |
| `args` | `{}` 占位符参数 | 惰性格式化 |

本项目的格式串：

```python
LOG_FORMAT = "%(asctime)s %(levelname)-5s [%(name)s] %(message)s"
DATE_FORMAT = "%Y-%m-%d %H:%M:%S"
```

输出样例：

```
2026-12-01 22:50:43 INFO  [obflow] 目标 project: example-project
```

### 4.3 Handler 是并行的

三个 handler 依次被调用，**互不影响**：

- 本地文件写成功了，不影响云端
- 云端慢，不阻塞本地和控制台（云端只做 `put_nowait`）
- 云端抛异常，被 `emit()` 内部的 try/except 吞掉，不影响其它 handler

### 4.4 惰性格式化

`record.getMessage()` 在**需要的时候**才做 `msg % args`。
云端 handler 只关心消息文本，不需要时间戳/文件名，
所以它自己拼 JSON，不走 `format()`：

```python
def emit(self, record):
    entry = {
        "severity": "DEFAULT",
        "jsonPayload": {
            "message": record.getMessage(),
            "level": record.levelname,
            "logger": record.name,
        },
        "labels": {"module": record.name},
    }
    self._q.put_nowait(entry)
```

`severity: "DEFAULT"` 对应你的要求「**不需要分级，只记录到就行**」。
原始 level 仍保留在 `jsonPayload.level` 里供排查，但**云端不按级别分流**。

---

## 5. 日志的三路输出

### 5.1 对照表

| Handler | 同步/异步 | 级别 | 目的地 | 失败影响 |
|:---|:---|:---|:---|:---|
| `StreamHandler` | 同步 | INFO | stdout | 无（几乎不会失败） |
| `LocalFileHandler` | **同步 + 立即 flush** | DEBUG | 本地文件 | 无（异常被吞） |
| `CloudLoggingHandler` | **异步 + 批量** | INFO | Cloud Logging | 无（重试 1 次后丢弃） |

### 5.2 本地文件：同步且立即 flush

```python
class LocalFileHandler(logging.Handler):
    def __init__(self, path):
        os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
        self._fh = open(path, "a", encoding="utf-8")

    def emit(self, record):
        try:
            self._fh.write(self.format(record) + "\n")
            self._fh.flush()   # ★ 关键
        except Exception:
            pass
```

`flush()` 是必须的：不 flush 的话数据留在 Python 的缓冲区里，
进程被 `kill -9` 或容器被强杀时缓冲区内容就丢了。

日志文件是**事后复盘的现场** —— 必须是完整的、实时的。

### 5.3 Cloud Logging：队列 + 后台线程批量

```python
class CloudLoggingHandler(logging.Handler):
    def __init__(self, client, project_id, log_name, batch_size=20, flush_interval=5.0):
        self._q = queue.Queue()
        self._lock = threading.Lock()
        self._buffer = []
        self._last_flush = time.time()
        self._thread = threading.Thread(target=self._worker, name="cloud-log", daemon=True)
        self._thread.start()          # ★ 后台线程立刻启动
```

**后台线程的循环逻辑**：

```python
def _worker(self):
    while True:
        timeout = max(0.1, self.flush_interval)
        try:
            entry = self._q.get(timeout=timeout)      # 阻塞取，最多等 flush_interval 秒
            with self._lock:
                self._buffer.append(entry)
                need_flush = (len(self._buffer) >= self.batch_size
                              or (time.time() - self._last_flush) >= self.flush_interval)
            if need_flush:
                self._flush_buffer()
        except queue.Empty:
            # 超时没新数据，但 buffer 里还有东西 → 也该刷了
            with self._lock:
                need_flush = bool(self._buffer)
            if need_flush:
                self._flush_buffer()
        except Exception:
            pass
        if self._stop.is_set() and self._q.empty():
            break
    self._flush_buffer()
```

**双触发条件**是设计的关键：

| 条件 | 解决的问题 |
|:---|:---|
| `len(buffer) >= batch_size`（20 条） | 高频日志时及时提交，不让队列膨胀 |
| `now - last_flush >= flush_interval`（5 秒） | 低频日志时也能落地 —— **保证单条日志延迟上界 = 5 秒** |

第二个条件尤其重要：如果整条流程只产生 3 条日志、10 秒后才结束，
这 3 条也会在第 5 秒时落地，**不会等到进程退出才写**。

### 5.4 提交时的容错

```python
def _flush_buffer(self):
    with self._lock:
        if not self._buffer:
            self._last_flush = time.time()
            return
        batch = self._buffer[:]        # 拷贝
        self._buffer = []               # ★ 先清空
        self._last_flush = time.time()
    try:
        self.client.write_entries(entries=batch, log_name=self.log_name)
    except Exception:
        try:
            time.sleep(0.5)
            self.client.write_entries(entries=batch, log_name=self.log_name)   # 重试 1 次
        except Exception:
            self._dropped += len(batch)   # 放弃，计数
```

三个设计点：

1. **先清空 buffer 再发送** —— 发送时崩溃，这批不会重复提交（宁可丢，不可重复）
2. **只重试 1 次，间隔 0.5 秒** —— 日志写失败绝不能拖住主流程
3. **`_lock` 只保护 buffer 读写**，不保护网络 IO —— 网络慢时主线程照样能入队

### 5.5 退出时的兜底 flush

```python
# cli.py main()
finally:
    close_handlers(log)
```

```python
def close_handlers(logger):
    for h in list(logger.handlers):
        try: h.flush()
        except Exception: pass
        try: h.close()
        except Exception: pass
    logger.handlers = []
```

`CloudLoggingHandler.flush()` 做两件事：

1. 把队列里**还没进 buffer** 的条目全部捞出来（`get_nowait` 循环到 `Empty`）
2. 调 `_flush_buffer()` 提交

**为什么需要**：后台线程可能还没来得及消费队列，主线程就结束了。
`finally` 保证**无论成功、失败、还是抛异常，这一步都会执行**。

`close()` 里还会 `self._stop.set()`，通知 worker 线程退出。

### 5.6 第二条写入路径：运行后整体补传

`steps/log_upload.py` 是**第三种写入路径**，不走 logger：

| | 实时流式 | 结束后补传 |
|:---|:---|:---|
| 触发 | 后台线程，每 5s / 20 条 | `log-upload` 步骤执行时 |
| 内容 | 运行时产生的日志 | **本地日志文件的全部内容** |
| 目的 | 中途挂了也有日志 | 完整快照（含 banner、配置摘要） |
| label | `module=<logger名>` | `module=logfile`, `run_id=<id>` |

```python
with open(log_file) as f:
    lines = [ln.rstrip("\n") for ln in f if ln.strip()]
entries = [{"severity": "DEFAULT",
            "jsonPayload": {"message": ln, "source": "logfile-snapshot"},
            "labels": {"run_id": ctx.run_id, "module": "logfile"}} for ln in lines]
for i in range(0, len(entries), 100):
    adapter.write_entries(entries=entries[i:i+100])
```

两批数据都带 `run_id` label，检索时按 label 过滤即可去重。

---

## 6. 从日志反推模块调用链

**这是本文档最实用的部分。** 日志不只是给人看的，它是**运行时可观测性**。

### 6.1 三种做法

| 手段 | 怎么用 | 能看出什么 |
|:---|:---|:---|
| **模块名 label** | 看 Cloud Logging 的 `labels.module` | 哪个模块产生了这条日志 |
| **`__name__` logger 名** | 用 `logging.getLogger(__name__)` 而不是固定名 | 精确到模块 |
| **显式 trace** | 在关键节点打「我被调用了」的日志 | 完整调用路径 |

### 6.2 本项目用的第二种：logger 名带模块名

`build_logger(name="obflow")` 目前是固定名，但可以按模块细分：

```python
# 在 steps/secret_onboarding.py 里
log = logging.getLogger(__name__)   # → "obflow.steps.secret_onboarding"
```

`__name__` 在 import 时由 Python 自动注入，值是模块的完整点分路径。
这样云端日志的 `labels.module` 就能直接告诉你**是哪个模块在说话**。

> 当前实现所有步骤共用 `ctx.log`（一个 logger）。如果需要按模块区分，
> 把 `build_logger` 的 name 改成 `__name__` 即可，其余代码不用动。

### 6.3 显式 trace 的写法

`cli.py` 里已有现成的例子：

```python
log.info("=" * 68)
log.info("STEP {}/{}  [{}] {}".format(i, len(selected), s["name"], s["desc"]))
log.info("=" * 68)
```

这组日志在**每个步骤开始前**打一次，于是从云端日志里能直接读出：

```
STEP 1/5  [preflight] 开跑前体检：凭据 / project / 配置 / 数据来源
STEP 2/5  [validate-cr] 拉取并校验 change request
STEP 3/5  [onboarding] API 级 onboarding
STEP 4/5  [create] 创建 secret
STEP 5/5  [log-upload] 把本地日志文件补传到 Cloud Logging
```

配合每步结束时的 `步骤 X 成功 (0.0s)` / `FAIL`，就得到一条完整的
**执行轨迹 + 耗时分布**。

### 6.4 `run_id` —— 把一次运行的日志串起来

```python
self.run_id = run_id or uuid.uuid4().hex[:12]
```

每次 run 生成一个 12 位 id，出现在：

- 汇总行：`汇总 (run_id=8beb0c2a288c, 总耗时 3.71s)`
- 云端日志的 label（`log-upload` 那批）
- 本地日志文件名：`obflow-20261201-205520.log`

**用 `run_id` 检索就能拿到一次运行的全部日志**，包括实时流式那批
和结束补传那批。

### 6.5 从日志判断「代码走了哪条路径」

这是排查问题的核心技巧。日志里的**条件分支打印**能告诉你控制流走到哪：

```python
if iam_enable:
    log.info("  → IAM add-iam-policy-binding(... serviceAccountAdmin)")
else:
    log.info("iamEnable=false → 跳过 IAM 管理员角色绑定")
```

看到 `iamEnable=false → 跳过`，就知道走的 else 分支。
排查「为什么没绑上角色」这类问题，比读代码更快。

### 6.6 用演示脚本看真实的导入时序

```bash
cd app && python3 tools/trace_lifecycle.py
```

输出的时间线把「import 了什么、什么时候装配、什么时候调用」全列出来了：

```
阶段         耗时ms     事件                                                   详情
IMPORT     17.36    开始 import obflow.cli
IMPORT     20.12    开始加载                                                 obflow.adapters
IMPORT     20.25    开始加载                                                 obflow.adapters.gcloud
IMPORT     30.19    开始加载                                                 obflow.adapters.secret_manager
IMPORT     50.52    开始加载                                                 obflow.adapters.cloud_logging
IMPORT     50.70    开始加载                                                 obflow.config
IMPORT     53.80    开始加载                                                 obflow.job
IMPORT     53.94    开始加载                                                 obflow.steps
IMPORT     54.46    import 完成                                            obflow.cli
ASSEMBLE   54.57    build_logger() 完成                                    2 个 handler
RUN        54.72    调用 demo_step()
RUN        54.77    demo_step() 返回
```

---

## 7. 本项目的完整启动时序

把前面所有内容串起来，`python3 main.py --job job.json` 的完整过程：

```
┌─ 阶段 A：导入期 ────────────────────────────────────────────────┐
│ main.py 被执行（作为 __main__ 模块）                              │
│   └─ sys.path.insert(app 目录)                                   │
│   └─ from obflow.cli import main                                 │
│        └─ 递归导入 cli.py 及其所有依赖                            │
│        └─ ★ 这些模块的顶层代码执行，但函数体没跑                  │
│        └─ ★ 此时没有 logger，任何 log 调用都无处可去               │
└──────────────────────────────────────────────────────────────────┘
                            ↓
┌─ 阶段 B：装配期 ────────────────────────────────────────────────┐
│ cli.main() 内部：                                                 │
│   ├─ 参数解析（argparse）                                          │
│   ├─ job 自动发现（--job > JOB_FILE > ./job.json > /app/config/） │
│   ├─ build_logger() 第一次 → 控制台 + 本地文件                     │
│   ├─ 决定 logProjectId → CloudLoggingAdapter(project)            │
│   │    ├─ SDK 不可用 → client=None → 不挂云端 handler             │
│   │    └─ SDK 可用   → build_logger() 第二次 → 加上云端 handler    │
│   │         └─ ★ CloudLoggingHandler 启动后台线程                  │
│   └─ load_all() → 动态导入 6 个步骤模块 → @step 装饰器写入 REGISTRY │
└──────────────────────────────────────────────────────────────────┘
                            ↓
┌─ 阶段 C：运行期 ────────────────────────────────────────────────┐
│ cmd_run():                                                        │
│   ├─ 解析 job → cfg、steps 列表                                    │
│   ├─ RunContext(cfg, args, logger) ← 日志和状态挂到 context        │
│   ├─ 逐步执行：                                                    │
│   │    └─ for step in selected:                                   │
│   │         ├─ log.info("STEP i/n [name] desc")     ← 分隔标记      │
│   │         └─ step["func"](ctx)  ← ★ 函数体在这里才执行           │
│   │              └─ log.info(...)  → LogRecord → 三路分发          │
│   │                   ├─ stdout（同步）                            │
│   │                   ├─ 本地文件（同步 + flush）                   │
│   │                   └─ 入队 → 后台线程 → 每 5s/20 条提交云端     │
│   └─ 汇总：每个步骤的 OK/FAIL + 耗时 + artifacts                   │
└──────────────────────────────────────────────────────────────────┘
                            ↓
┌─ 阶段 D：收尾 ──────────────────────────────────────────────────┐
│ finally: close_handlers(log)                                      │
│   ├─ flush() → 捞空队列 + 提交残余                                │
│   └─ close() → 停后台线程                                         │
│ return 退出码（0/1/2/3/4/130）                                    │
└──────────────────────────────────────────────────────────────────┘
```

---

## 8. 关键机制补充

### 8.1 `logging.getLogger(name)` 返回的是同一个对象

```python
logging.getLogger("obflow") is logging.getLogger("obflow")   # True
```

Logger 是**按名字缓存的单例**。所以：

- `build_logger()` 拿到的是全局唯一的 `obflow` logger
- 在任何模块里 `logging.getLogger("obflow")` 拿到的都是它 → 天然共享
- 这也是为什么「装配」只要做一次，各处 `log.info()` 就都通了

### 8.2 级别过滤的两道关卡

```
logger.setLevel(INFO)   ← 第一道：logger 收不收这条记录
handler.setLevel(INFO)  ← 第二道：这个 handler 处不处理
```

只有两道都通过，记录才会到达 handler。

本项目的配置：

| | logger | 控制台 | 本地文件 | 云端 |
|:---|:---|:---|:---|:---|
| 正常 | INFO | INFO | DEBUG | INFO |
| `-v` | DEBUG | DEBUG | DEBUG | INFO |

本地文件级别更细（DEBUG），是为了事后排查能看到调试信息；
云端保持 INFO 是为了减少写入量、降低费用。

### 8.3 `daemon=True` 的线程

```python
self._thread = threading.Thread(target=self._worker, name="cloud-log", daemon=True)
```

daemon 线程在主线程退出时会被自动终止。
**这正是为什么必须有 `close_handlers()` 的兜底 flush** ——
daemon 线程被强杀时，队列里没消费完的条目就丢了。

### 8.4 线程安全

- `queue.Queue` 本身线程安全 → `put_nowait` / `get` 安全
- `_buffer` 是普通 list → **必须用 `_lock` 保护**
- `_lock` 的临界区只包含「取 batch + 清空」这段纯内存操作，
  **网络 IO 在锁外** —— 这是性能上的关键设计

### 8.5 为什么 `google.cloud.logging` 是**延迟导入**的

```python
# cloud_logging.py
def __init__(self, project_id, log_name=None, log=None):
    try:
        from google.cloud import logging as gcp_logging   # ★ 在函数里，不在模块顶层
        self._client = gcp_logging.Client(project=project_id)
    except Exception as e:
        ...
```

放在模块顶层的话，**只要 import 了这个适配器，没装 SDK 就会立刻 ImportError**。
放在 `__init__` 里，import 永远成功，只有真正要用的时候才可能失败，
且失败被 catch 住降级。

同样的思路：`google.cloud.secretmanager` 也是在 `SecretManagerAdapter.__init__` 里 import 的。

### 8.6 `__name__ == "__main__"` 的含义

```python
if __name__ == "__main__":
    sys.exit(main())
```

- 直接运行 `python3 main.py` → `__name__` 是 `"__main__"` → 执行
- 被别的模块 `import main` → `__name__` 是 `"main"` → **不执行**

这是 Python 的标准惯例：让模块既能被当脚本跑，又能被当库导入。

---

## 9. 常见误解澄清

| 误解 | 事实 |
|:---|:---|
| 「import 了模块，模块就在干活了」 | import 只执行**模块顶层代码**。函数体要等被调用 |
| 「注册表里有步骤 = 步骤跑过了」 | 注册是 import 期的副作用，业务逻辑一行都没跑 |
| 「log.info() 会自动打印」 | 必须先有 handler。`build_logger()` 是前提 |
| 「装一个 handler 就行」 | `propagate=False` + `handlers=[]` 才能避免重复日志 |
| 「日志必须等跑完才写」 | 本地文件是即时的；云端是 5 秒内批量，不是等结束 |
| 「日志写失败应该让流程失败」 | 绝不。日志是辅助，业务是主体 |
| 「每个模块各自配 logger」 | logger 是单例，装一次全局共享 |
| 「后台线程会保证日志都写出去」 | daemon 线程被强杀会丢，必须有 `finally: close_handlers()` |
| 「import 循环只是风格问题」 | 会产生半初始化模块，是真 bug。本项目靠单向依赖避免 |

---

## 10. 动手验证

### 10.1 看生命周期演示

```bash
cd app && python3 tools/trace_lifecycle.py
```

覆盖：阶段 0（无 logger）、阶段 1（import 与注册表）、阶段 2（装配）、
阶段 3（函数调用才执行）、阶段 4（三路分发）、导入时间线、`sys.modules` 快照。

### 10.2 验证「import 不执行函数体」

```bash
cd app && python3 -c "
from obflow.steps import REGISTRY
print('刚 import，REGISTRY =', REGISTRY)
from obflow.steps import load_all
load_all()
print('load_all() 后，REGISTRY =', sorted(REGISTRY))
"
```

### 10.3 验证 logger 单例

```bash
cd app && python3 -c "
import logging
print(logging.getLogger('obflow') is logging.getLogger('obflow'))
"
```

### 10.4 验证没有 handler 时日志去哪

```bash
cd app && python3 -c "
import logging
l = logging.getLogger('probe')
print('handlers:', l.handlers)
l.info('这条会消失')
l.warning('这条会打到 stderr（lastResort）')
"
```

### 10.5 看一次真实运行的日志分布

```bash
cd app && python3 main.py --job config/job.example.json --dry-run --no-cloud-log --log-dir /tmp/obflow-demo
```

然后看本地日志文件：

```bash
# 本地文件是完整现场（DEBUG 级）
head -30 /tmp/obflow-demo/obflow-*.log

# 统计各步骤的日志条数分布
grep -o 'STEP [0-9]*/[0-9]*  \[[a-z-]*\]' /tmp/obflow-demo/obflow-*.log | sort | uniq -c
```

### 10.6 在云端按 run_id 检索

```
# Cloud Logging Explorer
resource.type = "log"
labels.run_id = "8beb0c2a288c"
```

---

## 附：相关文件

| 文件 | 职责 |
|:---|:---|
| `app/main.py` | 入口薄壳 |
| `app/obflow/cli.py` | 编排 + 日志装配 |
| `app/obflow/logging_setup.py` | Handler 实现 + `build_logger()` |
| `app/obflow/adapters/cloud_logging.py` | Cloud Logging SDK 封装 |
| `app/obflow/steps/__init__.py` | 步骤注册表 + `load_all()` |
| `app/tools/trace_lifecycle.py` | 生命周期演示脚本 |
| `app/obflow/ARCHITECTURE.md` | 框架整体架构 |
