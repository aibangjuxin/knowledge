# 可替换组件的抽象机制 · 从 Handler 到一整族设计手法

> **副标题**：Handler、Adapter、Repository、Executor、Observer、DI 容器——
> 它们不是六个设计模式，而是**同一个通用手法**在六个方向上的实例。
>
> [software-properties.md](./software-properties.md) 回答"一个系统应该具备哪些性质"；
> [software-engineering-concept-map.md](./software-engineering-concept-map.md) 回答"这些性质挂在哪些概念上"。
> 本文回答更靠前、也更常被跳过的问题：
> **当你觉得代码里"该抽一层"时，凭什么抽、抽成什么形状、代价是什么、什么时候不该抽。**

**一句话结论**

> **所有这些抽象都在做同一件事：把「用哪个实现」这个决策，从代码里搬到装配期。**
>
> 日志的 Handler 把「日志去哪」外置；Adapter 把「走哪套协议」外置；
> Repository 把「存哪个库」外置；DI 把「谁来构造」外置。
> 决策点一旦外置，**业务代码就只剩一条直线**，而"换实现"这件事降级成了"改一行配置"。
>
> **但这个手法不是免费的**：每抽一层就多一层间接、一次跳转、一份认知负担。
> 抽错的代价远大于不抽。**判据比模式重要。**

---

## 目录

| 章节 | 内容 |
|:---|:---|
| [§0](#0-tldr) | TL;DR：统一心智模型 + 10 条判据速查 |
| [§1](#1-统一模型所有这些抽象都在做同一件事) | **统一模型**：把「用哪个实现」的决策外置 |
| [§2](#2-组件谱系按它屏蔽了什么分类) | **组件谱系**：按"它屏蔽了什么"分成 11 族 |
| [§3](#3-三种基本形状及其组合) | **三种基本形状**：包装 / 委派 / 拦截，以及它们的组合 |
| [§4](#4-判据什么时候该抽什么时候不该抽) | **判据**：6 条该抽 + 6 条不该抽 + 决策树 |
| [§5](#5-代价抽象不是免费的) | **代价**：6 类成本 + 一个反直觉的结论 |
| [§6](#6-反模式清单) | **反模式**：12 条 + 对策 |
| [§7](#7-命名不是设计但命名会暴露设计) | **命名**：同一结构的 20 个名字，以及名字透露的信息 |
| [§8](#8-python-落地对照) | **Python 落地**：标准库里的 12 个真实例子 |
| [§9](#9-案例研究批处理产物的上传) | **案例研究**：`python -m ... --upload-file x.jsonl` 的完整拆解 |
| [§10](#10-自测清单) | **自测清单**：20 问 |
| [§11](#11-与本库其他文档的映射) | 与本库其他文档的映射 |

---

## 0. TL;DR

### 0.1 统一心智模型

```
┌─────────────────────────────────────────────────────────────┐
│  业务代码（永远只有一条直线）                                  │
│      logger.info("...")     ← 不关心去哪                     │
│      repo.save(entity)      ← 不关心存哪个库                 │
│      pool.submit(task)      ← 不关心谁执行                   │
└─────────────────────────────────────────────────────────────┘
              ▲                                    │
              │  依赖「契约」                        │  决策在装配期做出
              │                                    ▼
┌─────────────────────────────────────────────────────────────┐
│  装配期（cli.py / main.py / 容器启动脚本）                    │
│      logger.addHandler(FileHandler(...))                    │
│      repo = SqlAlchemyRepository(dsn)                       │
│      pool = ThreadPoolExecutor(max_workers=8)               │
└─────────────────────────────────────────────────────────────┘
              │
              ▼
┌─────────────────────────────────────────────────────────────┐
│  基础设施层（真正干脏活的地方）                                │
│      磁盘 I/O / TCP Socket / SQL 驱动 / 线程调度               │
└─────────────────────────────────────────────────────────────┘
```

**三层的职责边界是死的**：

| 层 | 允许知道 | 禁止知道 |
|:---|:---|:---|
| 业务层 | 契约（接口/协议） | 任何具体实现的类名 |
| 装配层 | **所有**具体实现 | 业务细节 |
| 基础设施层 | 自己的实现细节 | 业务语义 |

**违反信号**：业务层里出现 `if backend == "mysql":` → 决策没外置干净。

### 0.2 十句速查

1. **Handler 不是模式，是「决策外置」这一手法的实例。**
2. 名字会骗你，**结构不会**：`Handler` / `Adapter` / `Sink` / `Strategy` / `Backend` 是同一个骨架。
3. 只有 **1 个实现**时不要抽；有 **2 个真实实现**再考虑；到 **3 个**再抽象（Rule of Three）。
4. 抽象的收益不是"灵活"，是**可测**——能塞进假实现，是最硬的理由。
5. 每个抽象层都要能**用一句话说清契约**，说不清就是没想清楚。
6. 跨进程边界的抽象要额外付**序列化成本**，进程内的抽象基本免费。
7. 抽象层是**给变化点用的**，不是给"看起来专业"用的。
8. 装配期是**唯一**允许出现具体实现名字的地方。
9. 抽象会**增加调试难度**：栈变深、traceback 变长、心智模型要多背几个词。
10. **先内联，等第二个实现出现再抽**——过早抽象的返工成本远高于晚抽。
11. **进程内用接口，跨进程用数据契约**——后者的成本是序列化+落盘，换来可重放、可中途检查。
12. **CLI 参数就是装配层的表达形式**：`--upload-file` `--project` `--dry-run` 全是装配期决策。

---

## 1. 统一模型：所有这些抽象都在做同一件事

### 1.1 问题的形状

几乎所有「该抽一层」的直觉，背后都是同一个问题：

> **代码里有若干个"用哪个实现"的决策点，而它们的答案可能在运行期不同。**

| 场景 | 决策问题 | 决策发生的时间 |
|:---|:---|:---|
| 日志 | 这条日志去哪？ | 运行期（按环境） |
| 文件 | 读本地磁盘还是网络流？ | 部署期 |
| 网络 | 走哪个 HTTP 实现？ | 编译期，但需可替换 |
| 持久化 | 存 MySQL 还是 Mongo？ | 运行期 |
| 并发 | 谁执行？线程还是进程？ | 运行期（按负载） |
| 事件 | 状态变了通知谁？ | 运行期（订阅关系） |
| 依赖 | 谁来构造这些对象？ | 装配期 |

**关键洞察**：如果决策**硬编码在业务代码里**，它就无法在运行期改变——
要么改代码重新发布，要么写一堆 `if/else`。

**外置决策 = 把决策变成装配期的一个动作。**

### 1.2 外置之后发生了什么

```
外置前：                              外置后：

def process(order):                   def process(order):
    if cfg.env == "prod":                 logger.info("处理订单 %s", order.id)
        repo = MySqlRepo(cfg.dsn)        repo.save(order)
    else:
        repo = MockRepo()
    repo.save(order)

                        ↓

装配期：                            业务期：
def build(cfg):                     def process(order):
    repo = (MySqlRepo(cfg.dsn)       logger.info("处理订单 %s", order.id)
            if cfg.env == "prod"      repo.save(order)
            else MockRepo())
    return repo
```

外置之后：

- **业务代码只剩一条直线**，读代码时不用跳转
- **换一个实现不改业务代码**，只改装配那一行
- **业务代码可测**：塞一个 `MockRepo` 进去，不用起数据库
- **决策被集中**：所有"用哪个实现"的决定在一个地方，可以统一审计

### 1.3 三种外置的对象

这是本文最需要记住的一张表：

| 外置的是什么 | 手法 | 典型形态 |
|:---|:---|:---|
| **用哪个实现** | 策略 / 依赖注入 | Handler、Strategy、Adapter、Repository、Executor |
| **执行的骨架** | 模板方法 | `BaseXxx.execute()` 固定流程，钩子可变 |
| **谁来做这件事** | DI / 注册表 | Container、Registry、Factory、`@step` 插件 |

`logging.Handler` 属于第一类：`logger.info()` 是固定骨架，
"用哪个 handler" 是被外置的决策。

### 1.4 为什么这些名字看起来五花八门

因为**命名描述的是角色，不是结构**：

| 名字 | 它在生态里的角色 |
|:---|:---|
| Handler | 处理**事件**（日志、信号、消息） |
| Adapter | 转换**接口**（A 方 API → B 方 API） |
| Sink | 吞掉**数据**的终点（写入目标） |
| Strategy | 替换**算法** |
| Repository | 代理**持久化** |
| Driver | 封装**底层协议/驱动** |
| Client | 封装**对远端的调用** |
| Backend | 选择**实现方** |
| Policy | 决定**规则** |
| Middleware | 拦截**调用链** |
| Plugin | 运行时**插入**的扩展 |

**但骨架是同一个**：

```
契约（接口/协议/鸭子类型）
    +
一个可替换的实现
    +
装配期把实现塞进去
```

所以：**看到名字就要能还原结构**。不能还原，说明这个抽象设计得不清晰。

---

## 2. 组件谱系：按"它屏蔽了什么"分类

按名字分类会得到 GoF 模式目录（永远学不完）。按**它屏蔽了什么**分类，
能得到一个封闭的、可穷举的清单。

### 2.1 十一族组件全表

| # | 族 | 它屏蔽了什么 | 契约形态 | 典型实现 | 例子 |
|:--|:---|:---|:---|:---|:---|
| 1 | **事件出口** Event Sink | 事件被投递到哪 | `handle(event)` | `logging.Handler` | 日志、指标、告警 |
| 2 | **字节出口** Stream | 数据从哪来/到哪去 | `read/write/close` | `TextIOWrapper` | 文件、socket、内存缓冲 |
| 3 | **协议出口** Adapter/Client | 远端协议细节 | `request(spec) -> resp` | `requests.Session` | HTTP、gRPC、DB-API |
| 4 | **存储出口** Repository | 数据存在哪 | `save/find/delete` | `SqlAlchemyRepo` | ORM、DAO、Cache |
| 5 | **调度出口** Executor | 谁来执行、何时执行 | `submit(task) -> Future` | `ThreadPoolExecutor` | 线程池、进程池、队列 |
| 6 | **通知出口** Observer | 状态变了谁知道 | `subscribe(cb)` | `asyncio.Event`、Kafka consumer | 事件总线、信号、Watcher |
| 7 | **过滤出口** Middleware/Filter | 调用链要不要继续 | `call(next) -> result` | `AuthMiddleware` | 鉴权、限流、埋点 |
| 8 | **资源出口** Pool/Session | 资源怎么借还 | `acquire/release` | `Queue`、`pool.Queue` | 连接池、DB session |
| 9 | **构造出口** DI/Factory | 谁来造依赖 | `get(T) -> T` | Guice、FastAPI `Depends` | 依赖注入 |
| 10 | **扩展出口** Plugin/Registry | 运行时能加什么 | `register(name, fn)` | `@step` 插件表 | 插件、步骤、驱动 |
| 11 | **产物出口** Artifact | 数据被**跨进程**交付到哪 | `read/write(path)` | JSONL 文件、tar 包 | 流水线产物、日志归档 |

> **第 11 族（产物出口）与前 10 族的本质区别**：前 10 族都是**进程内**的接口调用——
> 调用方持有对象引用，直接调方法。第 11 族是**跨进程**的数据交付——
> 调用方**不持有引用**，双方只共享「文件路径 + 文件格式」这个契约。
> 抽象的代价从「一次函数调用」变成了「序列化 + 落盘 + 文件生命周期管理」，
> 但换来的是**进程独立、可重放、可中途检查**。

### 2.2 每族的共同结构

翻遍这十一族，会发现它们共享同一个四段式：

```
① 契约    —— 一组方法/协议，声明"能做什么"
② 实现    —— 具体做法的类（可多个）
③ 装配    —— 在装配期把某个实现绑定到契约上
④ 使用    —— 业务代码只对着契约编程
```

**这就是"可替换组件"的完整定义。** 少任何一段，这个组件就不成立：

| 缺失 | 后果 |
|:---|:---|
| 无契约 | 业务代码直接依赖实现类，换不动 |
| 无实现 | 只是空壳接口，没解决任何问题 |
| **无装配** | **业务代码里 new 出实现 → 决策仍在代码里，等于没抽象** |
| 无使用 | 抽象了但没用，白花成本 |

> **第 ③ 段是最容易漏的。** 很多"我用了策略模式"的代码其实是：
> 业务函数里 `if flag: strategy = A() else: strategy = B()`。
> 这只是把 `if` 换了個地方写，**决策点还在运行时**，没达到目的。

### 2.3 族与族之间的组合

真实系统里这些族是**叠加**的，不是并列的。

以 obflow 的日志为例：

```
第 1 族（事件出口）：CloudLoggingHandler   ← 屏蔽"写日志要调什么 API"
        │
        └─ 内含第 3 族（协议出口）：CloudLoggingAdapter
              │                             ← 屏蔽"Google SDK 怎么调"
              └─ 内含第 8 族（资源出口）：HTTP 连接池（SDK 内部）
```

组合的判定标准：**内层族的变化理由，与外层族的变化理由是否独立。**

- "写日志的格式变了" → 影响第 1 族内部，不影响第 3 族 → 可以独立
- "要换成别的日志后端" → 影响第 3 族 → 第 1 族不该感知

若两个变化理由纠缠在一起（比如"换后端"必须同时改 Handler 的 API），
说明**该合并成一个抽象**，不该分两层。

---

## 3. 三种基本形状及其组合

把所有组件谱系抽象到极致，只有三种基本形状。

### 3.1 形状一：包装（Wrap / Decorate）

```
调用方 ──▶ [Wrapper] ──▶ [被包装对象]
              └─ 在前后加东西（转换、计时、重试、缓存）
```

- **契约**：与被包装对象**相同**（所以可以层层套）
- **例子**：`io.BufferedReader` 包装 `RawIOBase`；重试装饰器套 HTTP client
- **判定**：你要加的是"**在原有行为之上**"，不是"**替代**"原有行为

### 3.2 形状二：委派（Delegate / Strategy）

```
调用方 ──▶ [抽象] ◀── 实现 A
              └──────◀── 实现 B     （装配期二选一）
```

- **契约**：调用方定义，实现方实现
- **例子**：`logging.Handler` 子类、`Repository` 实现、Executor 实现
- **判定**：你要加的是"**这一类事情的不同做法**"，做法之间互斥

### 3.3 形状三：拦截（Intercept / Middleware）

```
调用方 ──▶ [M1] ──▶ [M2] ──▶ [核心] ──▶ 返回
              │       │          ▲
              └─ 各自决定：继续往下 / 短路返回
```

- **契约**：`handle(next_ctx)`，能决定是否继续
- **例子**：WSGI middleware、gRPC interceptor、Spring AOP、Express middleware
- **判定**：你要加的是"**在调用前后横切**"，且**多个可以叠加**

### 3.4 组合速查

| 你想做的事 | 用哪个形状 | 典型写法 |
|:---|:---|:---|
| 给现有调用加计时/重试/缓存 | 包装 | `retry(session.get)` |
| 同一件事有几种互斥做法 | 委派 | `Handler` / `Repository` |
| 给所有调用统一加鉴权/限流/埋点 | 拦截 | `middleware` 链 |
| 想加的东西之间互不影响 | 分层族（§2.3） | Adapter 包 Adapter |

### 3.5 一个常见错误：把拦截当委派

拦截链里每个中间件**必须能决定继续还是短路**。
如果你的"中间件"只是做记录、必须无条件继续，那它不是拦截，
是**包装**——用错了形状，会导致链式调用变得比必要复杂。

---

## 4. 判据：什么时候该抽，什么时候不该抽

### 4.1 六条"该抽"

| # | 判据 | 为什么 | 怎么验 |
|:--|:---|:---|:---|
| J1 | **有 ≥2 个真实实现** | 只有一个实现时，抽象是纯成本 | 能说出第二个实现是什么吗？说不出就别抽 |
| J2 | **变化理由相互独立** | 否则该合成一个抽象 | 两种变化会不会同时发生？ |
| J3 | **契约能用一句话说清** | 说不清就是没想清楚 | 试着对同事讲清"它能做什么" |
| J4 | **业务代码里不再有实现选择分支** | 决策必须完全外置 | grep 业务层有没有 `if impl ==` |
| J5 | **能独立测试** | 最硬的理由：能塞假实现 | 能不能不启动真实依赖就测这一层？ |
| J6 | **抽取成本 < 收益** | 抽象有利息 | 见 §5 成本清单 |

### 4.2 六条"不该抽"

| # | 信号 | 后果 | 该做什么 |
|:--|:---|:---|:---|
| N1 | 只有 1 个实现，且不打算换 | 纯间接层，白花认知成本 | 先内联，等第二个 |
| N2 | 契约还在频繁变 | 抽象会跟着变，改了又改 | 等契约稳定再抽 |
| N3 | 抽象是为了"看起来专业" | 团队被迫学无用概念 | 问"它解决了什么具体问题" |
| N4 | 跨进程边界的抽象 | 要付序列化/网络成本 | 进程内能解决就别跨进程 |
| N5 | 抽象层比被抽象的代码还复杂 | 复杂度没减反增 | 简化契约，或不抽 |
| N6 | 只是想把长函数拆短 | 拆函数 ≠ 抽象 | 用普通函数拆分即可 |
| N7 | 进程内能解决却跨进程了 | 平白付序列化 + 落盘 + 一致性成本 | 确认真的需要进程隔离 |

> **N6 特别提醒**：很多人把"函数太长"当成"该抽一层"的信号。
> 但**拆成几个普通函数**和**引入可替换组件**是两件事。
> 前者只是组织代码，后者是引入一个**需要被理解、被替换、被测试的契约**。

### 4.3 决策树

```
这个"决策"在运行期真的会变吗？
├─ 否 → 用 if/else 或常量，不要抽象        (N1)
└─ 是
   ├─ 变化理由有多个且互相独立？
   │  ├─ 否 → 合并成一个抽象
   │  └─ 是 → 分层
   └─ 契约能一句话说清吗？
      ├─ 否 → 先把契约定下来，再抽           (J3)
      └─ 是 → 抽
         └─ 能用假实现独立测试吗？
            ├─ 能 → 抽（收益明确）           (J5)
            └─ 不能 → 谨慎，小范围抽
```

### 4.4 Rule of Three 的正确用法

**「抽两次」原则**（Rule of Three / 抽到第三次才抽象）：

| 出现次数 | 动作 |
|:--|:---|
| 第 1 次 | **直接写**，不加抽象 |
| 第 2 次 | **仍然直接写**，但开始忍受重复 |
| 第 3 次 | **此时抽象**，契约能反映三种实现的真实共性 |

**为什么不是"抽到第二次"**：第 2 次时你只见过 2 个实现，
抽象出来的契约往往只贴合前两个，第 3 个来了就得改契约——**抽象本身在漂移**。

**为什么不是"抽到第四次"**：等到第 4 次，重复已经扩散到多个文件，
抽取时改动面大、风险高。

### 4.5 判断"变化理由"的实操方法

问两个问题：

1. **谁会来改它？**（改 Handler 的人 vs 改 Repository 的人是不是同一批？）
2. **改它的频率差多少？**（一个每次发版都改，一个一年改一次）

如果两个实现由**不同的人、因不同的原因、在不同频率**下修改 → **该抽，且该分两层**。
如果总是同一批人同时改 → **合成一个抽象更省事**。

> 这就是为什么 §2.3 说"内层族与外层族的变化理由要独立"——
> **变化的归属者不同 → 该分层；相同 → 该合并。**

---

## 5. 代价：抽象不是免费的

### 5.1 六类成本

| 成本 | 表现 | 量化直觉 |
|:---|:---|:---|
| **间接层成本** | 读代码要跳 N 层才能找到实现 | 一次调用要读的文件数 ×N |
| **认知负荷成本** | 团队要额外学 N 个概念 | 每多一个接口，全员认知成本 ×N |
| **性能成本** | 虚调用、装箱、额外拷贝、跨进程序列化 | 进程内 ~ns 级；跨进程 ~ms 级 |
| **调试成本** | 栈变深、traceback 变长、问题定位要多跳 | 一个 bug 多花 10 分钟 × 多少层 |
| **测试成本** | 契约本身要测，实现也要测 | 双份测试 |
| **演进成本** | 契约是**公开承诺**，改它要考虑下游 | 契约变更 = 破坏性变更 |

### 5.2 最贵的一项：契约是承诺

这是抽象最容易被低估的成本。

**实现可以随便换，契约换不动。** 因为契约一旦公开，就是：
- 别人代码依赖的接口
- 别人测试断言的行为
- 别人文档里写的用法

所以：

```
抽象的收益 = 未来的替换自由 + 可测试性
抽象的代价 = 现在的理解成本 + 未来的修改成本
```

**收益在将来，代价在现在。** 这就是为什么过早抽象特别危险——
你付出的是**确定的当下成本**，换来的是**不确定的未来收益**。

### 5.3 一个反直觉的结论

> **抽象层数的最优值，通常比直觉少一层。**

直觉上"多抽一层更灵活"，但：
- 灵活性的收益只在**真的换实现时**兑现
- 理解成本是**立刻**兑现的

所以实践上，**先按直觉抽，然后每加一层都问："这一层的存在，能被具体场景证明吗？"**

---

## 6. 反模式清单

| # | 反模式 | 症状 | 对策 |
|:--|:---|:---|:---|
| A1 | **决策没外置** | 业务代码里 `if backend ==` | 把选择移到装配期 |
| A2 | **只有一个实现就抽** | 接口只有一个类在实现 | 内联，等第二个 |
| A3 | **上帝接口** | 一个接口 20 个方法 | 按调用场景拆分窄接口 |
| A4 | **泄漏实现细节** | 业务层 import 了具体实现类 | 契约只用协议/ABC |
| A5 | **抽象泄漏到上层** | 上层被迫理解下层实现 | 检查依赖方向 |
| A6 | **契约不稳定** | 抽象每周改一次 | 等契约稳定 |
| A7 | **中间件当包装用** | 链式调用却不能短路 | 改用正确形状 |
| A8 | **无实现的空接口** | 定义了接口但没人用 | 删掉，或补实现 |
| A9 | **隐式全局单例** | 到处能拿到全局 logger/连接池 | 显式注入，或至少显式构造点 |
| A10 | **装饰器地狱** | 5 层嵌套装饰器，读不懂 | 拆开，或用显式装配 |
| A11 | **跨进程过度抽象** | 每个字段都是复杂对象 | 进程边界用 DTO |
| A12 | **抽象层藏了副作用** | 以为无副作用其实有（写文件、发请求） | 副作用显式化，命名体现 |

### 6.1 A4 的具体形态：依赖倒置被误解

**错误**：

```python
from mylib.sql_repository import SqlRepository   # 业务层直接依赖实现

def save_order(order):
    SqlRepository(cfg.dsn).save(order)
```

**正确**：

```python
# 业务层只依赖契约
from mylib.repository import Repository          # 协议或 ABC

def save_order(order, repo: Repository):
    repo.save(order)

# 装配层做决定
repo = SqlRepository(cfg.dsn)
```

注意：**两段代码都需要，但角色不同**。业务层那段是"用契约"，
装配层那段是"用实现"。**把两段混在一起，就等于没抽象。**

---

## 7. 命名不是设计，但命名会暴露设计

### 7.1 同一结构的 20 个名字

围绕"把决策外置"这同一个骨架，生态里出现了大量名字：

```
Handler      Sink        Adapter      Strategy    Policy
Backend      Driver      Client       Gateway     Port
Adapter      Facade      Repository   DAO         Store
Executor     Worker      Pool         Session     Context Manager
Observer     Listener    Subscriber   Publisher   Broker
Middleware   Filter      Interceptor  Decorator   Wrapper
Plugin       Registry    Extension    Provider    Factory
```

### 7.2 名字透露的信息

| 名字成分 | 通常暗示 | 例外 |
|:---|:---|:---|
| `Handler` / `Listener` / `Observer` | 处理**事件**，被动接收 | `logging.Handler` 确实是事件 |
| `Adapter` | **转换**接口形态 | `Adapter` 有时不转换，只是包一层 |
| `Client` | 主动**调用远端** | |
| `Driver` | 封装**最底层协议** | |
| `Repository` | 代理**持久化** | |
| `Executor` / `Pool` | 管**并发执行** | |
| `Middleware` / `Filter` | **横切**调用链 | |
| `Strategy` / `Policy` | 可替换的**算法/规则** | |
| `Factory` / `Provider` | 负责**构造** | |
| `Plugin` / `Extension` | **运行期插入** | |
| `Context Manager` | 管**资源生命周期** | |

### 7.3 读陌生代码的三步法

看到一个陌生的 `XxxHandler` / `XxxAdapter`，用三问还原结构：

1. **它的契约是什么？** → 找基类/协议/鸭子类型，看方法签名
2. **谁在装配期创建它？** → `grep "Xxx("` 找到 new 的地方，那里就是决策点
3. **业务代码怎么用？** → `grep "\.handle("` 看调用点

**找到"创建它的地方"和"使用它的地方"，这个抽象就完全透明了。**
这比读十个类的定义都快。

---

## 8. Python 落地对照

### 8.1 标准库里的真实例子

| 组件 | 位置 | 属于哪一族 | 契约 |
|:---|:---|:---|:---|
| `logging.Handler` | `logging` | 事件出口 | `emit(record)` |
| `logging.Filter` | `logging` | 拦截 | `filter(record) -> bool` |
| `TextIOWrapper` | `io` | 字节出口 | `read/write/close` |
| `contextlib.contextmanager` | `contextlib` | 资源出口 | `__enter__` / `__exit__` |
| `contextlib.ExitStack` | `contextlib` | 资源出口（组合） | 动态管理多个资源 |
| `concurrent.futures.Executor` | `concurrent.futures` | 调度出口 | `submit(fn, *a) -> Future` |
| `asyncio` Task/Queue | `asyncio` | 调度 + 通知 | `create_task` / `put` / `get` |
| `json` / `pickle` | 标准库 | 策略（序列化） | `dumps/loads` |
| `functools.lru_cache` | `functools` | 策略（缓存） | 装饰器，`maxsize` 可调 |
| `functools.singledispatch` | `functools` | 委派（按类型分派） | `@register` 分发表 |
| `abc.ABC` | `abc` | 契约（命名子类型） | `@abstractmethod` |
| `typing.Protocol` | `typing` | 契约（结构子类型） | 运行时 `isinstance` 可检查 |
| `os.PathLike` | `os` | 协议 | `__fspath__` |
| 迭代器协议 | 全局 | 协议 | `__iter__` / `__next__` |
| 上下文管理协议 | 全局 | 协议 | `__enter__` / `__exit__` |

### 8.2 `Protocol` vs `ABC`：Python 里最该知道的两个选择

```python
# ABC：命名子类型 —— 必须继承
from abc import ABC, abstractmethod

class Repository(ABC):
    @abstractmethod
    def save(self, entity) -> None: ...

class SqlRepository(Repository):    # 必须继承
    ...

# Protocol：结构子类型 —— 不用继承，形状对了就行
from typing import Protocol

class Repository(Protocol):
    def save(self, entity) -> None: ...

class SqlRepository:                  # 不继承任何东西
    def save(self, entity) -> None: ...
```

| | ABC | Protocol |
|:---|:---|:---|
| 继承要求 | 必须 | 不需要 |
| 依赖方向 | 实现 → 契约（编译期耦合） | 双向都行（**真正的依赖倒置**） |
| 运行时检查 | `isinstance` 靠 `__subclasshook__` | `isinstance` 直接支持（需 `@runtime_checkable`） |
| 适合 | 框架要**掌控**实现方 | 框架要**接纳**外部实现 |

**实践建议**：库/框架对外暴露的契约优先用 `Protocol`——
它不会强迫用户继承你的基类，是真正的"面向接口而非面向实现"。

### 8.3 `singledispatch` —— 决策外置的函数版

```python
from functools import singledispatch

@singledispatch
def render(obj):          # 默认策略
    return str(obj)

@render.register
def _(obj: bytes):        # 按类型注册策略
    return obj.decode()

@render.register
def _(obj: datetime):
    return obj.isoformat()
```

**新实现的接入方式是「注册」而不是「改核心」**——
这正是 `obflow` 的 `@step` 装饰器做的事：

```python
@step("onboarding", desc="...", order=30)
def run(ctx): ...
```

两者是同一个模式：**把"用哪个实现"的决定，从代码分支挪到注册表。**

### 8.4 `lru_cache` —— 带参数的策略

```python
@lru_cache(maxsize=128)
def get_secret(name): ...
```

同一个函数，靠 `maxsize` 参数在"缓存 / 不缓存 / 缓存多大"之间切换。
**策略被做成了配置项，而不是代码分支。**

### 8.5 上下文管理器 —— 资源生命周期的契约

```python
with open(path) as f:      # 契约：__enter__ / __exit__
    data = f.read()
# 无论是否抛异常，__exit__ 都会被调用 → 文件一定被关
```

**要点**：`__exit__` 保证异常路径下资源也释放。
这就是为什么资源管理值得一个协议，而不是"记得手动 close"。

### 8.6 一个完整的组合示例

把 §2.3 的族叠加写成真实代码：

```python
# ── 契约层（族 1：事件出口）──
class Handler:
    def handle(self, record: dict) -> None: ...

# ── 委派实现（族 1 的实现）──
class CloudHandler(Handler):
    def __init__(self, client):        # ← 依赖注入进来的协议端口
        self._client = client          #    族 3：协议出口
    def handle(self, record):
        self._client.write([record])   #    只依赖契约，不依赖具体 SDK

# ── 装配层（族 3：协议出口 + 装配决策）──
def build_handler(project_id: str) -> Handler:
    from google.cloud import logging as gl   # ← 延迟 import，装配期才决定用哪个
    client = gl.Client(project=project_id)
    return CloudHandler(client)

# ── 业务层（只依赖契约）──
def emit(logger, record):
    logger.info(record["msg"])      # 不知道 handler 是谁
```

**注意 `build_handler` 里的延迟 import**：
它让"用不用 GCP SDK"这个决策**只存在于装配期**，
业务层和契约层完全不依赖 GCP SDK——**这才是依赖倒置的完整形态**。

---

## 9. 案例研究：批处理产物的上传

> **案例命令**（来自一个真实的发布流水线工具）：
>
> ```bash
> python -m common.utils.cloud_logging --upload-file ../release-logs/YOUR_RELEASE_UUID.jsonl
> ```
>
> 一眼看过去只是"上传个文件"。拆开看，它把 §1 的统一模型、
> §2 的十一族组件、§3 的三种形状、§4 的判据**全部用了一遍**。

### 9.1 先把命令读成结构

```
python -m common.utils.cloud_logging --upload-file ../release-logs/<UUID>.jsonl
  │      │       │                    │              │                    │
  │      │       │                    │              │                    └── 产物寻址：UUID 命名
  │      │       │                    │              └── 装配期决策：本次用哪个文件
  │      │       │                    └── 契约：上传接口（--upload-file）
  │      │       └── 模块入口：共享工具层
  │      └── 共享层：common.utils（无业务语义）
  └── 解释器
```

**四个可拆解的抽象点**，逐个对应本文的族：

| 命令成分 | 抽象 | 属于哪一族 |
|:---|:---|:---|
| `-m common.utils.cloud_logging` | 模块化工具入口 + 共享层 | §2 族 9/10 的组织形态 |
| `--upload-file <path>` | **契约端口**：参数即装配决策 | §1.3「装配期决策」 |
| `.jsonl` 文件格式 | **规范化表示**：跨进程的数据契约 | §2 族 11 产物出口 |
| `<RELEASE_UUID>` 命名 | **显式寻址**：产物的身份 | §2 族 11 |

### 9.2 逐层拆解

#### ① 共享层：`common/utils/`

`common/` 这个目录名本身就在声明一个设计意图：

> **它被放在"任何项目都能引用"的位置，因此不允许含任何业务语义。**

判断准则（两条都满足才进 `common/`）：

- **无业务语义** —— 只提供能力（读文件、传日志、算 hash），不含"建 secret / 发工单"这类业务
- **被 ≥2 处使用** —— 只用一次的东西放公共包是负债

`utils/cloud_logging.py` 提供的是**能力**："把一批日志条目送进 Cloud Logging"。
它不知道什么是"release"，也不知道谁在调用它。

#### ② 模块化工具入口：`-m`

`-m` 不是"找到文件当脚本跑"，它有一组自己的语义（实测，Python 3.15）：

| | `python -m pkg.mod` | `python pkg/mod.py` |
|:---|:---|:---|
| `__package__` | `pkg` | `None` |
| `sys.path[0]` | **CWD** | 脚本所在目录 |
| 相对导入 `from . import x` | ✅ | ❌ 报错 |

**对工具作者的三条实际影响**：

1. **必须在项目根目录执行**——`-m` 把 CWD 放进 `sys.path[0]`，换个目录就
   `ModuleNotFoundError: No module named 'common'`。
   （要跨目录用，得靠 `PYTHONPATH` 或把包装成 `console_scripts` 安装进环境。）
2. **模块内可以用相对导入**——直接跑脚本则不行（`__package__` 是 `None`）。
3. **`if __name__ == "__main__":` 守卫在两种方式下都成立**——
   `-m` 是以 `__main__` 的身份执行模块。

> 详细的 `-m` vs 脚本入口 vs `console_scripts` 对比，见
> [PYTHON-LOGGING-FLOW.md §2.7](../gcp/security/secret-manager/ob/PYTHON-LOGGING-FLOW.md)。

#### ③ 装配期决策：`--upload-file`

**命令行参数就是"装配层"的表达形式。** 这一条很关键：

```
--upload-file A.jsonl    ← 决策在装配期做出（命令行）
--project example-proj   ← 决策在装配期做出（命令行）
--dry-run                ← 决策在装配期做出（命令行）
```

业务逻辑（读文件 → 分批 → 写日志）里**没有任何一个 `if` 在选择实现**。
所有分支都在读参数时就已经确定。

对照反模式（§6 的 A1）：

```python
# ✗ 决策还在运行时
def upload():
    if project == "prod":
        client = CloudClient(prod_project)
    else:
        client = CloudClient(test_project)

# ✓ 决策在装配期
def main(argv):
    args = parse(argv)
    client = CloudClient(args.project)      # ← 装配层
    upload(client, args.upload_file)        # ← 业务层，只认契约
```

#### ④ 跨进程契约：JSONL 文件

这是本案例**最有价值的一块**。`release-logs/<UUID>.jsonl` 是**另一个进程产出的**，
本进程只是消费它。双方**不共享内存，只共享"文件格式"这个契约**。

**JSONL 为什么是好选择**（每条一行一个 JSON 对象）：

| 性质 | 好处 |
|:---|:---|
| **可追加** | 生产者可以边跑边写，不需要最后再拼装 |
| **可流式读** | 消费端可以边读边传，不必全部载入内存 |
| **可容错** | 某一行坏了，跳过即可，不影响其余 |
| **可 grep** | `grep '"step":"deploy"' x.jsonl` 直接查 |
| **天然批处理单元** | 一行 = 一条日志 = 一个 Cloud Logging entry |

**这正是"规范化表示"（规范表示）的典型形态**：
一个格式同时满足生产者、消费者、人类排查三方。

对照 §1 的统一模型：**进程内的抽象是"接口调用"，跨进程的抽象是"数据契约"**。
前者的成本是一次函数调用，后者的成本是序列化 + 落盘 + 生命周期管理——
但换来的是**进程独立、可重放、可中途检查**。

> **代价也是真的**：文件会 stale（生产者和消费者看到的可能是不同时间的快照）、
> 需要清理策略、传错了参数就传了错的文件。
> 这些代价在 §5「抽象不是免费的」里有对应条目。

#### ⑤ 显式寻址：`<RELEASE_UUID>`

文件名不是 `latest.jsonl` 或 `today.log`，而是**发布 UUID**。这带来：

- **产物有身份** —— 可以按 release 精确检索、精确重传、精确删除
- **幂等的基础** —— 同一个 UUID 重复上传，是"同一件事做两次"，
  可以按 UUID 去重；换成时间戳就做不到
- **可并行** —— 多个 release 同时产出，文件名不冲突

> 这条对应 [software-engineering-concept-map.md](./software-engineering-concept-map.md) 里的
> 「显式寻址 → 幂等 → 去重」这条链：**没有显式寻址，后两者都无从谈起。**

### 9.3 装配后的完整骨架

把上面五点拼起来，就是一个标准的分层实现：

```python
# ── 族 11：产物出口（跨进程契约）──
def read_jsonl(path):
    """逐行读，每行一个 JSON 对象。坏行跳过，不影响其余。"""
    records = []
    with open(path, "r", encoding="utf-8") as f:
        for lineno, line in enumerate(f, 1):
            line = line.strip()
            if not line:
                continue
            try:
                records.append(json.loads(line))
            except ValueError as e:
                print("跳过第 %d 行: %s" % (lineno, e), file=sys.stderr)
    return records


# ── 族 3：协议端口（只用契约，不依赖具体 SDK）──
class LogSink:
    """契约：能批量写日志条目就行。"""
    def write_entries(self, entries, log_name) -> None: ...


class SdkSink(LogSink):                 # 实现 A：真实 SDK
    def __init__(self, client): self._c = client
    def write_entries(self, entries, log_name):
        self._c.logging_api.write_entries(entries=entries, log_name=log_name)


class DryRunSink(LogSink):             # 实现 B：假实现（dry-run 用）
    def write_entries(self, entries, log_name):
        print("  [dry-run] log=%s 批次 %d 条" % (log_name, len(entries)))


# ── 族 1：事件出口（分批策略）──
def upload(records, sink: LogSink, log_name, batch_size):
    written = 0
    for i in range(0, len(records), batch_size):
        batch = records[i:i + batch_size]
        sink.write_entries(entries=batch, log_name=log_name)
        written += len(batch)
    return written


# ── 装配层：所有决策在这里做出 ──
def main(argv=None):
    args = parse_args(argv)                  # 契约：命令行参数

    if args.dry_run:
        sink = DryRunSink()                  # 决策 1：哪个实现
    else:
        sink = SdkSink(_make_client(args.project))   # 决策 2：哪个后端

    records = read_jsonl(args.upload_file)   # 决策 3：哪个产物
    n = upload(records, sink, args.log_name, args.batch_size)
    print("已提交 %d 条" % n)
    return 0
```

**逐条对照本文的主张**：

| 本文章节 | 在这个案例里的体现 |
|:---|:---|
| §1 决策外置 | `--project` / `--upload-file` / `--dry-run` 全在装配期决定 |
| §2 族 11 产物出口 | JSONL 文件 = 跨进程契约 |
| §2 族 3 协议端口 | `LogSink` 契约 + `SdkSink` / `DryRunSink` 两个实现 |
| §3 形状二（委派） | `LogSink` 的两个实现互斥，装配期二选一 |
| §4 J5 可测试 | `DryRunSink` 就是假实现，**不需要任何凭据就能跑通全流程** |
| §5 抽象有代价 | 序列化 + 落盘 + 文件 stale + 清理策略 |
| §6 A1 决策没外置 | 反例：`if project == "prod"` 写在业务函数里 |

### 9.4 这个案例教会的三件事

**① 工具类模块更适合用 `-m` 而不是脚本**

`main.py` 隐含"我是这个应用的唯一入口"；`-m` 隐含"我是众多工具之一"。
后者可以放进任何项目的 `common/` 里被复用，前者不行。

**② `--dry-run` 是抽象带来的免费红利**

因为"用哪个实现"被外置了，加一个假实现几乎零成本。
**抽象最主要的经济理由不是"灵活"，是"可测"。**（§4 J5）

**③ 跨进程交付时，抽象的形态从"接口"变成"数据契约"**

进程内用接口，跨进程用**格式 + 寻址**。
选 JSONL 还是 Parquet 还是 tar，决定的是"谁能读、多大、能不能追加"——
**这个决策比"用什么 SDK 上传"重要得多**，因为它决定了 producer 和 consumer 能否解耦演进。

### 9.5 一个可直接套用的检查清单

审视任何一个"上传/导入/归档"工具，问这五个问题：

1. **产物的格式是什么？** 是不是规范化表示（可追加 / 可流式 / 可容错）？
2. **产物有没有身份？** 文件名是 UUID 还是 `latest`？能不能按它去重和重传？
3. **有没有假实现？** 能不能在无凭据、无网络的情况下跑通全流程？
4. **所有决策是不是都在 `main()` 里？** 业务函数里有没有 `if impl ==`？
5. **跨进程契约和进程内契约有没有搞混？** 该用接口的地方用了文件，会平白付出序列化成本。

---

## 10. 自测清单

评审或自查时逐条问：

**关于决策**
1. 这个抽象外置的是哪个决策？能用一句话说清吗？
2. 决策点是否**完全**在装配期？业务层还有没有 `if impl ==`？
3. 装配点在哪里（哪个文件、哪个函数）？

**关于契约**
4. 契约的方法能一句话说清"能做什么"吗？
5. 契约是否泄漏了实现细节（返回了具体实现类的对象）？
6. 契约现在稳定吗？还是每周都在改？

**关于必要性**
7. 现在有几个**真实**实现？（只有一个就别抽）
8. 我能用一个假实现替换它，独立测这一层吗？
9. 抽象这层的成本（读代码要跳几层）值得吗？

**关于组合**
10. 这层抽象和其他层的变化理由独立吗？
11. 谁会来改它？和改相邻层的人是同一批吗？

**关于实现**
12. 有没有泄漏实现细节到上层？
13. 契约有多个方法时，是否该按调用场景拆成窄接口？
14. 这层抽象有没有藏副作用（写文件、发请求）？

**关于演进**
15. 换实现时，要改几处？（理想：1 处）
16. 契约变更算不算破坏性变更？如果算，是被设计成这样的吗？
17. 有没有第二个实现正在来的路上？（有的话现在就抽）

**关于反面**
18. 这个抽象是为了解决具体问题，还是为了"看起来专业"？
19. 如果删掉这层，直接内联，会不会更清楚？（有时答案是"会"）
20. 这层是不是在解决"函数太长"的问题？（那用普通函数拆分就行）

---

## 11. 与本库其他文档的映射

| 主题 | 文档 |
|:---|:---|
| **本文的上位关系**：系统性质清单（幂等、原子、可测、可演进——这些性质怎么由抽象机制保障） | [software-properties.md](./software-properties.md) |
| **概念地图**：抽象机制在整体概念体系中的位置 | [software-engineering-concept-map.md](./software-engineering-concept-map.md) |
| **本目录总览**（本文属于"方法论"一节） | [develop-mindmap.md](./develop-mindmap.md) |
| **依赖倒置的具体落地**：门禁服务的 Go 工程实践（接口/实现分离、契约测试） | [git-apps/13-cr-check-go-design.md](../gcp/platform/gitops/argocd-topics/git-apps/13-cr-check-go-design.md) |
| **插件式扩展**：K8s 准入控制（Webhook → 校验 → 放行/拒绝，即拦截形状） | [OPA-Gatekeeper/](../OPA-Gatekeeper/) |
| **策略模式在配置层的落地**：ConfigMap 适配（同一个契约、两套实现） | [go/docs/platform-configmap-adapter.md](./go/docs/platform-configmap-adapter.md) |
| **重试/超时/熔断**：把可靠性策略做成可替换组件 | [gcp/network/glb/glb-retry-timeout.md](../gcp/network/glb/glb-retry-timeout.md) |
| **HTTP 客户端的适配与重试** | [java/java-core/java-post.md](./java/java-core/java-post.md) |
| **可测性作为抽象收益的证据**：分层测试与故障注入 | [develop-process/test/README.md](./develop-process/test/README.md) |
| **本文的活体例子**：obflow 框架（Handler/Adapter/Repository/插件注册表） | [gcp/security/secret-manager/ob/ARCHITECTURE.md](../gcp/security/secret-manager/ob/ARCHITECTURE.md) |
| **日志三路分发的完整机制**（Handler 形态的详解） | [gcp/security/secret-manager/ob/PYTHON-LOGGING-FLOW.md](../gcp/security/secret-manager/ob/PYTHON-LOGGING-FLOW.md) |
| **模块入口 `-m` 的完整语义**（本文 §9.3 的 `-m` 部分展开） | [gcp/security/secret-manager/ob/PYTHON-LOGGING-FLOW.md §2.7](../gcp/security/secret-manager/ob/PYTHON-LOGGING-FLOW.md) |
| **跨进程产物契约的另一个实例**：CI/CD 流水线的产物与门禁 | [gcp/platform/gitops/argocd-topics/git-apps/13-cr-check-go-design.md](../gcp/platform/gitops/argocd-topics/git-apps/13-cr-check-go-design.md) |

---

## 附录 A：一句话速查

```
统一      所有这些抽象 = 把「用哪个实现」的决策从代码搬到装配期
三段      契约 + 实现 + 装配（缺装配 = 白抽）
三形状    包装（加行为）/ 委派（换做法）/ 拦截（横切链）
跨进程    进程内=接口调用（一次函数调用）｜跨进程=数据契约（序列化+落盘，换来可重放）
十一族    事件·字节·协议·存储·调度·通知·过滤·资源·构造·扩展·产物
该抽      2 个真实实现 + 变化理由独立 + 契约一句话说得清 + 能塞假实现测
不该抽    只有 1 个实现 / 契约还在变 / 跨进程（付序列化）/ 只是想拆长函数
时机      抽两次：第 1 次直接写，第 2 次仍直接写，第 3 次才抽象
成本      契约是承诺 = 未来的修改成本；收益在未来，成本在现在
透明化    找到「谁创建它」+「谁使用它」→ 这个抽象就完全透明
```

## 附录 B：阅读本库其它文档时的对照用法

| 你正在读 | 本文对应概念 |
|:---|:---|
| `software-properties.md` 的「可测性」 | J5（能塞假实现）= 抽象最主要的经济理由 |
| `software-properties.md` 的「可演进」 | §1.2 决策外置 = 可演进的结构性前提 |
| `software-properties.md` 的「失败姿态」 | §2.1 族 7 过滤出口（熔断/限流是拦截形状） |
| `software-engineering-concept-map.md` 的「边界规则」 | 族 4/族 7（Repository/Middleware 就是边界规则的代码形态） |
| `software-engineering-concept-map.md` 的「单一事实源」 | §2.1 族 4：Repository 保证"只有一处知道数据在哪" |
| `PYTHON-LOGGING-FLOW.md` 的三阶段 | 本文 §1 的具体化：导入期=准备，装配期=接线，运行期=干活 |
| `PYTHON-LOGGING-FLOW.md` §2.7 的三种入口形态 | 本文 §9.3：`main.py`（应用总开关）vs `-m`（可复用工具）vs `console_scripts`（对外发布） |
