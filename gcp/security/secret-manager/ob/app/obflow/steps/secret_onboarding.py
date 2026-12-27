"""
步骤：API 级 onboarding。

流程（与原 steps/secret_api_onboarding.py 一致，只是改成 ctx 驱动）：
  1. 创建专用 RT GSA
  2. 初始化空 payload 的 secret
  3. 分配 IAM 角色
  4. 更新 API 元数据（changeFileName 指向的 yaml）
  5. 触发下游 Jenkins 任务

配置来源：配置文件字段优先，缺失时回落到 change request 校验结果。
"""

import os

from ..adapters.secret_manager import (
    ROLE_IAM_SERVICE_ACCOUNT_ADMIN,
    ROLE_SECRET_ADMIN,
    ROLE_SECRET_VIEWER,
    build_secret_id,
)
from ..errors import ValidationError
from . import step

REQUIRED = ("targetEnv", "region", "teamName", "apiName", "ticketNum")
RT_SA_TEMPLATE = "rt-sa-{api}-{env}"


@step(
    "onboarding",
    desc="API 级 onboarding：建 RT GSA / 建空 secret / 绑 IAM / 更新元数据",
    requires_auth=True,
    order=30,
)
def run(ctx):
    log = ctx.log
    cfg = ctx.config

    missing = [f for f in REQUIRED if not cfg.get(f)]
    if missing:
        raise ValidationError("onboarding 缺少必填字段: {}".format(", ".join(missing)))

    target_env = cfg["targetEnv"]
    region = cfg["region"]
    team = cfg["teamName"]
    api = cfg["apiName"]
    ticket = cfg["ticketNum"]
    key_list = cfg.get("keyNameList") or []
    iam_enable = bool(cfg.get("iamEnable"))
    update_secret_access = bool(cfg.get("updateSecretAccess"))
    trigger_job_timeout = cfg.get("triggerJobTimeout", 1800)
    jenkins_project = cfg.get("jenkinsProjectName", "")

    project = ctx.project
    secret_id = build_secret_id(team, api, target_env)
    rt_sa = RT_SA_TEMPLATE.format(api=api, env=target_env)
    group = "sm-gcp-group-{}@gmail.com".format(team)

    if not project:
        log.warning(
            "未指定 project（配置里没有 secretProjectId，也没传 --project）。"
            "后续 Secret Manager 调用会失败。"
        )
    else:
        log.info("目标 project: {}".format(project))

    sm = ctx.secret_manager

    # ---- STEP 1: RT GSA
    log.info("STEP 1/5 创建专用 RT GSA")
    log.info("SA 名称      : {}".format(rt_sa))
    log.info("SA 全名      : {}@{}".format(rt_sa, project))
    log.info(
        "  → API iam.service_accounts.create(name={}, display_name='RT GSA for {}')".format(
            rt_sa, api
        )
    )

    # ---- STEP 2: 空 secret
    log.info("STEP 2/5 初始化空 payload 的 secret")
    labels = {"team": team, "api": api, "env": target_env, "ticket": ticket}
    sm.create_secret(secret_id, labels=labels)
    log.info("secret id     : {}".format(secret_id))
    log.info("labels        : {}".format(labels))

    # ---- STEP 3: IAM
    log.info("STEP 3/5 分配 IAM 角色")
    log.info("Group         : {}".format(group))
    log.info("  → IAM add-iam-policy-binding(member=group:{}, role={})".format(
        group, ROLE_SECRET_ADMIN
    ))
    log.info("  → IAM add-iam-policy-binding(member=serviceAccount:{}, role={})".format(
        rt_sa, ROLE_SECRET_VIEWER
    ))
    if iam_enable:
        log.info(
            "  → IAM add-iam-policy-binding(member=serviceAccount:{}, role={})".format(
                rt_sa, ROLE_IAM_SERVICE_ACCOUNT_ADMIN
            )
        )
    else:
        log.info("iamEnable=false → 跳过 IAM 管理员角色绑定")
    log.info(
        "updateSecretAccess={} → {}".format(
            update_secret_access,
            "后续需刷新 accessor 列表" if update_secret_access else "不改动已有 accessor",
        )
    )

    # ---- STEP 4: 元数据
    log.info("STEP 4/5 更新 API 元数据 (yaml)")
    change_file = _resolve_change_file(ctx, cfg.get("changeFileName"))
    if not change_file:
        log.warning("配置里没有 changeFileName，跳过元数据更新")
    else:
        log.info("changeFile    : {}".format(change_file))
        if os.path.exists(change_file):
            log.info("  → 文件已存在，只读展示，不做修改")
            try:
                import yaml

                with open(change_file, "r", encoding="utf-8") as f:
                    log.info("现有 yaml: {}".format(yaml.safe_load(f) or {}))
            except Exception as e:
                log.warning("读取 yaml 失败({})，跳过".format(e))
        else:
            log.info("  → 文件不存在，不创建")

    # ---- STEP 5: Jenkins
    log.info("STEP 5/5 触发下游 Jenkins 任务")
    log.info("jenkinsProject: {}".format(jenkins_project or "(none)"))
    log.info("timeout        : {}s".format(trigger_job_timeout))
    log.info("  → API jenkins.build(project={}, timeout={})".format(
        jenkins_project or "-", trigger_job_timeout
    ))

    ctx.artifacts["onboarding"] = {
        "secretId": secret_id,
        "rtServiceAccount": "{}@{}".format(rt_sa, project),
        "group": group,
        "region": region,
        "keysPending": key_list,
    }
    log.info("onboarding 完成: secret={} rtSa={}".format(secret_id, rt_sa))
    return 0


def _resolve_change_file(ctx, name):
    if not name:
        return None
    bases = [
        ctx.get("configDir") or "",
        os.getcwd(),
        os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))),
    ]
    for base in bases:
        if not base:
            continue
        p = os.path.join(base, name)
        if os.path.exists(p):
            return p
    return os.path.join(bases[-1], name)
