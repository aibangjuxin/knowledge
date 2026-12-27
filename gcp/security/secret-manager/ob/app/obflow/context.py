"""
运行上下文（Context）：一次 run 期间共享的所有东西。

用 Context 而不是到处传参，理由：
  * 步骤之间要共享「解析后的配置、project、logger、dry_run、
    上一步的产出」，显式参数列表会越来越长；
  * 步骤产出（artifacts）必须能跨步骤传递 —— 比如 change request
    校验出的 secret 列表，要喂给后面的 create 步骤。

新增依赖都挂在这里，步骤只跟 ctx 打交道。
"""

import os
import time
import uuid

from .adapters import GcloudAdapter, SecretManagerAdapter
from .config import get, resolve_project


class RunContext:
    def __init__(
        self,
        config=None,
        args=None,
        logger=None,
        run_id=None,
        dry_run=False,
    ):
        self.config = config or {}
        self.args = args
        self.log = logger
        self.run_id = run_id or uuid.uuid4().hex[:12]
        self.dry_run = dry_run
        self.started_at = time.time()
        self.artifacts = {}          # 步骤间传递的数据
        self.step_results = []       # 汇总结果
        self._sm = None

        # 本次要执行的步骤清单（preflight 用它判断需要哪些前置条件）
        self.steps_in_plan = []

        # change request 数据来源（job 可内联）
        self.inline_change_request = None
        self.cr_file = None
        self.cr_id = None
        self.cr_path = None

    # ---------------------------------------------------------------- 配置

    def get(self, key, default=None):
        return get(self.config, key, default)

    @property
    def project(self):
        return resolve_project(self.config, self.args)

    @property
    def log_project(self):
        """写 Cloud Logging 用的 project：logProjectId > secretProjectId > project。"""
        return (
            self.get("logProjectId")
            or self.config.get("secretProjectId")
            or self.project
        )

    # ---------------------------------------------------------------- 适配器

    @property
    def gcloud(self):
        if not hasattr(self, "_gcloud"):
            self._gcloud = GcloudAdapter(log=self.log, dry_run=self.dry_run)
        return self._gcloud

    @property
    def secret_manager(self):
        if self._sm is None:
            self._sm = SecretManagerAdapter(
                self.project, dry_run=self.dry_run, log=self.log
            )
        return self._sm

    # ---------------------------------------------------------------- 其它

    def elapsed(self):
        return round(time.time() - self.started_at, 2)

    def log_file(self):
        return getattr(self.args, "log_file", None) if self.args else None

    def work_dir(self):
        d = getattr(self.args, "work_dir", None) if self.args else None
        return d or os.path.join(os.getcwd(), ".obflow")
