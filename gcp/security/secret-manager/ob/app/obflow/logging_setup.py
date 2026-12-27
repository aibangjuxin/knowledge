"""
日志层：一次运行的三路输出（控制台 / 本地文件 / Cloud Logging）。

关于「什么时候写日志」的结论（回答你的问题）：

  逐步写入，但**批量刷盘**。

  * 不批量：每条日志一次 API 调用 → 一次 onboarding 几百条 → 几百次
    writeEntries 调用，延迟高、容易撞配额，且日志刷屏式写入没有意义。
  * 不逐步：等全部跑完再写 → 任务中途挂掉/被 kill，一行日志都没有，
    这正是你最怕的情况（onboarding 是长任务，跑到一半失败很常见）。
  * 采用：内存队列攒够 N 条 或 超过 T 秒 就 flush 一次（后台线程），
    进程退出前再强制 flush 一次；单条日志延迟上界 = flush 间隔。

  所以「逐步写 + 定期批量提交」是折中点：任务中途挂了也已经有日志落地，
  且 API 调用量可控。本地文件是同步写的，日志文件即完整现场。

依赖：
  * Cloud Logging 用官方 SDK（google-cloud-logging），没装就自动降级为
    「只写本地 + 控制台」，不阻塞主流程。
  * 写日志用的凭据 = 当前 gcloud 登录账号的 ADC。
"""

import logging
import os
import queue
import sys
import threading
import time

LOG_FORMAT = "%(asctime)s %(levelname)-5s [%(name)s] %(message)s"
DATE_FORMAT = "%Y-%m-%d %H:%M:%S"


# ---------------------------------------------------------------- 本地文件

class LocalFileHandler(logging.Handler):
    """同步写本地文件：日志文件 = 事后复盘的现场。"""

    def __init__(self, path):
        super().__init__()
        self.path = path
        os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
        self._fh = open(path, "a", encoding="utf-8")

    def emit(self, record):
        try:
            self._fh.write(self.format(record) + "\n")
            self._fh.flush()   # 关键：flush，进程被 kill 也不丢
        except Exception:
            pass

    def close(self):
        try:
            self._fh.close()
        except Exception:
            pass
        super().close()


# ---------------------------------------------------------------- Cloud Logging

class CloudLoggingHandler(logging.Handler):
    """
    把日志批量写进 Cloud Logging（Stackdriver Logging）。

    设计：
      * 后台线程消费队列，满足 batch_size / flush_interval 任一条件就提交；
      * 提交失败不抛异常、不阻塞主流程（最多重试 1 次）；
      * 进程退出时 flush() 把残余日志写出去。
    """

    def __init__(self, client, project_id, log_name, batch_size=20, flush_interval=5.0):
        super().__init__()
        self.client = client
        self.project_id = project_id
        self.log_name = log_name
        self.batch_size = batch_size
        self.flush_interval = flush_interval
        self._q = queue.Queue()
        self._stop = threading.Event()
        self._lock = threading.Lock()
        self._buffer = []
        self._last_flush = time.time()
        self._dropped = 0
        self._thread = threading.Thread(target=self._worker, name="cloud-log", daemon=True)
        self._thread.start()

    # ---- logging.Handler 接口 ----

    def emit(self, record):
        try:
            entry = {
                "severity": "DEFAULT",
                "jsonPayload": {
                    "message": record.getMessage(),
                    "level": record.levelname,
                    "logger": record.name,
                },
                "labels": {"module": record.name},
            }
            self._q.put_nowait(entry)
        except Exception:
            self._dropped += 1

    # ---- 后台线程 ----

    def _worker(self):
        while True:
            timeout = max(0.1, self.flush_interval)
            try:
                entry = self._q.get(timeout=timeout)
                with self._lock:
                    self._buffer.append(entry)
                    need_flush = (
                        len(self._buffer) >= self.batch_size
                        or (time.time() - self._last_flush) >= self.flush_interval
                    )
                if need_flush:
                    self._flush_buffer()
            except queue.Empty:
                with self._lock:
                    need_flush = bool(self._buffer)
                if need_flush:
                    self._flush_buffer()
            except Exception:
                pass
            if self._stop.is_set() and self._q.empty():
                break
        self._flush_buffer()

    def _flush_buffer(self):
        with self._lock:
            if not self._buffer:
                self._last_flush = time.time()
                return
            batch = self._buffer[:]
            self._buffer = []
            self._last_flush = time.time()
        try:
            self.client.write_entries(entries=batch, log_name=self.log_name)
        except Exception:
            # 失败就丢这一批（最多重试一次），绝不因日志失败让主流程挂掉
            try:
                time.sleep(0.5)
                self.client.write_entries(entries=batch, log_name=self.log_name)
            except Exception:
                self._dropped += len(batch)

    def flush(self):
        """把队列里还没进 buffer 的条目挪进 buffer 并提交。"""
        while True:
            try:
                entry = self._q.get_nowait()
                with self._lock:
                    self._buffer.append(entry)
            except queue.Empty:
                break
        self._flush_buffer()

    def close(self):
        self.flush()
        self._stop.set()
        super().close()

    @property
    def dropped(self):
        return self._dropped


# ---------------------------------------------------------------- 装配

def build_logger(
    name="obflow",
    level=logging.INFO,
    verbose=False,
    log_file=None,
    cloud_client=None,
    log_project=None,
    log_name="obflow",
    batch_size=20,
    flush_interval=5.0,
):
    """
    返回 (logger, handlers)。handlers 需要在退出前 close()（尤其 Cloud 那个）。
    """
    logger = logging.getLogger(name)
    logger.setLevel(logging.DEBUG if verbose else level)
    logger.propagate = False
    logger.handlers = []

    fmt = logging.Formatter(LOG_FORMAT, DATE_FORMAT)
    handlers = []

    # 控制台
    ch = logging.StreamHandler(sys.stdout)
    ch.setFormatter(fmt)
    ch.setLevel(logging.DEBUG if verbose else logging.INFO)
    logger.addHandler(ch)
    handlers.append(ch)

    # 本地文件（同步）
    if log_file:
        fh = LocalFileHandler(log_file)
        fh.setFormatter(fmt)
        fh.setLevel(logging.DEBUG)
        logger.addHandler(fh)
        handlers.append(fh)

    # Cloud Logging（可选，异步批量）
    if cloud_client and log_project:
        clh = CloudLoggingHandler(
            cloud_client,
            log_project,
            log_name,
            batch_size=batch_size,
            flush_interval=flush_interval,
        )
        clh.setFormatter(fmt)
        clh.setLevel(logging.INFO)
        logger.addHandler(clh)
        handlers.append(clh)

    return logger, handlers


def close_handlers(logger):
    for h in list(logger.handlers):
        try:
            h.flush()
        except Exception:
            pass
        try:
            h.close()
        except Exception:
            pass
    logger.handlers = []
