"""
步骤：把本地日志文件整体上传到 Cloud Logging。

用途：
  * 运行期间是「增量写」（见 logging_setup.py），保证中途挂掉也有日志；
  * 运行结束后再把完整日志文件补传一次，得到一份完整的「现场快照」，
    里面包含增量写入来不及覆盖的上下文（比如 banner、配置摘要）。

日志本身已经在实时写 Cloud Logging，这一步是**补传**，用同一个
log_name 和 run_id label，检索时用 label 过滤即可去重。
"""

import os

from ..adapters.cloud_logging import CloudLoggingAdapter
from . import step


@step(
    "log-upload",
    desc="把本地日志文件补传到 Cloud Logging（完整快照）",
    requires_auth=True,
    order=90,
)
def run(ctx):
    log = ctx.log
    log_file = ctx.log_file()
    if not log_file or not os.path.exists(log_file):
        log.warning("没有本地日志文件可上传，跳过")
        return 0

    project = ctx.log_project
    if not project:
        log.warning("未指定日志 project（logProjectId / secretProjectId），跳过上传")
        return 0

    adapter = CloudLoggingAdapter(project, log_name="obflow", log=log)
    if not adapter.available:
        log.warning("Cloud Logging 不可用，跳过上传")
        return 0

    with open(log_file, "r", encoding="utf-8") as f:
        lines = [ln.rstrip("\n") for ln in f if ln.strip()]

    entries = [
        {
            "severity": "DEFAULT",
            "jsonPayload": {"message": ln, "source": "logfile-snapshot"},
            "labels": {"run_id": ctx.run_id, "module": "logfile"},
        }
        for ln in lines
    ]

    # 分批写，避免单次请求过大
    batch = 100
    total = 0
    for i in range(0, len(entries), batch):
        adapter.write_entries(entries=entries[i:i + batch])
        total += len(entries[i:i + batch])
    log.info("已上传 {} 行日志到 Cloud Logging (project={})".format(total, project))
    return 0
