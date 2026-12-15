# 模拟过程记录：用一个「会不停打日志」的服务来验证 lnav

- 日期：2026-12-15
- 环境：macOS（Darwin 24/27 arm64）、Python 3.15.2、lnav 0.14.1（Homebrew）
- 目标：跑一个 Python 程序不停输出日志，另一边不停请求它，
  用 lnav 看到「实时跟随 + 事后统计」的效果，并把这套动作脚本化、可重复。

## 1. 整体设计

```text
                 ┌────────────────────────────┐
   loadgen.py ───▶  app.py (:8088)  JSON 日志 ├──▶ logs/app.jsonl
   (压测客户端)      │                            ├──▶ logs/app.stdout.log
                 │  └─ 后台心跳线程(worker.queue)│
                 │                              │
                 └────────────────────────────┘
                 ┌────────────────────────────┐
   loadgen.py ───▶  app.py (:8089) 文本日志 ├──▶ logs/app.txt
                 └────────────────────────────┘

                 logs/*  ──▶  lnav  (LOG / HISTOGRAM / SQL 视图)
```

三个组件：

| 组件 | 职责 | 关键点 |
|:---|:---|:---|
| `app.py` | 模拟业务服务 | 每请求一行 access log；每秒一行心跳；`/api/boom` 抛异常带堆栈；`/api/slow` 故意慢 0.5~1.5s |
| `loadgen.py` | 压测客户端 | 固定 QPS + 多线程；混合打 /api/work、/api/slow、/api/boom、/api/whatever；把每次请求结果也写成日志 |
| `run-demo.sh` | 编排 | start / load / stop / status，PID 写在 `logs/*.pid` |

日志字段（JSON 路）：

```json
{"timestamp": "2026-12-15T02:52:15.444Z", "level": "INFO", "logger": "http.access",
 "message": "GET /api/work -> 200", "method": "GET", "path": "/api/work",
 "http_status": 200, "duration_ms": 1.23, "client": "127.0.0.1", "trace_id": "b7f1c0d9e2a4"}
```

## 2. 一次完整执行（实测输出）

```bash
$ ./run-demo.sh start
✔ 服务已启动：JSON :8088  纯文本 :8089

$ ./run-demo.sh load 12
=== loadgen summary ===
{
  "total": 182,
  "ok": 83,
  "failed": 99,
  "p50_ms": 1.98,
  "p95_ms": 1324.18,
  "p99_ms": 1468.7,
  "max_ms": 1485.79
}
```

（失败数偏高是故意的：`--mix` 会把请求分散到 500 / 404 / 慢接口上。）

```bash
$ wc -l logs/app.jsonl logs/app.txt logs/loadgen.log logs/loadgen-text.log
     212 logs/app.jsonl
     427 logs/app.txt
     183 logs/loadgen.log
     194 logs/loadgen-text.log
```

```bash
$ ./lnav-headless.sh
### 1) lnav 识别到的日志格式
   log_format        n
example_app_json        211
example_app_text        222
rust_tracing_log        377

### 2) 各文件按级别计数
log_level     n
info             311
error            293
warning          206

### 3) HTTP 状态码分布（自定义 JSON 格式定义的列）
http_status     n
        200         84
        404         55
        500         44
     <NULL>         28

### 4) 最慢的 5 个请求
         log_time            path    duration_ms
2026-12-15 10:52:15.444000 /api/slow     1483.68
2026-12-15 10:52:26.544000 /api/slow     1478.92
2026-12-15 10:52:16.981000 /api/slow     1467.22
2026-12-15 10:52:17.396000 /api/slow     1466.76
2026-12-15 10:52:20.911000 /api/slow      1418.1

### 5) 每分钟请求数
  minute       n
     10:52        812
```

值得注意的三点：

1. `all_logs` 把 4 个文件合并成一张表统计 —— 这就是 lnav 的多文件时间轴能力；
2. `<NULL>` 那几行是非 access 日志（心跳、启动、压测摘要）没有 `http_status` 字段，
   说明自定义格式里 `value` 的字段声明是「按出现与否」生效的；
3. `rust_tracing_log` 是 lnav 内置的 JSON-lines 格式 —— 我们的 `loadgen.log` 没写
   `file-pattern` 限定，所以被内置格式接管了。这正好证明「格式优先级」是可观察的。

## 3. 交互界面里怎么玩

```bash
$ ./lnav-view.sh
```

- 直接看：`i` 进直方图，能看到红色（ERROR）条带集中在某段时间；
- `e` 跳到下一个 ERROR，会停在 `/api/boom` 那条带 Python 堆栈的日志；
- `/api/boom` 搜索所有相关行；
- 按 `;` 然后输入 SQL：`;SELECT http_status, count(*) n FROM example_app_json GROUP BY http_status`
- `;` 之后按 `p` 可以临时显示解析出来的字段名，照着写 SQL 更省事；
- `:filter-in 500` 只留 5xx；`Ctrl-F` 一键关掉所有过滤器；
- `:write-jsonlines-to /tmp/out.jsonl` 把筛选结果导出给别的工具。

## 4. 踩坑记录（本次实测）

### 4.1 JSON 字段名：时间戳必须叫 `timestamp`

一开始用 `ts` 作为时间字段，lnav 能识别文件但**不认时间**，级别列全是 `-`；
改成 `timestamp` 后立刻正常：

```text
2026-12-15T10:45:18.928+0800 -          ← ts：时间对、级别空
  message: demo-app starting

2026-12-15T10:45:18.928+0800 [INFO ]    ← timestamp：级别也对
  message: demo-app starting
```

### 4.2 字段名 `status` 会顶替级别列

日志里用 `"status": 200` 表示 HTTP 状态码时，lnav 把 `status` 当成了级别，
界面级别列直接显示 `200` / `404`。改名成 `http_status` 后恢复正常。

### 4.3 自定义格式文件的写法：先抄内置格式

一开始凭印象写了 `"regex": {"pattern": ...}`、`"timestamp": {"format": ...}`、
`"level": "level"` 这类写法，lnav 一律报 warning，格式根本不被采用。

正确做法（也是最快的方法）：抄一份内置格式的样例：

```bash
ls ~/.config/lnav/formats/default/ | head
cat ~/.config/lnav/formats/default/glog_log.json.sample
```

要点：`regex` 下面是「正则名 → 对象」；时间用 `timestamp` 命名捕获组自动识别；
级别用 `level-field` + `level` 映射表；字段类型用 `value` 声明。

另外 `lnav 0.14.1` 不认 `timestamp-format`、`value.*.unit.unit` 这些新版本字段，
只给 warning；用 `lnav -W -n -I <dir> <file>` 可以把格式相关的警告全打出来。

### 4.4 格式优先级：用 `file-pattern` 限定

纯文本日志最初被内置 `syslog_log` 抢走（`syslog_log` 的匹配比较宽松）。
加上 `"file-pattern": "app\\.txt$"` 后，自定义格式才稳定生效：

```sql
SELECT log_format, count(*) FROM all_logs GROUP BY log_format;
-- example_app_json / example_app_text / rust_tracing_log
```

### 4.5 命令名是 `:write-to` 不是 `:write-to-file`

```text
error: unknown command: “write-to-file”
```

用 `lnav -n -c ':help' <file>` 可以把 5000 多行的内置帮助导出下来查，
里面列出了所有命令的正确拼写。

### 4.6 SQL 表名：格式名即表名

`;SELECT ... FROM lnav_log` 报 `no such table`。实际可用的是：

- `all_logs`：所有日志的并集（跨文件统计用这个）；
- 每个格式一张表，表名 = 格式文件里的顶层 key（本例 `example_app_json` / `example_app_text`）；
- `lnav_views` / `lnav_file` / `environ` 等系统表。

查表结构：`lnav -n -c ';.schema' <file>`。

### 4.7 headless 模式也能跑 SQL 并打印结果

`lnav -n -c ';SELECT ...'` 的查询结果会直接打到 stdout（表格形式），
所以 lnav 完全能当「日志版 awk/sqllite」用在 CI 脚本里。

## 5. 结论

1. lnav 对 JSON-lines 的支持很好，**前提是字段名对**（`timestamp` / `level` / `message`）；
2. 自定义格式用「抄内置样例 + `file-pattern` 限定」最快，格式文件写法见 `docs/lnav-usage.md`；
3. `lnav -n` + SQL 让 lnav 具备脚本化分析能力，适合放进巡检脚本；
4. 多文件按时间合并 + 直方图，是 lnav 相对 `tail -f` / `grep` 最明显的优势。

## 6. 清理

```bash
./run-demo.sh stop
rm -rf logs/*
```
