"""
步骤：校验 change request。

数据来源三选一（优先级从高到低）：
  1. --cr-file <path>    本地 JSON（离线自检、CI 用）
  2. --cr-id <id>        调内部 API 拉（需要 CHANGE_REQUEST_URL）
  3. 配置里的 changeRequestId + changeRequestUrl

校验通过后，把规范化结果放进 ctx.artifacts["changeRequest"]，
后面的 onboarding/create 步骤直接读它 —— 避免每个步骤再拉一次 API。
"""

from ..adapters.change_request import ChangeRequestClient, ChangeRequestValidator
from ..errors import ValidationError  # noqa: F401
from . import step


@step(
    "validate-cr",
    desc="拉取并校验 change request（必填字段 / 枚举 / secret 列表）",
    order=20,
)
def run(ctx):
    log = ctx.log
    args = ctx.args

    cr_file = getattr(args, "cr_file", None) or ctx.cr_file
    cr_id = getattr(args, "cr_id", None) or ctx.cr_id or ctx.get("changeRequestId")
    cr_path = getattr(args, "cr_path", None) or ctx.cr_path

    # 来源 0：job 文件内联的 change request（不调 API，最快）
    if ctx.inline_change_request is not None:
        log.info("使用 job 内联的 change request")
        cr = ctx.inline_change_request
        validator = ChangeRequestValidator()
        errors, warnings, norm = validator.validate(cr)
        for w in warnings:
            log.warning("[WARN] {}".format(w))
        for e in errors:
            log.error("[FAIL] {}".format(e))
        if errors:
            raise ValidationError(
                "change request 校验未通过（{} 个错误）".format(len(errors))
            )
        log.info("change request 校验通过: {}".format(norm.get("id")))
        ctx.artifacts["changeRequest"] = norm
        ctx.artifacts["changeRequestRaw"] = cr
        return 0

    client = ChangeRequestClient(
        base_url=ctx.get("changeRequestUrl"),
        token=ctx.get("changeRequestToken"),
        log=log,
    )

    # 三个来源都没有 → 视为「本次不校验」，跳过而不是让整条流程挂掉。
    # 需要强制校验时用 --require-cr。
    if not (cr_file or cr_path or (cr_id and client.base_url)):
        if getattr(ctx.args, "require_cr", False):
            raise ValidationError(
                "缺少 change request 来源：--cr-file / --cr-path / --cr-id + CHANGE_REQUEST_URL"
            )
        log.warning("没有配置 change request 来源，跳过校验（--require-cr 可强制）")
        ctx.artifacts["changeRequest"] = {}
        return 0

    if cr_file:
        log.info("从本地文件读取 change request: {}".format(cr_file))
        cr = client.fetch_local(cr_file)
    else:
        cr = client.fetch(cr_id=cr_id, path=cr_path)

    validator = ChangeRequestValidator()
    errors, warnings, norm = validator.validate(cr)

    for w in warnings:
        log.warning("[WARN] {}".format(w))
    for e in errors:
        log.error("[FAIL] {}".format(e))

    if errors:
        raise ValidationError(
            "change request 校验未通过（{} 个错误）".format(len(errors))
        )

    log.info("change request 校验通过: {}".format(norm.get("id")))
    ctx.artifacts["changeRequest"] = norm
    ctx.artifacts["changeRequestRaw"] = cr
    return 0
