#!/usr/bin/env python3
"""
main.py —— 统一入口（薄壳）。

真正的逻辑都在 obflow/ 包里：

    obflow/config.py         配置（文件 + 环境变量覆盖）
    obflow/logging_setup.py  日志（控制台 / 本地文件 / Cloud Logging 流式）
    obflow/context.py        运行上下文（步骤间共享状态）
    obflow/adapters/         外部系统适配器（gcloud / SM / CR API / 日志 API）
    obflow/steps/            可插拔步骤，一个文件一个功能，自注册
    obflow/cli.py            编排

用法：
    python3 main.py steps                      # 列出所有步骤
    python3 main.py run --config-dir ./config  # 跑全部步骤
    python3 main.py run --only auth            # 只做 gcloud 登录（交互式）
    python3 main.py run --dry-run -v           # 演练
    python3 main.py env                       # 打印解析后的配置

退出码：0 成功 / 1 异常 / 2 配置错 / 3 认证失败 / 4 校验不通过 / 130 中断

旧版「子进程调脚本」的实现保留在 legacy/ 下，参考用。
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from obflow.cli import main  # noqa: E402

if __name__ == "__main__":
    sys.exit(main())
