#!/usr/bin/env bash
# =============================================================================
# run-demo.sh —— lnav 演示的一键脚本
#
#   ./run-demo.sh start          启动模拟服务（JSON + 纯文本两路），后台常驻
#   ./run-demo.sh load [秒数]    发起压测（默认 30 秒），持续写日志
#   ./run-demo.sh stop           停止服务并清理 PID
#   ./run-demo.sh status         查看状态
#   ./run-demo.sh all            start + load + 提示如何打开 lnav（默认动作）
#
# 环境变量：PORT(8088) PORT_TEXT(8089) DURATION(30) RPS(15) CONCURRENCY(4)
# =============================================================================
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$DIR"

PORT="${PORT:-8088}"
PORT_TEXT="${PORT_TEXT:-8089}"
DURATION="${DURATION:-30}"
RPS="${RPS:-15}"
CONCURRENCY="${CONCURRENCY:-4}"
PY="${PYTHON:-python3}"

LOG_DIR="$DIR/logs"
mkdir -p "$LOG_DIR"

start_app() {
    stop_app >/dev/null 2>&1 || true
    rm -f "$LOG_DIR"/*.log "$LOG_DIR"/*.jsonl "$LOG_DIR"/*.txt

    # 路 1：JSON Lines 日志
    nohup "$PY" app.py --port "$PORT" --format json \
        >"$LOG_DIR/app.stdout.log" 2>&1 &
    echo $! > "$LOG_DIR/app.json.pid"

    # 路 2：纯文本日志（用自定义 lnav 格式解析）
    nohup "$PY" app.py --port "$PORT_TEXT" --format text \
        >"$LOG_DIR/app.text.stdout.log" 2>&1 &
    echo $! > "$LOG_DIR/app.txt.pid"

    for _ in $(seq 1 50); do
        if curl -fsS "http://127.0.0.1:$PORT/health" >/dev/null 2>&1 &&
           curl -fsS "http://127.0.0.1:$PORT_TEXT/health" >/dev/null 2>&1; then
            echo "✔ 服务已启动：JSON :$PORT  纯文本 :$PORT_TEXT"
            return 0
        fi
        sleep 0.2
    done
    echo "✘ 服务启动失败，见 $LOG_DIR/app.stdout.log" >&2
    return 1
}

stop_app() {
    for f in "$LOG_DIR"/*.pid; do
        [ -e "$f" ] || continue
        pid="$(cat "$f")"
        if kill -0 "$pid" 2>/dev/null; then
            kill "$pid" 2>/dev/null || true
        fi
        rm -f "$f"
    done
    echo "✔ 服务已停止"
}

run_load() {
    local dur="${1:-$DURATION}"
    # 路 1：打 JSON 服务（前台，顺便打印统计摘要）
    "$PY" loadgen.py \
        --url "http://127.0.0.1:$PORT/api/work" \
        --duration "$dur" --rps "$RPS" --concurrency "$CONCURRENCY" --mix \
        --log-file "$LOG_DIR/loadgen.log"
    # 路 2：同时打纯文本服务，让两种格式的日志都有数据
    "$PY" loadgen.py \
        --url "http://127.0.0.1:$PORT_TEXT/api/work" \
        --duration "$dur" --rps "$RPS" --concurrency "$CONCURRENCY" --mix \
        --log-file "$LOG_DIR/loadgen-text.log" >/dev/null &
    wait
}

status() {
    for f in "$LOG_DIR"/*.pid; do
        [ -e "$f" ] || continue
        pid="$(cat "$f")"
        if kill -0 "$pid" 2>/dev/null; then
            echo "● $(basename "$f") pid=$pid 运行中"
        else
            echo "○ $(basename "$f") pid=$pid 未运行"
        fi
    done
    ls -l "$LOG_DIR" 2>/dev/null || true
}

case "${1:-all}" in
    start)  start_app ;;
    load)   run_load "${2:-$DURATION}" ;;
    stop)   stop_app ;;
    status) status ;;
    all)
        start_app
        run_load "${2:-$DURATION}"
        echo
        echo "接下来可以："
        echo "  实时看：  ./lnav-view.sh          # lnav 打开日志目录（会自动跟随新日志）"
        echo "  实时跟：  ./lnav-live.sh          # lnav 直接跟踪 python 进程的 stdout"
        echo "  事后分析：./lnav-headless.sh       # 无界面模式跑 SQL 汇总"
        echo "  停止服务：./run-demo.sh stop"
        ;;
    *)
        echo "用法: $0 {start|load|stop|status|all}" >&2
        exit 1
        ;;
esac
