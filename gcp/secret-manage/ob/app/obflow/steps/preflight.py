"""
步骤：preflight —— 开跑前的体检。

目的：把「跑一半才发现没登录 / 配置不全 / project 没给」这类问题
提前到第一步暴露出来，退出码立刻可读，而不是 onboarding 跑到一半才炸。

检查项：
  1. 凭据：ADC 是否可用（容器里通常是挂载进来的 ADC json）
  2. project：能不能定出目标 project
  3. 配置：onboarding / create 需要的必填字段
  4. change request：有没有可用的数据来源

dry-run 下只报告不阻断。
"""

from ..errors import AuthError, ConfigError, ValidationError
from . import step

ONBOARDING_REQUIRED = ("targetEnv", "region", "teamName", "apiName", "ticketNum")
CREATE_REQUIRED = ("targetEnv", "region", "teamName", "apiName", "ticketNum")


@step("preflight", desc="开跑前体检：凭据 / project / 配置 / 数据来源", order=1)
def run(ctx):
    log = ctx.log
    problems = []
    warnings = []

    # ---- 1. 凭据
    adc = ctx.gcloud.detect_adc()
    log.info("ADC: found={} source={} path={}".format(
        adc["found"], adc["source"], adc.get("path")
    ))
    needs_auth = any(
        s["requires_auth"] for s in ctx.steps_in_plan
    )
    if not adc["found"]:
        msg = "未检测到 ADC（Python SDK 无法调用 GCP API）"
        if needs_auth and not ctx.dry_run:
            problems.append(msg + "；请先执行 `main.py run --only auth` 完成登录")
        else:
            warnings.append(msg)

    # ---- 2. project
    project = ctx.project
    log.info("project: {}".format(project or "(未指定)"))
    if not project:
        problems.append(
            "未指定 project：请在 job.config.secretProjectId 里给，"
            "或用 --project 覆盖"
        )

    # ---- 3. 配置必填
    step_names = set(s["name"] for s in ctx.steps_in_plan)
    required = set()
    if "onboarding" in step_names:
        required |= set(ONBOARDING_REQUIRED)
    if "create" in step_names:
        required |= set(CREATE_REQUIRED)
    missing = [f for f in sorted(required) if not ctx.config.get(f)]
    if missing:
        problems.append("配置缺少必填字段: {}".format(", ".join(missing)))

    # ---- 4. change request 来源
    if "validate-cr" in step_names:
        if ctx.inline_change_request:
            log.info("change request: 内联（来自 job 文件）")
        elif ctx.cr_file:
            log.info("change request: 本地文件 {}".format(ctx.cr_file))
        elif ctx.cr_id and ctx.get("changeRequestUrl"):
            log.info("change request: API id={}".format(ctx.cr_id))
        else:
            warnings.append(
                "没有 change request 数据来源，validate-cr 会跳过"
                "（job 里可内联 changeRequest，或给 changeRequestFile / Url+Id）"
            )

    for w in warnings:
        log.warning("[WARN] {}".format(w))
    for p in problems:
        log.error("[FAIL] {}".format(p))

    if problems and not ctx.dry_run:
        raise ValidationError(
            "preflight 未通过（{} 个问题）".format(len(problems))
        )

    log.info("preflight {}".format(
        "通过" if not problems else "有 {} 个问题（dry-run 不阻断）".format(len(problems))
    ))
    ctx.artifacts["preflight"] = {
        "adc": adc,
        "project": project,
        "problems": problems,
        "warnings": warnings,
    }
    return 0
