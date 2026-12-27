"""
CLI 编排层：解析参数 → 装配 Context → 按序跑步骤 → 汇总。

退出码约定（CI 好判断）：
    0  成功
    1  未知/执行异常
    2  配置错误
    3  认证失败
    4  校验不通过
    130 被用户中断
"""

import argparse
import json
import os
import sys
import time
import traceback

from .adapters.cloud_logging import CloudLoggingAdapter
from .config import (
    ENV_TO_CONFIG,
    META_ENV_KEYS,
    apply_env_overrides,
    load_config,
    meta_env,
)
from .context import RunContext
from .errors import (
    AuthError,
    ConfigError,
    ObflowError,
    ValidationError,
)
from .job import load_job
from .logging_setup import build_logger, close_handlers
from .steps import describe, load_all, ordered

HERE = os.path.dirname(os.path.abspath(__file__))
APP_DIR = os.path.dirname(HERE)
CONFIG_DIR = os.path.join(APP_DIR, "config")

EXIT_OK = 0
EXIT_ERROR = 1
EXIT_CONFIG = 2
EXIT_AUTH = 3
EXIT_VALIDATION = 4
EXIT_INTERRUPT = 130

DEFAULT_LOG_DIR = os.path.join(os.getcwd(), "logs")


# ---------------------------------------------------------------- 参数

def build_parser():
    p = argparse.ArgumentParser(
        prog="obflow",
        description="Secret Manager onboarding 可插拔流程框架",
    )
    sub = p.add_subparsers(dest="command")

    # run
    r = sub.add_parser("run", help="执行 onboarding 流程")
    r.add_argument("--job", help="job 文件（一个 JSON 描述整条流程）")
    r.add_argument("--config", help="配置文件路径（JSON）")
    r.add_argument("--config-dir", default=CONFIG_DIR, help="配置文件目录")
    r.add_argument("--project", help="覆盖 GCP project id")
    r.add_argument("--only", help="只跑指定步骤，逗号分隔")
    r.add_argument("--skip", help="跳过指定步骤，逗号分隔")
    r.add_argument("--dry-run", action="store_true", help="不真正调用 API")
    r.add_argument("-v", "--verbose", action="store_true")
    r.add_argument("--keep-going", action="store_true", help="某步失败后继续")
    r.add_argument("--log-dir", default=DEFAULT_LOG_DIR, help="本地日志目录")
    r.add_argument("--log-file", help="指定本地日志文件路径")
    r.add_argument("--no-cloud-log", action="store_true", help="不写 Cloud Logging")
    r.add_argument("--log-batch-size", type=int, default=20, help="Cloud Logging 批量大小")
    r.add_argument("--log-flush-interval", type=float, default=5.0, help="Cloud Logging 刷盘间隔秒")
    r.add_argument("--cr-id", help="change request id")
    r.add_argument("--cr-file", help="change request 本地 JSON")
    r.add_argument("--cr-path", help="change request API 路径")
    r.add_argument("--require-cr", action="store_true", help="缺少 change request 来源时直接失败")
    r.add_argument("--auth-mode", default="adc", choices=("adc", "cli", "both"))
    r.add_argument("--auth-interactive", action="store_true",
                   help="允许交互式登录（容器里通常不需要）")
    r.add_argument("--payload-from-file", help="payload 文件（key=value 每行一条）")

    # steps
    sub.add_parser("steps", help="列出所有可用步骤")
    sub.add_parser("list", help="列出所有可用步骤（旧名，兼容）")

    # env
    e = sub.add_parser("env", help="打印解析后的配置（CI 自检）")
    e.add_argument("--config-dir", default=CONFIG_DIR)

    return p


# ---------------------------------------------------------------- 辅助

def _discover_job():
    """
    自动发现 job 文件：让 `python3 main.py` / `docker run image` 零参数可用。

    查找顺序：
      1. 环境变量 JOB_FILE
      2. 当前目录 ./job.json
      3. 挂载的 /app/config/job.json（容器惯例）
    """
    cands = [
        os.environ.get("JOB_FILE"),
        os.path.join(os.getcwd(), "job.json"),
        os.path.join(CONFIG_DIR, "job.json"),
    ]
    for c in cands:
        if c and os.path.exists(c):
            return c
    return None


def _resolve_config(args):
    """配置文件优先级：--config > --config-dir/<name>.json。"""
    if getattr(args, "config", None):
        return load_config(args.config)
    for name in ("ob.example.json", "secret.create.json"):
        p = os.path.join(args.config_dir, name)
        if os.path.exists(p):
            return load_config(p)
    raise ConfigError(
        "找不到配置文件：用 --config 指定，或在 {} 下放一个 *.json".format(args.config_dir)
    )


def _resolve_log_file(args):
    if getattr(args, "log_file", None):
        return args.log_file
    run_id = time.strftime("%Y%m%d-%H%M%S")
    return os.path.join(args.log_dir, "obflow-{}.log".format(run_id))


def _print_table(title, rows):
    print()
    print("== {} ==".format(title))
    for r in rows:
        print("  {:<14} {}".format(r.get("name", ""), r.get("desc", "")))


# ---------------------------------------------------------------- 命令

def cmd_steps(args, log):
    load_all()
    items = describe()
    _print_table("可用步骤", items)
    log.info("新增步骤：往 obflow/steps/ 下加一个 .py，用 @step(...) 注册即可")
    return EXIT_OK


def cmd_env(args, log):
    try:
        cfg = _resolve_config(args)
    except ConfigError as e:
        log.error(str(e))
        return EXIT_CONFIG
    cfg, applied = apply_env_overrides(cfg)
    print(json.dumps(cfg, ensure_ascii=False, indent=2, default=str))
    log.info("被环境变量覆盖的字段: {}".format(applied or "(无)"))
    log.info("元信息: {}".format(meta_env()))
    return EXIT_OK


def cmd_run(args, log):
    load_all()

    # ---- 1. 加载 job（可选）
    job = None
    if getattr(args, "job", None):
        try:
            job = load_job(args.job)
        except ConfigError as e:
            log.error(str(e))
            return EXIT_CONFIG
    args._job = job

    # ---- 2. 加载配置
    if job is not None:
        # job 模式：配置完全来自 job.config（不再要求 app/config 里有文件）
        cfg = dict(job.config)
        cfg["_configPath"] = job.path
    else:
        try:
            cfg = _resolve_config(args)
        except ConfigError as e:
            log.error(str(e))
            return EXIT_CONFIG

    cfg, applied = apply_env_overrides(cfg)
    cfg["configDir"] = args.config_dir
    if applied:
        log.info("环境变量覆盖: {}".format(", ".join(
            "{}={}".format(k, v) for k, v in applied.items()
        )))

    all_steps = ordered()
    names = [s["name"] for s in all_steps]

    # ---- 3. 决定跑哪些步骤
    # 优先级：--only > job.steps > 默认全跑
    if args.only:
        wanted = [x.strip() for x in args.only.split(",") if x.strip()]
        unknown = [x for x in wanted if x not in names]
        if unknown:
            log.error("未知步骤: {}（可选: {}）".format(", ".join(unknown), ", ".join(names)))
            return EXIT_CONFIG
        selected = [s for s in all_steps if s["name"] in wanted]
    elif job is not None and job.steps:
        unknown = [x for x in job.steps if x not in names]
        if unknown:
            log.error(
                "job 里含未知步骤: {}（可选: {}）".format(", ".join(unknown), ", ".join(names))
            )
            return EXIT_CONFIG
        # 按 job 里给的顺序执行
        by_name = {s["name"]: s for s in all_steps}
        selected = [by_name[n] for n in job.steps]
    else:
        selected = all_steps

    if args.skip:
        skip = set(x.strip() for x in args.skip.split(",") if x.strip())
        selected = [s for s in selected if s["name"] not in skip]

    # job 的其它开关
    if job is not None:
        if job.dry_run and not args.dry_run:
            args.dry_run = True
        if job.keep_going and not args.keep_going:
            args.keep_going = True
        if job.auth_mode and not getattr(args, "auth_mode_set", False):
            args.auth_mode = job.auth_mode
        args.auth_interactive = job.auth_interactive
        if job.log_project:
            args.__dict__["log_project_override"] = job.log_project
        if job.log_name:
            args.__dict__["log_name_override"] = job.log_name

    # ---- Context
    ctx = RunContext(config=cfg, args=args, logger=log, dry_run=args.dry_run)
    ctx.steps_in_plan = selected

    # change request 数据来源：job 内联 > 命令行 > 配置
    if job is not None:
        ctx.inline_change_request = job.change_request
        ctx.cr_file = job.cr_file
        ctx.cr_id = job.cr_id

    if job is not None:
        log.info("job           : {} ({})".format(job.job_name, job.path))
        for k, v in job.describe().items():
            if k not in ("path",):
                log.info("  {:<18} = {}".format(k, v))
    log.info("run_id       : {}".format(ctx.run_id))
    log.info("project      : {}".format(ctx.project or "(未指定)"))
    log.info("log file     : {}".format(args.log_file or "(未指定)"))
    log.info("dry-run      : {}".format(args.dry_run))
    log.info("步骤: {}".format(", ".join(s["name"] for s in selected)))

    # ---- 前置检查：需要凭据的步骤
    for s in selected:
        if not s["requires_auth"]:
            continue
        if ctx.dry_run:
            continue
        adc = ctx.gcloud.detect_adc()
        if not adc["found"]:
            log.error(
                "步骤 {} 需要 ADC，但未检测到（{}）。"
                "请先执行: python3 main.py run --only auth".format(s["name"], adc.get("path"))
            )
            return EXIT_AUTH

    # ---- 执行
    results = []
    failed = False
    rc_exit = EXIT_OK

    for i, s in enumerate(selected, 1):
        log.info("")
        log.info("=" * 68)
        log.info("STEP {}/{}  [{}] {}".format(i, len(selected), s["name"], s["desc"]))
        log.info("=" * 68)
        t0 = time.time()
        try:
            rc = s["func"](ctx)
            ok = rc == 0
        except ValidationError as e:
            log.error("校验失败: {}".format(e))
            ok = False
            rc_exit = EXIT_VALIDATION
        except AuthError as e:
            log.error("认证失败: {}".format(e))
            ok = False
            rc_exit = EXIT_AUTH
        except ConfigError as e:
            log.error("配置错误: {}".format(e))
            ok = False
            rc_exit = EXIT_CONFIG
        except ObflowError as e:
            log.error("步骤失败: {}".format(e))
            ok = False
        except KeyboardInterrupt:
            log.error("被用户中断")
            raise
        except Exception as e:
            log.error("步骤异常: {}: {}".format(type(e).__name__, e))
            if args.verbose:
                log.debug(traceback.format_exc())
            ok = False
        elapsed = round(time.time() - t0, 2)
        results.append({
            "step": s["name"],
            "ok": ok,
            "elapsedSec": elapsed,
        })
        if not ok:
            failed = True
            if rc_exit == EXIT_OK:
                rc_exit = EXIT_ERROR
            if not args.keep_going:
                log.error("中止后续步骤（--keep-going 可强制继续）")
                break
        else:
            log.info("步骤 {} 成功 ({}s)".format(s["name"], elapsed))

    # ---- 汇总
    log.info("")
    log.info("=" * 68)
    log.info("汇总 (run_id={}, 总耗时 {}s)".format(ctx.run_id, ctx.elapsed()))
    for r in results:
        log.info("  {:<14} {:<6} {}s".format(
            r["step"], "OK" if r["ok"] else "FAIL", r["elapsedSec"]
        ))
    if ctx.artifacts:
        log.info("产出:")
        for k, v in ctx.artifacts.items():
            log.info("  {} = {}".format(k, json.dumps(v, ensure_ascii=False, default=str)))
    log.info("=" * 68)

    if failed:
        log.error("结果: FAILED")
        return rc_exit if rc_exit != EXIT_OK else EXIT_ERROR
    log.info("结果: SUCCESS")
    return EXIT_OK


# ---------------------------------------------------------------- main

def main(argv=None):
    parser = build_parser()
    argv = list(sys.argv[1:] if argv is None else argv)

    # ---- 零参数友好：没给子命令时，如果能找到 job 文件就跑 run
    if not argv or argv[0].startswith("-"):
        job_auto = _discover_job()
        if job_auto:
            argv = ["run", "--job", job_auto] + argv
        else:
            argv = ["run"] + argv
    elif argv[0] == "run" and "--job" not in argv:
        # `run` 但没显式给 --job → 自动发现（容器里 JOB_FILE 或挂载的 job.json）
        job_auto = _discover_job()
        if job_auto:
            argv = ["run", "--job", job_auto] + argv[1:]

    args = parser.parse_args(argv)
    if not args.command:
        parser.print_help()
        return EXIT_ERROR

    # ---- 日志装配（在跑之前就建好，保证配置错误也能留痕）
    log_file = None
    if args.command == "run":
        log_file = _resolve_log_file(args)
        args.log_file = log_file
    logger, handlers = build_logger(
        verbose=getattr(args, "verbose", False),
        log_file=log_file,
    )
    log = logger

    # Cloud Logging（仅 run 命令；认证失败自动降级）
    if args.command == "run" and not args.no_cloud_log:
        try:
            cfg_for_log = {}
            # job 模式的配置在 job 里
            job_probe = getattr(args, "_job", None)
            if job_probe is not None:
                cfg_for_log = dict(job_probe.config)
            else:
                try:
                    cfg_for_log, _ = apply_env_overrides(_resolve_config(args))
                except ConfigError:
                    pass
            project = (
                cfg_for_log.get("logProjectId")
                or cfg_for_log.get("secretProjectId")
                or args.project
                or os.environ.get("SECRET_PROJECT_ID")
            )
            log_name = "obflow"
            if job_probe is not None and job_probe.log_name:
                log_name = job_probe.log_name
            if project:
                client = CloudLoggingAdapter(project, log_name=log_name, log=log)
                if client.available:
                    # 重新装配：把 Cloud handler 挂上
                    logger, handlers = build_logger(
                        verbose=getattr(args, "verbose", False),
                        log_file=log_file,
                        cloud_client=client,
                        log_project=project,
                        batch_size=args.log_batch_size,
                        flush_interval=args.log_flush_interval,
                    )
                    log = logger
        except Exception as e:
            log.warning("Cloud Logging 装配失败: {}".format(e))

    try:
        if args.command == "run":
            return cmd_run(args, log)
        if args.command == "steps" or args.command == "list":
            return cmd_steps(args, log)
        if args.command == "env":
            return cmd_env(args, log)
    except KeyboardInterrupt:
        log.error("被用户中断")
        return EXIT_INTERRUPT
    except Exception as e:
        log.error("执行失败: {}: {}".format(type(e).__name__, e))
        if getattr(args, "verbose", False):
            log.debug(traceback.format_exc())
        return EXIT_ERROR
    finally:
        # 退出前把残余日志刷到 Cloud Logging
        close_handlers(log)

    return EXIT_OK
