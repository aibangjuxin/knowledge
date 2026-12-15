#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
demo-app —— 一个会「不停输出日志」的模拟 HTTP 服务（专门用来喂 lnav）

它会同时做三件事：
  1. 对外提供 HTTP 接口，收到请求就打印一行结构化日志（access log）；
  2. 后台线程周期性打印心跳 / 队列水位日志（让它看起来像一个真实服务）；
  3. 把同样的日志写到 logs/ 目录下的文件里，方便 lnav 直接打开。

用法：
    python3 app.py --port 8088 --format json     # JSON Lines（lnav 内置支持）
    python3 app.py --port 8089 --format text     # 纯文本（配合自定义 lnav 格式）

接口：
    GET /health        健康检查，永远 200
    GET /api/work      正常业务，约 5% 概率报 500
    GET /api/slow      故意慢（0.5~1.5s）
    GET /api/boom      故意抛异常（日志里带堆栈，lnav 会折叠成可展开视图）
    GET /api/whatever  404
"""

import argparse
import json
import os
import random
import signal
import sys
import threading
import time
import traceback
import uuid
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

HERE = os.path.dirname(os.path.abspath(__file__))
LOG_DIR = os.path.join(HERE, "logs")


def now_iso():
    """UTC ISO8601，毫秒精度，末尾带 Z（lnav / jq 都好解析）"""
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")


class Emitter:
    """同时把日志写到 stdout 和文件；stdout 让 lnav -e 能实时跟，文件让 lnav 能事后分析。"""

    def __init__(self, path=None, fmt="json"):
        self.fmt = fmt
        self._lock = threading.Lock()
        self._fh = None
        if path:
            os.makedirs(os.path.dirname(path), exist_ok=True)
            self._fh = open(path, "a", encoding="utf-8", buffering=1)

    @staticmethod
    def _to_text(rec):
        head = "%s %-5s %-12s %s" % (rec["timestamp"], rec["level"], rec["logger"], rec["message"])
        extra = " ".join(
            "%s=%s" % (k, json.dumps(v, ensure_ascii=False) if isinstance(v, (dict, list)) else v)
            for k, v in rec.items()
            if k not in ("ts", "level", "logger", "message")
        )
        return head + (" " + extra if extra else "")

    def emit(self, level, logger, message, **fields):
        rec = {"timestamp": now_iso(), "level": level, "logger": logger, "message": message}
        rec.update(fields)
        line = json.dumps(rec, ensure_ascii=False) if self.fmt == "json" else self._to_text(rec)
        with self._lock:
            sys.stdout.write(line + "\n")
            sys.stdout.flush()
            if self._fh:
                self._fh.write(line + "\n")
                self._fh.flush()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "demo-app/1.0"
    emitter = None  # 由 main 注入

    def log_message(self, fmt, *args):  # 关掉 BaseHTTPRequestHandler 自带的 stderr 日志
        pass

    def do_GET(self):
        started = time.perf_counter()
        parsed = urlparse(self.path)
        path = parsed.path
        query = parse_qs(parsed.query)
        trace_id = uuid.uuid4().hex[:12]
        status, level, body = 200, "INFO", b'{"ok":true}'
        extra = {}
        try:
            if path == "/health":
                body = b'{"status":"ok"}'
            elif path == "/api/work":
                time.sleep(float(query.get("delay", ["0"])[0]))
                if random.random() < 0.05:
                    raise RuntimeError("simulated downstream failure")
                body = json.dumps({"items": ["a", "b", "c"], "trace_id": trace_id}).encode()
            elif path == "/api/slow":
                time.sleep(random.uniform(0.5, 1.5))
                body = b'{"slow":true}'
            elif path == "/api/boom":
                raise ValueError("simulated unhandled exception")
            else:
                status, level = 404, "WARN"
                body = b'{"error":"not found"}'
        except Exception as exc:
            status, level = 500, "ERROR"
            body = json.dumps({"error": str(exc), "trace_id": trace_id}).encode()
            extra["stack_trace"] = traceback.format_exc()

        duration_ms = round((time.perf_counter() - started) * 1000, 2)
        if duration_ms > 500:
            level = "WARN"
        try:
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("X-Trace-Id", trace_id)
            self.end_headers()
            self.wfile.write(body)
        except BrokenPipeError:
            pass

        self.emitter.emit(
            level,
            "http.access",
            "%s %s -> %d" % (self.command, path, status),
            method=self.command,
            path=path,
            http_status=status,
            duration_ms=duration_ms,
            client=self.client_address[0],
            trace_id=trace_id,
            **extra
        )


def heartbeat(emitter, stop_event):
    """后台心跳线程：制造与请求无关的日志流，方便在 lnav 里做过滤演示。"""
    depth = 0
    while not stop_event.wait(1.0):
        depth = max(0, depth + random.randint(-2, 3))
        level = "WARN" if depth > 8 else "INFO"
        emitter.emit(
            level,
            "worker.queue",
            "queue depth=%d" % depth,
            queue_depth=depth,
            worker="worker-1",
        )


def main():
    ap = argparse.ArgumentParser(description="demo app for lnav")
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=8088)
    ap.add_argument("--format", choices=["json", "text"], default="json")
    ap.add_argument("--log-file", default=None, help="日志文件路径，默认 logs/app.<jsonl|txt>")
    args = ap.parse_args()

    if args.log_file is None:
        suffix = "jsonl" if args.format == "json" else "txt"
        args.log_file = os.path.join(LOG_DIR, "app." + suffix)

    emitter = Emitter(args.log_file, args.format)
    Handler.emitter = emitter

    emitter.emit("INFO", "app.boot", "demo-app starting",
                 host=args.host, port=args.port, format=args.format, log_file=args.log_file)

    httpd = ThreadingHTTPServer((args.host, args.port), Handler)
    httpd.daemon_threads = True

    stop_event = threading.Event()
    t = threading.Thread(target=heartbeat, args=(emitter, stop_event), daemon=True)
    t.start()

    def shutdown(*_):
        emitter.emit("INFO", "app.shutdown", "demo-app stopping")
        stop_event.set()
        threading.Thread(target=httpd.shutdown, daemon=True).start()

    signal.signal(signal.SIGINT, shutdown)
    signal.signal(signal.SIGTERM, shutdown)

    try:
        httpd.serve_forever(poll_interval=0.2)
    finally:
        stop_event.set()
        httpd.server_close()
        emitter.emit("INFO", "app.exit", "demo-app exited")


if __name__ == "__main__":
    main()
