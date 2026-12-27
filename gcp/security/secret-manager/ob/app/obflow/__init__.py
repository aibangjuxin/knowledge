"""
obflow —— Secret Manager onboarding 流程的可插拔 Python 框架。

分层约定（谁该改哪一层）：

    obflow/
      errors.py        异常体系
      config.py        配置加载 + 环境变量覆盖
      context.py       运行上下文（一次 run 的共享状态）
      logging_setup.py 日志装配：控制台 / 本地文件 / Cloud Logging（流式）
      adapters/        外部系统适配器（gcloud / SM / CR API / 日志 API）
      steps/           可插拔步骤，一个文件一个功能，自注册
      cli.py           命令行入口（main.py 只是薄壳）

依赖方向：steps -> context -> adapters -> (标准库 / 第三方 SDK)
任何一层都不反向 import 上层，新人只改自己那一个文件。
"""

__version__ = "0.2.0"
