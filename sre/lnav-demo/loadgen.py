#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
loadgen —— 持续压测 demo-app 的请求生成器

一边不停打请求，一边把每次请求的结果写成日志（logs/loadgen.log），
这样 lnav 里可以同时看「服务端日志」和「客户端日志」两个文件。

用法：
    python3 loadgen.py --url http://127.0.0.1:8088/api/work --duration 30 --rps 20
    python3 loadgen.py --url http://127.0.0.1:8088/api/boom --duration 10 --rps 5 --mix
"""

import argparse
import json
import os
import random
import threading
import time
import urllib.error
import urllib.request
from datetime import datetime, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
LOG_DIR = os.path.join(HERE, "logs")


def now_iso():
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")


class Writer:
    def __init__(self, path):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        self._fh = open(path, "a", encoding="utf-8", buffering=1)
        self._lock = threading.Lock()

    def write(self, line):
        with self._lock:
            sys.stdout.write(line + "\n")
            sys.stdout.flush()
            self._fh.write(line + "\n")
            self._fh.flush()


import sys  # noqa: E402  (放在 Writer 之后仅为了可读性)


class Stats:
    def __init__(self):
        self.lock = threading.Lock()
        self.total = 0
        self.ok = 0
        self.failed = 0
        self.latencies = []

    def add(self, status, latency_ms):
        with self.lock:
            self.total += 1
            if 200 <= status < 400:
                self.ok += 1
            else:
                self.failed += 1
            self.latencies.append(latency_ms)

    def percentile(self, p):
        if not self.latencies:
            return 0.0
        data = sorted(self.latencies)
        idx = min(len(data) - 1, int(round(p / 100.0 * len(data))) - 1)
        return data[max(idx, 0)]

    def report(self):
        with self.lock:
            return {
                "total": self.total,
                "ok": self.ok,
                "failed": self.failed,
                "p50_ms": round(self.percentile(50), 2),
                "p95_ms": round(self.percentile(95), 2),
                "p99_ms": round(self.percentile(99), 2),
                "max_ms": round(max(self.latencies), 2) if self.latencies else 0.0,
            }


def worker(url, stop_at, stats, writer, mix):
    while time.time() < stop_at:
        target = url
        if mix:
            target = random.choice([url, url.replace("/api/work", "/api/slow"),
                                    url.replace("/api/work", "/api/boom"),
                                    url.replace("/api/work", "/api/whatever")])
        started = time.perf_counter()
        status = 0
        err = ""
        try:
            req = urllib.request.Request(target, headers={"User-Agent": "demo-loadgen/1.0"})
            with urllib.request.urlopen(req, timeout=10) as resp:
                resp.read()
                status = resp.status
        except urllib.error.HTTPError as e:
            status = e.code
            err = e.reason or ""
        except Exception as e:  # 连接失败等
            err = str(e)
        latency = (time.perf_counter() - started) * 1000
        stats.add(status, latency)
        level = "INFO" if 200 <= status < 400 else "ERROR"
        rec = {
            "timestamp": now_iso(),
            "level": level,
            "logger": "loadgen.client",
            "message": "%s -> %d" % (target, status),
            "url": target,
            "http_status": status,
            "latency_ms": round(latency, 2),
            "error": err,
        }
        writer.write(json.dumps(rec, ensure_ascii=False))
        time.sleep(0.01)


def main():
    ap = argparse.ArgumentParser(description="demo load generator for lnav")
    ap.add_argument("--url", default="http://127.0.0.1:8088/api/work")
    ap.add_argument("--duration", type=float, default=30, help="压测持续秒数")
    ap.add_argument("--rps", type=float, default=20, help="目标 QPS")
    ap.add_argument("--concurrency", type=int, default=4)
    ap.add_argument("--mix", action="store_true", help="混合多种路径（慢/异常/404）")
    ap.add_argument("--log-file", default=os.path.join(LOG_DIR, "loadgen.log"))
    args = ap.parse_args()

    writer = Writer(args.log_file)
    stats = Stats()
    stop_at = time.time() + args.duration
    threads = []
    per_worker_interval = 1.0 / max(args.rps / args.concurrency, 0.01)

    for i in range(args.concurrency):
        t = threading.Thread(target=worker, args=(args.url, stop_at, stats, writer, args.mix))
        t.daemon = True
        t.start()
        threads.append(t)
        time.sleep(per_worker_interval)

    for t in threads:
        t.join()

    summary = stats.report()
    writer.write(json.dumps({"timestamp": now_iso(), "level": "INFO", "logger": "loadgen.summary",
                             "message": "load test finished", **summary}, ensure_ascii=False))
    print("\n=== loadgen summary ===")
    print(json.dumps(summary, indent=2))


if __name__ == "__main__":
    main()
