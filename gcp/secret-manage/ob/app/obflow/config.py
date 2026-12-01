"""
配置层：把「文件 + 环境变量」解析成一份可校验的运行配置。

设计要点：
  * 配置文件 = JSON，字段名用 camelCase（与既有 config 文件兼容）；
  * 环境变量 = 运行期覆盖，映射表集中在 ENV_TO_CONFIG，新增字段只改这张表；
  * 校验前置：缺字段在开跑前就报 ConfigError，不跑到一半才失败。
"""

import json
import os

from .errors import ConfigError

# 环境变量名 → 配置字段名
ENV_TO_CONFIG = {
    # 业务标识
    "TARGET_ENV": "targetEnv",
    "REGION": "region",
    "TEAM_NAME": "teamName",
    "API_NAME": "apiName",
    "TICKET_NUM": "ticketNum",
    "SECRET_PROJECT_ID": "secretProjectId",
    "PROJECT_GCP_SA": "projectGcpSa",
    # 开关
    "IAM_ENABLE": "iamEnable",
    "UPDATE_SECRET_ACCESS": "updateSecretAccess",
    "GRANT_GROUP_ACCESSOR": "grantGroupAccessor",
    # 杂项
    "EIM_APP_ID": "eimAppId",
    "CHANGE_FILE_NAME": "changeFileName",
    "TRIGGER_JOB_TIMEOUT": "triggerJobTimeout",
    "SOURCE_VERSION": "sourceVersion",
    "JENKINS_PROJECT_NAME": "jenkinsProjectName",
    # 新增：日志与 change request
    "LOG_PROJECT_ID": "logProjectId",
    "CHANGE_REQUEST_URL": "changeRequestUrl",
    "CHANGE_REQUEST_TOKEN": "changeRequestToken",
}

BOOL_FIELDS = ("iamEnable", "updateSecretAccess", "grantGroupAccessor")
INT_FIELDS = ("triggerJobTimeout", "sourceVersion")

# 只进日志、不进配置的运行时元信息
META_ENV_KEYS = ("RELEASE_VERSION", "RELEASE_BY", "BUILD_TIME")


def load_config(path):
    """读取 JSON 配置文件。"""
    if not path:
        raise ConfigError("--config 不能为空")
    if not os.path.exists(path):
        raise ConfigError("配置文件不存在: {}".format(path))
    try:
        with open(path, "r", encoding="utf-8") as f:
            cfg = json.load(f)
    except ValueError as e:  # json.JSONDecodeError 在 py3.5+ 是 ValueError 子类
        raise ConfigError("配置文件不是合法 JSON ({}): {}".format(path, e))
    if not isinstance(cfg, dict):
        raise ConfigError("配置文件根节点必须是 object: {}".format(path))
    cfg["_configPath"] = os.path.abspath(path)
    return cfg


def apply_env_overrides(cfg):
    """环境变量覆盖到 config，返回 (cfg, 覆盖明细)。"""
    applied = {}
    for env_key, field in ENV_TO_CONFIG.items():
        val = os.environ.get(env_key)
        if val is None or val == "":
            continue
        if field in BOOL_FIELDS:
            val = val.strip().lower() in ("1", "true", "yes", "y", "on")
        elif field in INT_FIELDS:
            try:
                val = int(val)
            except ValueError:
                continue
        elif field == "keyNameList":
            val = [x.strip() for x in val.split(",") if x.strip()]
        applied[field] = val
        cfg[field] = val
    return cfg, applied


def require(cfg, *keys):
    """取必填字段，缺失就抛 ConfigError。"""
    missing = [k for k in keys if cfg.get(k) in (None, "", [], {})]
    if missing:
        raise ConfigError(
            "配置缺少必填字段: {}  (文件: {})".format(
                ", ".join(missing), cfg.get("_configPath", "?")
            )
        )
    return {k: cfg[k] for k in keys}


def get(cfg, key, default=None):
    v = cfg.get(key, default)
    return default if v is None else v


def resolve_project(cfg, args=None):
    """project 优先级：命令行 > 配置 > 环境变量。"""
    cli = getattr(args, "project", None) if args else None
    return (
        cli
        or cfg.get("secretProjectId")
        or os.environ.get("SECRET_PROJECT_ID")
        or os.environ.get("GOOGLE_CLOUD_PROJECT")
        or os.environ.get("GCP_PROJECT")
    )


def meta_env():
    return {k: os.environ.get(k, "-") for k in META_ENV_KEYS}
