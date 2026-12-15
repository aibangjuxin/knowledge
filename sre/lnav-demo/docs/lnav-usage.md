# lnav 使用参考（以本机 0.14.1 为准）

> 官方文档：<https://docs.lnav.org/>
> 本文中所有命令/输出都是在本机 lnav 0.14.1 + macOS 上实测过的。

## 1. lnav 是什么

lnav = Logfile Navigator，终端里的日志查看器。核心能力：

1. **自动识别格式**：打开文件时自动判断是 syslog / apache / JSON-lines / 自定义格式，
   解析出时间戳、级别、消息体和结构化字段；识别不出来就当纯文本看。
2. **多文件按时间合并**：同时打开多个文件，按时间戳排序成一条时间轴。
3. **时间直方图**：把日志按时间桶画成柱状图，不同级别用不同颜色堆叠。
4. **内置 SQL**：每个格式对应一张 SQLite 虚拟表，可以直接 GROUP BY / 统计。
5. **无界面模式**（`-n`）：可以当命令行日志分析工具用，便于脚本化。

安装（macOS）：`brew install lnav`；查看版本 `lnav -V`。

## 2. 四种视图

| 视图 | 进入方式 | 用途 |
|:---|:---|:---|
| LOG | 默认 | 结构化日志视图：时间 / 级别 / 消息 / 字段 |
| TEXT | 按 `t` | 原始文本视图（文件没被识别成日志时默认就是它） |
| HISTOGRAM | 按 `i` | 时间直方图，按 `z` / `Shift+Z` 缩放时间桶 |
| DB（SQL 结果） | 按 `v` | SQL 查询结果；`V` 可以在 LOG 与 DB 之间来回跳 |

## 3. 命令行参数

| 参数 | 含义 |
|:---|:---|
| `-n` | headless 模式，不进 curses 界面，直接把结果打到 stdout |
| `-c cmd` | 加载完文件后执行命令：`:` 开头是内置命令，`;` 开头是 SQL，`|` 开头是脚本 |
| `-f file` | 从文件里读命令执行（等价于把文件内容塞进 `-c`） |
| `-e cmd` | 执行 shell 命令并把它的 **stdout 当日志看**（配合 `-t` 效果更好） |
| `-I dir` | 追加一个配置目录；自定义格式放在 `<dir>/formats/installed/*.json` |
| `-r` | 递归加载目录 |
| `-R` | 连同轮转的历史日志一起加载 |
| `-S / -U` | `--since` / `--until`，只索引某个时间区间的日志 |
| `-t` | 把 stdin 当日志文件读（配合管道） |
| `-N` | 不打开系统默认 syslog |
| `-q` | 不打印提示信息 |
| `-W` | 打印与配置/格式相关的警告（排查自定义格式必备） |
| `-d file` | 写 debug 日志 |
| `-m` | 管理模式（`lnav -m regex101 import ...` 之类的格式管理） |
| `-V` | 版本号 |

常用组合：

```bash
# 无界面地看一个文件（把识别到的格式和每行内容打出来）
lnav -n app.jsonl

# 无界面地跑 SQL（结果直接打印到 stdout）
lnav -n -c ';SELECT log_level, count(*) FROM all_logs GROUP BY log_level' app.jsonl

# 跟踪某个命令的输出
lnav -e 'python3 app.py --format json'
```

## 4. 交互键位速查

### 导航

| 键 | 作用 |
|:---|:---|
| `方向键 / hjkl` | 上下左右移动 |
| `e / E` | 跳到下一个 / 上一个 ERROR |
| `w / W` | 跳到下一个 / 上一个 WARNING |
| `n / N` | 跳到下一个 / 上一个搜索命中 |
| `f / F` | 跳到下一个 / 上一个文件 |
| `d / D` | 前进 / 后退 24 小时 |
| `7 / 8` | 前一个 / 后一个分钟 |
| `0 / Shift+0` | 前一个 / 后一天 |
| `1~6` | 跳到本小时的第 n 个十分钟 |
| `{/}` | 上一个 / 下一个分区（partition） |

### 书签与标记

| 键 | 作用 |
|:---|:---|
| `m` | 标记 / 取消标记当前行（书签） |
| `M` | 标记当前屏到上一个标记之间的所有行 |
| `c` | 把标记行复制到剪贴板 |
| `C` | 清除所有标记 |
| `u / U` | 跳到上一个 / 下一个书签 |

### 显示

| 键 | 作用 |
|:---|:---|
| `i` | 进入 / 离开直方图 |
| `I` | 在日志视图与直方图之间跳转并保持时间同步 |
| `z / Shift+Z` | 直方图放大 / 缩小时间桶 |
| `t` | 切换纯文本视图 |
| `P` | 切换 pretty-print 视图 |
| `p` | 临时显示解析出来的字段（配合按 `;` 写 SQL 时很好用） |
| `x` | 隐藏字段（用三个圆点代替） |
| `T` | 切换「耗时」列，能看出日志速率的突变（红=变慢，绿=变快） |
| `=` | 暂停 / 恢复加载新数据 |
| `Ctrl-L` | 临时退回普通终端（lo-fi 模式），方便复制长行 |
| `Ctrl-W` | 自动换行开关 |
| `Ctrl-F` | 一键启用 / 禁用当前视图所有过滤器 |

### 查询

| 键 | 作用 |
|:---|:---|
| `/regexp` | 实时正则搜索（边输入边搜） |
| `:command` | 执行内置命令（见下表） |
| `;sql` | 执行 SQL 查询 |
| `|script` | 执行 lnav 脚本（`.lnav` 文件） |
| `?` | 查看内置帮助；`q` 退出程序 |

## 5. 常用内置命令

| 命令 | 作用 |
|:---|:---|
| `:filter-in <regexp>` | 只显示匹配的行 |
| `:filter-out <regexp>` | 隐藏匹配的行 |
| `:filter-expr <sql>` | 用 SQL 表达式过滤（如 `:filter-expr :log_procname = 'syslogd'`） |
| `:clear-filter-expr` | 清除表达式过滤 |
| `:hide-fields f1 f2` | 隐藏字段；`:show-fields` 恢复 |
| `:highlight <text>` | 高亮关键字 |
| `:goto <line\|N%\|timestamp>` | 跳到行号 / 百分比 / 时间点 |
| `:partition-name <name>` | 给后续日志打一个分区名（`{ }` 键在分区间跳转） |
| `:write-to <path>` | 把当前视图写到文件 |
| `:write-raw-to <path>` | 写原始行 |
| `:write-jsonlines-to <path>` | 写成 JSON Lines |
| `:write-csv-to <path>` | 写成 CSV |
| `:write-view-to <path>` | 导出一个可重放的 lnav 视图脚本 |
| `:export-session-to <path>` | 导出整个会话状态 |
| `:echo <text>` | 回显 |
| `:eval <cmd>` | 执行前先做环境变量替换 |
| `:sh <cmd>` | 执行 shell 命令 |
| `:cd <dir>` | 切换目录 |

注意命令名是 `:write-to` 而不是 `:write-to-file`（写错会报 "unknown command"）。

## 6. SQL 接口

每个日志格式会生成一张同名虚拟表（表名 = 格式名），另外还有一张跨格式的 `all_logs`。

### 6.1 通用列（所有日志表都有）

| 列 | 含义 |
|:---|:---|
| `log_line` | 行号（从 0 开始） |
| `log_time` | 日志时间 |
| `log_level` | 级别（info / warning / error …） |
| `log_idle_msecs` | 与上一条日志间隔毫秒数 |
| `log_path` | 文件路径 |
| `log_part` | 分区名（可用 `:partition-name` 设置） |
| `log_mark` | 是否被标记 |
| `log_text` | 原始行（`SELECT *` 不含它，但可以单独查） |
| `log_format` | 命中的格式名 |

### 6.2 内置表

| 表 | 说明 |
|:---|:---|
| `all_logs` | 所有已加载日志的合并视图，跨文件统计用这个 |
| `lnav_views` | 当前打开的视图 |
| `lnav_view_filters` | 过滤器列表 |
| `lnav_file` | 已加载文件的信息 |
| `environ` | 环境变量表（可读写） |
| `regexp_capture` | 对某个字段做正则抽取并转成表格 |

### 6.3 常用查询

```sql
-- 各级别条数
SELECT log_level, count(*) AS n FROM all_logs GROUP BY log_level ORDER BY n DESC;

-- 每个文件各有多少条
SELECT log_path, count(*) AS n FROM all_logs GROUP BY log_path;

-- 按分钟统计请求量（做直方图/趋势）
SELECT strftime('%H:%M', log_time) AS minute, count(*) AS n
  FROM all_logs GROUP BY minute ORDER BY minute;

-- 只看错误，且用自定义 JSON 格式定义的列
SELECT log_time, path, duration_ms, trace_id
  FROM example_app_json WHERE http_status >= 500 ORDER BY duration_ms DESC;

-- 用 regexp_capture 从自由文本里抽字段
SELECT regexp_capture(log_body, 'trace_id=([0-9a-f]+)') AS trace FROM all_logs;
```

## 7. 自定义日志格式

格式文件是 JSON，放在：

- 用户级：`~/.config/lnav/formats/installed/<名字>.json`
- 系统级：`/etc/lnav/formats/…`
- 临时：`lnav -I <dir> <logfile>`，其中 `<dir>/formats/installed/*.json`

格式名（JSON 顶层 key）只能包含字母数字下划线，**同时就是 SQL 表名**。

### 7.1 纯文本格式

```json
{
  "$schema": "https://lnav.org/schemas/format-v1.schema.json",
  "my_text_log": {
    "title": "我的日志",
    "description": "一行一条",
    "file-pattern": "myapp\\.log$",
    "regex": {
      "line": {
        "pattern": "^(?<timestamp>\\d{4}-\\d{2}-\\d{2}T[\\d:.]+Z)\\s+(?<level>INFO|WARN|ERROR)\\s+(?<body>.*)$"
      }
    },
    "level-field": "level",
    "body-field": "body",
    "level": { "error": "ERROR", "warning": "WARN", "info": "INFO" },
    "value": { "level": { "kind": "string" } },
    "sample": [ { "line": "2026-01-01T00:00:00.000Z INFO hello" } ]
  }
}
```

要点：

- `regex` 下面是「正则名 → { "pattern": ... }」，不能直接写字符串；
- 命名捕获组 `timestamp` / `level` / `body` 分别对应时间、级别、消息体；
- `file-pattern` 用来限定「只对匹配该文件名的文件生效」，避免和内置格式打架；
- `sample` 是单元测试样例，写错了 lnav 会报警告。

### 7.2 JSON-lines 格式

```json
{
  "$schema": "https://lnav.org/schemas/format-v1.schema.json",
  "my_json_log": {
    "title": "我的 JSON 日志",
    "file-pattern": "myapp\\.jsonl$",
    "file-type": "json",
    "timestamp-field": "timestamp",
    "level-field": "level",
    "body-field": "message",
    "line-format": [
      { "field": "__timestamp__" },
      " ",
      { "field": "__level__", "text-transform": "uppercase", "auto-width": true },
      " ",
      { "field": "message" }
    ],
    "level": { "error": "ERROR", "warning": "WARN", "info": "INFO" },
    "value": {
      "level": { "kind": "string" },
      "path": { "kind": "string", "identifier": true },
      "http_status": { "kind": "integer" },
      "duration_ms": { "kind": "float" }
    }
  }
}
```

要点：

- `file-type: "json"` 表示每行一个 JSON 对象；
- `value` 里声明每个字段的 `kind`，SQL 才能正确地按数字排序/求和；
- `line-format` 决定 JSON 在 LOG 视图里怎么渲染；`__timestamp__` / `__level__` 是特殊字段名；
- JSON 格式 **不要** 写 `regex`。

### 7.3 校验

```bash
lnav -W -n -I <dir> <logfile>     # 打印与格式文件相关的警告
```

本机 0.14.1 实测：`timestamp-format`、`value.*.unit.unit` 等新版本字段不被识别，
写错只会给 warning，不会致命，但会让时间戳/级别解析不出来。

## 8. 把自己的日志喂给 lnav 的经验

1. **时间戳字段叫 `timestamp`**（或 `ts` / `time` / `@timestamp`）：
   名字不认识时，lnav 不会把它当时间，整列级别/时间都会退化。
2. **级别字段叫 `level`**，值用 `INFO/WARN/ERROR` 之类常见写法最好；
   自定义格式里要用 `level` 映射表把文本映射到 lnav 的标准级别。
3. **别把 HTTP 状态码字段叫 `status`**：lnav 会把 `status` 当成级别列显示
   （实测：级别列直接显示 `200/404`）。本项目改名为 `http_status`。
4. **多行堆栈**：lnav 支持多行日志，但要声明 `"multiline": true`，
   且正则只能匹配到第一行，否则格式识别会失败。
5. **文件跟随**：lnav 默认会持续读取新增内容；如果进程退出后 lnav 不动了，先按 `=` 看看是不是被暂停。
6. **时区**：日志里的 UTC 时间，lnav 界面默认按本地时区显示（本机 UTC+8）。

## 9. 会话保存

- `.save`：把当前视图（过滤器、SQL 结果等）存成可重放的脚本；
- `.dump`：把会话状态导出；
- `:export-session-to <path>`：显式导出成 lnav 脚本；
- `lnav -f <script> <logfile>`：重放脚本。

## 10. 官方资料

- 文档：<https://docs.lnav.org/>
- 格式定义参考：<https://docs.lnav.org/en/latest/formats.html>
- JSON Schema：<https://lnav.org/schemas/format-v1.schema.json>
- 内置格式样例（本机）：`~/.config/lnav/formats/default/*.json.sample`
  —— 想写自定义格式时直接抄一个最接近的内置格式最快。
