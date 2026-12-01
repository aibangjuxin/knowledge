#!/usr/bin/env python3
"""
trace_lifecycle.py —— 把「Python 模块的加载与执行生命周期」变成可见输出。

回答一个具体问题：
    「我 import 了一个模块，它就已经在工作了吗？」

答案：**不是**。分三个阶段：

    ① 导入期（import）
       Python 读取 .py 源码 → 编译成 code object → **执行模块顶层代码**
       → 模块里的 def 只是「定义」了函数，此时函数体一行都没跑
       → 模块顶层真正执行的东西才会产生副作用（比如 @step 装饰器注册）

    ② 装配期（装配）
       业务代码调用 build_logger() → logger 上挂 handler
       ★ 在这之前调 log.info()，日志无处可去（没有任何 handler 接收）

    ③ 运行期（调用）
       业务代码真的调用了某个函数 → 函数体执行 → 里面调 log.info()
       → LogRecord → 遍历 handler → 各路输出

所以：
    import ≠ 干活      import 只是「把函数准备好」
    装配 ≠ 干活        装配只是「把日志的管道准备好」
    真的调用函数      这才叫「干活」，日志此时才产生

用法：
    python3 tools/trace_lifecycle.py            # 打印完整生命周期时间线
    python3 tools/trace_lifecycle.py --imports  # 只看导入顺序
"""

import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
APP_DIR = os.path.dirname(HERE)
sys.path.insert(0, APP_DIR)

# 记录时间线：(阶段, 事件, 详情)
TIMELINE = []
T0 = time.time()


def mark(phase, event, detail=""):
    TIMELINE.append((phase, event, detail, (time.time() - T0) * 1000))


# ================================================================
# 第一部分：装一个 import 追踪钩子
# ================================================================

class ImportTracer:
    """
    挂在 sys.meta_path 上，拦截每一次模块加载。

    挂在最前面（insert(0)）意味着「每次 import 都会先经过我」，
    于是能按真实发生顺序记录导入链。
    """

    def __init__(self):
        self.depth = 0
        self.stack = []

    def find_module(self, fullname, path=None):  # py2 兼容，py3 走 find_spec
        return None

    def find_spec(self, fullname, path=None, target=None):
        if not fullname.startswith("obflow"):
            return None  # 只关心自己的包，其余交给默认机制
        mark("IMPORT", "开始加载", fullname)
        self.depth += 1
        self.stack.append(fullname)
        return None  # 返回 None = 交回默认加载逻辑

    def load_module(self, fullname):  # 旧协议，这里不用
        return None


def install_tracer():
    tracer = ImportTracer()
    sys.meta_path.insert(0, tracer)
    return tracer


# ================================================================
# 第二部分：演示三个阶段
# ================================================================

def demo():
    from obflow.logging_setup import build_logger, close_handlers
    from obflow.errors import ObflowError

    print("=" * 78)
    print(" Python 模块加载与日志流转 —— 生命周期演示")
    print("=" * 78)
    print()

    # ---------------------------------------------------------------
    print("【阶段 0】还没有 logger —— 日志无处可去")
    print("-" * 78)
    import logging

    bare = logging.getLogger("demo-bare")
    bare.info("这行日志会去哪？→ 没有任何 handler，只能被 root logger 接管或直接丢弃")
    print("  logger.handlers =", bare.handlers)
    print("  → 结论：装配前调 log.info() 是无效的（除非 root 上有 handler）")
    print()

    # ---------------------------------------------------------------
    print("【阶段 1】import —— 模块体执行，但函数还没被调用")
    print("-" * 78)
    tracer = install_tracer()
    mark("IMPORT", "开始 import obflow.cli", "")

    import obflow.cli as cli_mod

    mark("IMPORT", "import 完成", "obflow.cli")
    print("  已导入 obflow.cli")
    print("  cli_mod.main           →", cli_mod.main)
    print("  → 这是「函数对象」，存在了，但函数体一行都没执行")
    print()

    # 证明「import 一个包」不等于「包里的子模块都被加载了」
    from obflow.steps import REGISTRY, load_all

    print("  import 刚完成时的注册表：")
    print("    REGISTRY =", REGISTRY)
    print("    → 注意！此时是空的。")
    print("    → 因为 obflow/steps/ 下每个步骤是独立模块，")
    print("      只有被显式加载后，其中的 @step 装饰器才会执行。")
    print()

    print("  显式调用 load_all()（cli.py 在 run 时会做这件事）：")
    mark("IMPORT", "调用 load_all()", "")
    load_all()
    mark("IMPORT", "load_all() 完成", "")
    for name in sorted(REGISTRY):
        print("    - {:<16} module={}".format(name, REGISTRY[name]["module"]))
    print("  → 这些条目是 load_all() 触发各步骤模块 import 时，")
    print("    由 @step 装饰器写入的（import 期的副作用）")
    print("  → 但每个步骤的业务逻辑（函数体）仍然一行都没跑")
    print()

    # ---------------------------------------------------------------
    print("【阶段 2】装配 —— 给 logger 挂上 handler")
    print("-" * 78)
    logger, handlers = build_logger(
        name="demo",
        verbose=True,
        log_file=os.path.join("/tmp", "obflow-trace-demo.log"),
    )
    mark("ASSEMBLE", "build_logger() 完成", "{} 个 handler".format(len(handlers)))
    print("  handlers:")
    for h in handlers:
        print("    - {}".format(type(h).__name__))
    print("  → 从这一刻起，logger.info() 才有去处")
    print()

    logger.info("装配后调用的日志 → 现在会真的打印出来了")
    print()

    # ---------------------------------------------------------------
    print("【阶段 3】运行期 —— 真的调用函数，函数体才执行")
    print("-" * 78)

    # 造一个最小步骤函数，走真实的 step 装饰器
    from obflow.steps import step

    @step("demo-step", desc="演示步骤", order=999)
    def demo_step(ctx):
        """演示：一个真正被调用的步骤函数。"""
        logger.info("  ↑ 这行来自 demo_step() 函数体内部")
        logger.info("  ↑ 函数被调用了，函数体才开始执行")
        return 0

    print("  已注册 demo_step，此时它还没被调用过")
    mark("RUN", "调用 demo_step()", "")
    demo_step(None)
    mark("RUN", "demo_step() 返回", "")
    print()
    print("  → 只有到了这一步，函数体才执行，日志才真正产生")
    print()

    # ---------------------------------------------------------------
    print("【阶段 4】日志的三路分发")
    print("-" * 78)
    logger.info("这行日志会同时走三个去处：stdout / 本地文件 / Cloud Logging(队列)")
    print("  stdout           : 上面这行")
    print("  本地文件         : {}".format(os.path.join("/tmp", "obflow-trace-demo.log")))
    print("  Cloud Logging    : 入队 → 后台线程批量提交（本机没 ADC 时不会挂上）")
    print()

    close_handlers(logger)
    print("  已 close_handlers() → flush 残余日志")
    print()

    # ---------------------------------------------------------------
    print("【导入顺序时间线】")
    print("-" * 78)
    print("  {:<10} {:<8} {:<52} {}".format("阶段", "耗时ms", "事件", "详情"))
    for phase, event, detail, ms in TIMELINE:
        print("  {:<10} {:<8.2f} {:<52} {}".format(phase, ms, event, detail))
    print()

    # ---------------------------------------------------------------
    print("【sys.modules 里的 obflow 模块】")
    print("-" * 78)
    for name in sorted(k for k in sys.modules if k.startswith("obflow")):
        mod = sys.modules[name]
        has_main = hasattr(mod, "__main__")
        print("  {:<42} {}".format(name, "(已完全初始化)" if has_main else ""))
    print()
    print("=" * 78)


if __name__ == "__main__":
    demo()
