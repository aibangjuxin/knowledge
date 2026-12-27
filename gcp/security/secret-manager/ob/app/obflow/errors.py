"""异常体系：让上层能按类型决定「重试 / 跳过 / 直接失败」。"""


class ObflowError(Exception):
    """所有框架异常的基类。"""


class ConfigError(ObflowError):
    """配置缺失或非法 —— 属于「用户输入问题」，退出码 2。"""


class AuthError(ObflowError):
    """认证/授权失败 —— 属于「需要人工介入」，退出码 3。"""


class ValidationError(ObflowError):
    """change request 校验不通过 —— 属于「业务数据不合法」，退出码 4。"""


class StepError(ObflowError):
    """步骤执行失败，携带 step 名用于汇总。"""

    def __init__(self, step, message):
        super().__init__("{}: {}".format(step, message))
        self.step = step


class AdapterError(ObflowError):
    """适配器调用外部系统失败（网络、API 报错等）。"""
