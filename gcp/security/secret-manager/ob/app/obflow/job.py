"""
Job Spec —— 「一个 JSON 进，整条流程跑完」。

这是「一次 docker run 就完成所有事」的核心：调用方只需要给一个 JSON，
里面说清楚要跑哪些步骤、参数是什么、change request 在哪、日志写哪个 project，
框架负责解析 → 校验 → 按序执行 → 汇总 → 退出。

Job 文件结构（所有字段都可省，省略即用默认）：

    {
      "jobName": "onboard-testapi-dev",

      "steps": ["preflight", "validate-cr", "onboarding", "create", "log-upload"],

      "config": {                       # ← 等价于原来的 ob.example.json
        "targetEnv": "dev",
        "region": "uk",
        "teamName": "team123",
        "apiName": "testapi",
        "ticketNum": "CR-2026-0001",
        "keyNameList": ["agent-username"],
        "secretProjectId": "example-project"
      },

      "changeRequest": {                # ← 内联 CR，省掉一次 API 调用
        "id": "CR-2026-0001",
        "targetEnv": "dev",
        "secrets": [{"name": "agent-username", "value": "xxx"}]
      },

      "auth": {"mode": "adc", "interactive": false},
      "log":   {"projectId": "example-log-project", "logName": "obflow"},
      "dryRun": false
    }

三种取数方式，优先级从高到低：
  * changeRequest 内联 → 直接用，不调 API；
  * changeRequestFile   → 从本地文件读；
  * changeRequestUrl + changeRequestId → 调 API 拉。
"""

import json
import os

from .errors import ConfigError

# job 里允许出现的顶层字段
KNOWN_KEYS = (
    "jobName",
    "steps",
    "config",
    "changeRequest",
    "changeRequestFile",
    "changeRequestUrl",
    "changeRequestId",
    "changeRequestToken",
    "auth",
    "log",
    "dryRun",
    "keepGoing",
)

DEFAULT_STEPS = ["preflight", "validate-cr", "onboarding", "create", "log-upload"]


class JobSpec:
    """解析后的 job：一个 JSON → 一份可执行的运行计划。"""

    def __init__(self, raw, path=None):
        self.path = path
        self.raw = raw or {}
        self.job_name = self.raw.get("jobName") or "obflow-job"
        self.config = dict(self.raw.get("config") or {})
        self.steps = list(self.raw.get("steps") or DEFAULT_STEPS)
        self.change_request = self.raw.get("changeRequest")
        self.cr_file = self.raw.get("changeRequestFile")
        self.cr_url = self.raw.get("changeRequestUrl")
        self.cr_id = self.raw.get("changeRequestId")
        self.cr_token = self.raw.get("changeRequestToken")
        self.auth = dict(self.raw.get("auth") or {})
        self.log = dict(self.raw.get("log") or {})
        self.dry_run = bool(self.raw.get("dryRun"))
        self.keep_going = bool(self.raw.get("keepGoing"))

    # ---------------------------------------------------------------- 派生

    @property
    def auth_mode(self):
        return self.auth.get("mode", "adc")

    @property
    def auth_interactive(self):
        """默认 False：容器里没有浏览器，交互登录没意义。"""
        return bool(self.auth.get("interactive", False))

    @property
    def log_project(self):
        return self.log.get("projectId") or self.log.get("project")

    @property
    def log_name(self):
        return self.log.get("logName") or "obflow"

    def has_cr_source(self):
        return bool(
            self.change_request or self.cr_file or (self.cr_url and self.cr_id)
        )

    def describe(self):
        return {
            "jobName": self.job_name,
            "path": self.path,
            "steps": self.steps,
            "configKeys": sorted(self.config.keys()),
            "crSource": (
                "inline" if self.change_request
                else ("file:" + self.cr_file) if self.cr_file
                else ("api:" + str(self.cr_id)) if (self.cr_url and self.cr_id)
                else "none"
            ),
            "authMode": self.auth_mode,
            "authInteractive": self.auth_interactive,
            "logProject": self.log_project,
            "logName": self.log_name,
            "dryRun": self.dry_run,
        }


def load_job(path):
    """读取并校验 job 文件。"""
    if not path:
        raise ConfigError("--job 不能为空")
    if not os.path.exists(path):
        raise ConfigError("job 文件不存在: {}".format(path))
    try:
        with open(path, "r", encoding="utf-8") as f:
            raw = json.load(f)
    except ValueError as e:
        raise ConfigError("job 文件不是合法 JSON ({}): {}".format(path, e))
    if not isinstance(raw, dict):
        raise ConfigError("job 文件根节点必须是 object: {}".format(path))

    unknown = [k for k in raw if k not in KNOWN_KEYS]
    if unknown:
        raise ConfigError(
            "job 文件含未知字段: {}（可用: {}）".format(
                ", ".join(sorted(unknown)), ", ".join(KNOWN_KEYS)
            )
        )

    if not isinstance(raw.get("config") or {}, dict):
        raise ConfigError("job.config 必须是 object")

    spec = JobSpec(raw, os.path.abspath(path))
    # 把 job 里的 cr / log 配置并进 config，步骤直接读 ctx.config
    if spec.cr_url:
        spec.config.setdefault("changeRequestUrl", spec.cr_url)
    if spec.cr_id:
        spec.config.setdefault("changeRequestId", spec.cr_id)
    if spec.cr_token:
        spec.config.setdefault("changeRequestToken", spec.cr_token)
    if spec.log_project:
        spec.config.setdefault("logProjectId", spec.log_project)
    return spec


def merge_into_config(spec, base=None):
    """job.config 覆盖在 base 配置之上。"""
    merged = dict(base or {})
    merged.update(spec.config)
    return merged
