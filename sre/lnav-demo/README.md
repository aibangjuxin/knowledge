# lnav 日志查看实验环境（demo）

> 一句话：本地起一个「会不停打日志」的模拟服务 + 一个压测客户端，
> 用 [lnav](https://lnav.org/) 实时观察 / 事后分析它的输出。

lnav 是一个终端里的日志查看器：它会自动识别日志格式、解析时间戳与级别、
把多个文件按时间轴合并，并内置 SQL 引擎可以直接对日志做聚合统计。
本目录把「产生日志」和「消费日志」两件事都脚本化了，方便反复演练。

## 目录结构

| 路径 | 说明 |
|:---|:---|
| `app.py` | 模拟服务：提供 HTTP 接口，每来一个请求打一行结构化日志；同时有后台心跳线程 |
| `loadgen.py` | 压测客户端：持续打请求，并把每次请求结果写成自己的日志 |
| `run-demo.sh` | 一键脚本：启动 / 压测 / 停止 / 查看状态 |
| `lnav-view.sh` | 用 lnav 打开 logs/ 下的日志（多文件按时间合并，自动跟随新内容） |
| `lnav-live.sh` | 用 lnav 直接跟踪 python 进程的 stdout（`lnav -e`） |
| `lnav-headless.sh` | 无界面模式：把 lnav 当日志分析工具，跑 SQL 汇总 |
| `lnav-config/formats/installed/` | 两个自定义 lnav 日志格式（JSON 版 + 纯文本版） |
| `logs/` | 运行后生成的日志（已 gitignore） |
| `docs/lnav-usage.md` | lnav 使用参考（键位、命令、SQL、格式定义） |
| `docs/simulation-record.md` | 本次模拟的过程记录与踩坑笔记 |

## 快速开始

前置：已安装 `lnav`（本机为 0.14.1，Homebrew 安装）与 `python3`。

```bash
cd sre/lnav-demo

# 1) 启动模拟服务（后台常驻，JSON :8088 + 纯文本 :8089）
./run-demo.sh start

# 2) 打 30 秒压测，日志会持续写入
./run-demo.sh load 30

# 3) 打开 lnav 观察（Ctrl-L 退出界面，q 退出程序）
./lnav-view.sh
```

想「一边压测一边看」，可以开两个终端：

```bash
终端 A: ./run-demo.sh start && ./run-demo.sh load 300   # 压 5 分钟
终端 B: ./lnav-view.sh                                  # lnav 实时跟随
```

用完记得收工：

```bash
./run-demo.sh stop
```

## 你会看到什么

模拟服务会产生三类日志，正好覆盖 lnav 的主要能力：

1. **访问日志**（`http.access`）：每个请求一行，含 `path / http_status / duration_ms / trace_id`；
   约 5% 的请求返回 500，`/api/boom` 一定抛异常，日志里带完整堆栈。
2. **后台心跳**（`worker.queue`）：每秒一行队列水位，超过 8 记 WARN —— 用来演示
   「只看告警」和直方图上的颜色分层。
3. **客户端日志**（`loadgen.client`）：压测端自己写的日志，和服务端日志**在同一时间轴上**
   合并显示，可以一眼看出「服务端变慢 → 客户端超时」的因果关系。

在 lnav 里建议按这个顺序玩：

| 想做什么 | 操作 |
|:---|:---|
| 看整体时间分布 | 按 `i` 进入直方图（histogram），按 `z` 缩放时间桶 |
| 只看错误 | 按 `e` 跳到下一条 ERROR，或 `/500` 搜索 |
| 只看某个接口 | `;/api/boom`（在 lnav 里输入分号开 SQL） |
| 统计状态码分布 | `;SELECT http_status, count(*) n FROM example_app_json GROUP BY http_status` |
| 看最慢的请求 | `;SELECT log_time, path, duration_ms FROM example_app_json ORDER BY duration_ms DESC LIMIT 10` |
| 跨文件对比 | `;SELECT log_path, log_level, count(*) FROM all_logs GROUP BY 1,2` |
| 导出结果 | `:write-to /tmp/out.txt` 或 `:write-jsonlines-to /tmp/out.jsonl` |

## 环境变量

```bash
PORT=8088          # JSON 日志服务端口
PORT_TEXT=8089     # 纯文本日志服务端口
DURATION=30        # 默认压测时长（秒）
RPS=15             # 目标 QPS
CONCURRENCY=4      # 并发连接数
```

## 清理

```bash
./run-demo.sh stop
rm -rf logs/*          # 删除生成的日志
```

## 相关文档

- [lnav 使用参考](docs/lnav-usage.md)
- [模拟过程记录](docs/simulation-record.md)
