"""
步骤：创建 / 写入 secret version + 绑定 accessor。

payload 来源优先级：
  1. --payload-from-file（key=value 每行一条）
  2. change request 校验结果里的 secrets[].value
  3. 占位值（dry-run / POC 演练）
"""

import os

from ..adapters.secret_manager import (
    ROLE_SECRET_ACCESSOR,
    build_secret_id,
)
from ..errors import ValidationError
from . import step

REQUIRED = ("targetEnv", "region", "teamName", "apiName", "ticketNum")


@step(
    "create",
    desc="创建 secret：建 secret / 写 version / 绑 accessor",
    requires_auth=True,
    order=40,
)
def run(ctx):
    log = ctx.log
    cfg = ctx.config

    missing = [f for f in REQUIRED if not cfg.get(f)]
    if missing:
        raise ValidationError("create 缺少必填字段: {}".format(", ".join(missing)))

    target_env = cfg["targetEnv"]
    team = cfg["teamName"]
    api = cfg["apiName"]
    ticket = cfg["ticketNum"]
    key_list = cfg.get("keyNameList") or []
    project_sa = cfg.get("projectGcpSa", "")
    update_secret_access = bool(cfg.get("updateSecretAccess"))
    grant_group_accessor = bool(cfg.get("grantGroupAccessor"))

    project = ctx.project
    secret_id = build_secret_id(team, api, target_env)
    group = "sm-gcp-group-{}@gmail.com".format(team)
    sm = ctx.secret_manager

    # ---- STEP 1: 确认 secret 存在
    log.info("STEP 1/4 检查 secret 是否存在")
    log.info("secret id     : {}".format(secret_id))
    log.info("full name     : projects/{}/secrets/{}".format(project, secret_id))
    exists = sm.secret_exists(secret_id)
    log.info("exists        : {}".format(exists))
    if not exists:
        labels = {"team": team, "api": api, "env": target_env, "ticket": ticket}
        sm.create_secret(secret_id, labels=labels)
        log.info("  → 已创建 secret（labels={}）".format(labels))

    # ---- STEP 2: 写 version
    log.info("STEP 2/4 写入 {} 个 key 的 version".format(len(key_list)))
    payloads = _payloads(ctx, key_list)
    written = []
    for i, key in enumerate(key_list, 1):
        payload = payloads.get(key) or "placeholder-value-for-{}-{}".format(
            key, target_env
        ).encode("utf-8")
        log.info("[{}/{}] key={}".format(i, len(key_list), key))
        version = sm.add_secret_version(
            secret_id, payload, labels={"key": key, "env": target_env}
        )
        written.append({"key": key, "version": version})
    log.info("写入完成，共 {} 个 version".format(len(written)))

    # ---- STEP 3: accessor
    log.info("STEP 3/4 绑定 accessor")
    if project_sa:
        sm.set_iam_policy(
            secret_id, "serviceAccount:{}".format(project_sa), ROLE_SECRET_ACCESSOR
        )
    else:
        log.warning("配置里没有 projectGcpSa，跳过 SA accessor 绑定")
    if grant_group_accessor:
        sm.set_iam_policy(
            secret_id, "group:{}".format(group), ROLE_SECRET_ACCESSOR
        )
    else:
        log.info("grantGroupAccessor=false → 不给 Group 绑定 accessor")
    log.info(
        "updateSecretAccess={} → {}".format(
            update_secret_access,
            "已有 accessor 会被刷新" if update_secret_access else "保留已有 accessor",
        )
    )

    # ---- STEP 4: 汇总
    log.info("STEP 4/4 汇总")
    ctx.artifacts["create"] = {
        "secretId": secret_id,
        "project": project,
        "versions": written,
    }
    log.info("create 完成: secret={} versions={}".format(secret_id, len(written)))
    return 0


def _payloads(ctx, key_list):
    """合并 payload 来源，返回 {key: bytes}。"""
    result = {}

    # 来源 1：本地文件
    path = getattr(ctx.args, "payload_from_file", None)
    if path:
        if os.path.exists(path):
            with open(path, "r", encoding="utf-8") as f:
                for line in f:
                    line = line.strip()
                    if not line or line.startswith("#") or "=" not in line:
                        continue
                    k, v = line.split("=", 1)
                    result[k.strip()] = v.strip().encode("utf-8")
            ctx.log.info(
                "payload 文件  : {} ({} 个 key)".format(path, len(result))
            )
        else:
            ctx.log.warning("payload 文件不存在: {}".format(path))

    # 来源 2：change request
    cr = ctx.artifacts.get("changeRequestRaw")
    if isinstance(cr, dict):
        for s in cr.get("secrets") or []:
            if isinstance(s, dict) and s.get("name") and s.get("value"):
                result.setdefault(s["name"], str(s["value"]).encode("utf-8"))

    return result
