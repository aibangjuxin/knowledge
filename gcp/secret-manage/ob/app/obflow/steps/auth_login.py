"""
步骤：gcloud auth login（交互式，输出 URL）。

两件事必须分开：
  * gcloud auth login                      → CLI 凭据（credentials.db）
  * gcloud auth application-default login  → ADC（Python SDK 能用）

本步骤默认做 ADC（因为后面的 Secret Manager / Cloud Logging 都要它），
用 --cli-only 则只做 CLI 登录，用 --both 则两条都做。

URL 会被 on_url 回调抛出来，可以被调用方（IM 机器人 / Web）接走。
"""

from ..errors import AuthError
from . import step


@step(
    "auth",
    desc="gcloud 登录（交互式：输出授权 URL → 浏览器授权 → 回填 code）",
    order=10,
)
def run(ctx):
    log = ctx.log
    gcloud = ctx.gcloud

    if ctx.dry_run:
        log.info("dry-run：跳过 gcloud 登录")
        adc = gcloud.detect_adc()
        log.info("ADC 状态（仅探测）: found={} path={}".format(
            adc["found"], adc.get("path")
        ))
        ctx.artifacts["auth"] = {"account": gcloud.active_account(), "adc": adc, "urls": []}
        return 0

    mode = getattr(ctx.args, "auth_mode", "adc")
    interactive = getattr(ctx.args, "auth_interactive", None)
    if interactive is None:
        interactive = True
    # 容器里没有浏览器 → 非交互模式：只做 ADC 探测，缺凭据就明确报错
    if not interactive:
        adc = gcloud.detect_adc()
        log.info("非交互模式：不执行登录流程，只探测凭据")
        log.info("ADC 状态: found={} source={} path={}".format(
            adc["found"], adc["source"], adc.get("path")
        ))
        if not adc["found"]:
            raise AuthError(
                "非交互模式下没有 ADC，无法继续。"
                "请在宿主机/跳板机先完成授权（docker/auth.sh），"
                "再把凭据目录挂进容器。"
            )
        ctx.artifacts["auth"] = {
            "account": gcloud.active_account(),
            "adc": adc,
            "urls": [],
        }
        return 0

    log.info("当前 gcloud 账号: {}".format(gcloud.active_account() or "(未登录)"))

    urls = []

    def on_url(url):
        urls.append(url)
        log.info("授权 URL: {}".format(url))

    if mode in ("adc", "both"):
        log.info("--- 生成 Application Default Credentials（Python SDK 必需）---")
        gcloud.adc_login(on_url=on_url)

    if mode in ("cli", "both"):
        log.info("--- gcloud CLI 登录 ---")
        gcloud.login(on_url=on_url)

    account = gcloud.active_account()
    adc = gcloud.detect_adc()
    log.info("登录完成，账号: {}".format(account or "(未知)"))
    log.info("ADC 状态: found={} source={} path={}".format(
        adc["found"], adc["source"], adc.get("path")
    ))

    if not adc["found"]:
        raise AuthError(
            "仍然没有 ADC，后续 GCP 调用会失败。"
            "请执行: gcloud auth application-default login"
        )

    ctx.artifacts["auth"] = {
        "account": account,
        "adc": adc,
        "urls": urls,
    }
    return 0
