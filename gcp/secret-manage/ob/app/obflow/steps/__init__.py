"""
步骤注册表（plugin registry）。

「可插拔步骤」的机制：
  1. 每个步骤是一个独立模块，导出一个 `run(ctx)` 函数；
  2. 模块被导入时用 @step("name") 装饰器把自己注册进全局表；
  3. CLI 只认识这张表 —— 新增一个步骤 = 加一个文件 + 一行 import，
     不用改 runner 的任何逻辑。

分工的边界（这就是你说的「某人负责一个模块」）：
  * 改步骤逻辑     → 只动 steps/xxx.py
  * 改外部系统调用 → 只动 adapters/
  * 改日志行为     → 只动 logging_setup.py
  * 改流程编排     → 只动 cli.py 的 STEP_ORDER
"""

import importlib
import os
import pkgutil

# name → {"name", "desc", "func", "module"}
REGISTRY = {}


def step(name, desc="", requires_auth=False, order=100):
    """
    步骤装饰器。

    name:        步骤名（CLI --only 用）
    desc:        一句话说明
    requires_auth: 是否要求已有 ADC（有的话前置检查，缺凭据直接失败）
    order:       默认执行顺序（小的先跑）
    """

    def deco(fn):
        REGISTRY[name] = {
            "name": name,
            "desc": desc or (fn.__doc__ or "").strip().split("\n")[0],
            "func": fn,
            "module": fn.__module__,
            "requires_auth": requires_auth,
            "order": order,
        }
        return fn

    return deco


def load_all():
    """导入 steps/ 下所有模块，触发注册。"""
    here = os.path.dirname(os.path.abspath(__file__))
    for _, modname, _ in pkgutil.iter_modules([here]):
        if modname.startswith("_"):
            continue
        importlib.import_module("{}.{}".format(__name__, modname))
    return REGISTRY


def get(name):
    return REGISTRY.get(name)


def ordered():
    """按 order 排序的步骤列表。"""
    return sorted(REGISTRY.values(), key=lambda s: (s["order"], s["name"]))


def describe():
    out = []
    for s in ordered():
        out.append({
            "name": s["name"],
            "desc": s["desc"],
            "module": s["module"],
            "requiresAuth": s["requires_auth"],
            "order": s["order"],
        })
    return out
