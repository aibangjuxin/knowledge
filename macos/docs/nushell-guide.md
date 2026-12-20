# Nushell（nu）在 macOS 上的使用指导手册

> 适用环境：macOS（本机 macOS 27.3 / Apple M4），
> Nushell `0.117.0`，通过 Homebrew 安装：`brew install nushell`
> → 二进制位于 `/opt/homebrew/bin/nu`。
>
> 本手册中的命令与输出均在本机实测过（`nu -c '...'`），不是照抄官方文档。

---

## 0. 三分钟快速上手

```bash
# 1. 确认安装
brew list --versions nushell     # nushell 0.117.0
nu --version                     # 0.117.0

# 2. 进入 nushell（之后所有命令都是 nu 语法，不再是 bash）
nu

# 3. 立刻能用的三条
ls                                   # 表格化列目录
ls | where type == dir | get name
ps | where cpu > 0 | sort-by cpu -r | first 5

# 4. 想跑传统命令？在前面加 ^ 强制走外部程序
^git status
^ps aux
```

**最需要记住的一条规则**：

> nu 内置命令 `ls` / `ps` / `open` / `rm` / `cd` 等与 bash 同名但**语义不同**；
> 想用系统的原版，就写成 `^ls`、`^ps`、`^open`、`^rm`。
> `^` 前缀 = “把这个名字交给外部可执行程序”。

---

## 1. 心智模型：nu 是「结构化数据 Shell」，不是「字符串管道 Shell」

bash 的管道传的是**文本行**，nu 的管道传的是**带类型的数据**（table / record / list / string）。

bash：

```bash
ps aux | grep nu | awk '{print $2}'
# 中间结果是纯文本，列号靠人肉数
```

nu：

```
ps | where name =~ 'nu' | get pid
# 中间结果是表格，直接按列名取，列顺序变了也不会错
```

带来的直接好处：

| 能力 | 说明 |
| --- | --- |
| 按列名操作 | `get` / `select` / `where` 都用列名，不用列号 |
| 类型安全 | size 是 filesize、modified 是 timestamp，可直接比较大小/时间 |
| 内置聚合 | `math avg`、`group-by`、`reduce` 一行搞定 |
| 结构化输出 | 一条命令同时给出机器可读（`to json`）和人可读（表格）两种结果 |

---

## 2. 核心概念速览

### 2.1 数据类型

```
table      表格（多行 × 多列）—— ls / ps 的输出
record     单行键值对 —— 打开 json 文件的结果
list       列表 —— [1 2 3]
string     字符串
int / float / bool / null
filesize   文件大小（可与 2kb 比较）
timestamp  时间戳（可与 newer-than 2wk 比较）
```

用 `describe` 随时查看：

```
$ ls | describe
table<name: string, type: string, size: filesize, modified: timestamp>
```

### 2.2 变量

| 写法 | 含义 |
| --- | --- |
| `$env.FOO` | 环境变量 |
| `$env.FOO = "bar"` | 设置环境变量 |
| `$env.config.xxx` | nu 的运行配置 |
| `$nu.pid` | 当前 nu 进程 PID |
| `$nu.config-path` | 当前加载的配置文件路径 |
| `$in` | 管道输入（在闭包内） |
| `$it` | 当前行（row condition 内） |

```
$env.PWD
/Users/lex/git/knowledge

$nu.pid
33971
```

### 2.3 闭包

nu 里的「函数」是闭包，用 `{|x| ... }`：

```
ls | each {|f| $f.name | path basename }
```

---

## 3. 常用命令详解（附 bash 对照）

### 3.1 `ls` —— 列目录

nu 版输出是**表格**，默认四列：`name` / `type` / `size` / `modified`。

```
$ ls
╭────┬─────────────────────────┬──────┬────────┬────────────╮
│  # │          name           │ type │  size  │  modified  │
├────┼─────────────────────────┼──────┼────────┼────────────┤
│  0 │ README.md               │ file │  883 B │ a month ago│
│  1 │ apple                   │ dir  │  128 B │ a month ago│
╰────┴─────────────────────────┴──────┴────────┴────────────╯
```

**关键差异**：bash 的 `ls` 输出文本行，nu 的 `ls` 输出可以继续被管道消费。

| 需求 | bash | nu |
| --- | --- | --- |
| 显示隐藏文件 | `ls -a` | `ls -a` |
| 详细信息 | `ls -l` | `ls -l`（列更多：target / readonly / mode / num_links …） |
| 只要文件名 | `ls -1` | `ls -s`（short-names） |
| 绝对路径 | `ls -d "$PWD"/*` | `ls -f`（full-paths） |
| 递归 | `ls -R` | **无 `-R`**，用 glob：`ls **/*` |
| 按大小排 | `ls -S` | `ls | sort-by size -r` |
| 按时间排 | `ls -t` | `ls | sort-by modified -r` |
| 人性化大小 | `ls -h` | ⚠️ **`-h` 是 help！** nu 里看大小默认就是 `3.9 kB` 这种 |

实测：

```
$ ls -a
╭────┬───────────┬──────┬────────┬──────────────╮
│  # │   name    │ type │  size  │   modified   │
├────┼───────────┼──────┼────────┼──────────────┤
│  0 │ .DS_Store │ file │ 6.1 kB │ 7 months ago │
│  1 │ README.md │ file │  883 B │ a month ago  │
╰────┴───────────┴──────┴────────┴──────────────╯
```

**筛选与排序（nu 的真正价值）**：

```
# 只要目录
ls | where type == dir

# 只要大于 1kb 的文件
ls | where size > 1kb | first 3 | select name size

# 名字匹配正则（=~ 是正则匹配）
ls | where name =~ '\.md$'

# 两周内修改过的
ls | where modified newer-than 2wk

# 最近改的 3 个
ls | sort-by modified -r | first 3 | get name

# 只要目录名列表
ls | where type == dir | get name | to text
apple
capture
docs
game
...
```

**模式参数**（nu 的 `ls` 接受 glob 参数）：

```
ls *.md
ls subdir
ls -f ..
```

### 3.2 `pwd` / `cd` —— 目录切换

基本一致，无心智负担：

```
pwd
cd ~
cd ..
cd ...          # 往上两级
cd -            # 回上一个目录
```

补充：

- `cd -P`：先解析符号链接再处理 `..`（物理路径）
- 自定义「回 home」命令需要 `def --env`：

```
def --env gohome [] { cd ~ }
```

### 3.3 `ps` —— 进程

nu 内置 `ps` 输出结构化表格，列：`pid` / `ppid` / `name` / `user` / `status` / `cpu` / `cpu_time` / `mem`。

```
$ ps
╭─────┬───────┬───────┬──────────────┬────────────┬─────┬...
│  #  │  pid  │ ppid  │     name     │    user    │ ... │
├─────┼───────┼───────┼──────────────┼────────────┼─────┤
│  0  │ 31074 │ 31070 │ head         │ lex        │ ... │
│  1  │ 31073 │ 31070 │ nu           │ lex        │ ... │
╰─────┴───────┴───────┴──────────────┴────────────┴─────┯
```

**实战用法（bash 做不到或很别扭的）**：

```
# CPU 占用 Top 5
ps | compact cpu | sort-by cpu -r | first 5

# 内存占用 Top 5
ps | compact mem | sort-by mem -r | first 5

# 找名字带 nu 的进程
ps | where name =~ 'nu'

# 当前 nu 进程的父 PID
ps | where pid == $nu.pid | get ppid

# 只看关心的列
ps | where cpu > 0 | sort-by cpu -r | first 3 | select name pid cpu
╭───┬───────┬───────┬──────╮
│ # │ name  │  pid  │ cpu  │
├───┼───────┼───────┼──────┤
│ 0 │ Muse  │ 88790 │ 9.63 │
│ 1 │ Rex   │ 57885 │ 3.54 │
│ 2 │ rex   │ 57913 │ 1.45 │
╰───┴───────┴───────┴──────╯
```

⚠️ **macOS 特别说明**：只有 root 才能看到其他用户进程的 CPU / 内存 / 线程 / 工作目录；
非 root 时这些列会是 `null`。而 `null` 排在所有数字之后且不能用 `=~` 匹配，
所以**排序前先 `compact`**，否则结果会乱。

**想要 BSD 原版 `ps aux`**：

```
^ps aux
^ps -ax -o pid,ppid,%cpu,%mem,command | lines | first 5
```

### 3.4 `sys` —— 系统信息（nu 独有，替代一堆命令）

```
sys host      # 主机名、系统版本、开机时间、uptime
sys mem       # 内存 / swap
sys cpu       # 每核信息 + load average
sys disks     # 磁盘容量
sys net       # 网络接口、IP、收发流量
sys temp      # 温度传感器（本机 Apple Silicon 可用，返回 PMU 各传感器读数）
sys users     # 系统用户列表
```

实测：

```
$ sys host
╭─────────────────┬──────────────────────╮
│ name            │ Darwin               │
│ os_version      │ 27.3                 │
│ long_os_version │ macOS 27.3           │
│ hostname        │ Mac-mini.local       │
│ uptime          │ 3day 20hr 29min 3sec │
│ boot_time       │ 3 days ago           │
╰─────────────────┴──────────────────────╯

$ sys mem | get available
7.6 GB

$ sys cpu | first 1
╭───┬──────┬──────────┬───────────┬──────┬──────────────────╮
│ # │ name │  brand   │ vendor_id │ freq │   load_average   │
├───┼──────┼──────────┼───────────┼──────┼──────────────────┤
│ 0 │ 1    │ Apple M4 │ Apple     │ 4464 │ 3.19, 3.11, 3.23 │
╰───┴──────┴──────────┴───────────┴──────┴──────────────────╯
```

替代关系：
`sys mem` ≈ `vm_stat` / `top -l 1`、`sys host` ≈ `hostname` / `sw_vers` / `uptime`、
`sys net` ≈ `ifconfig`、`sys disks` ≈ `df -h`。

### 3.5 `open` —— 读文件（**和 macOS 的 `open` 完全不同**）

nu 的 `open` = 读文件内容；macOS 的 `open` = 用默认程序打开文件。在 nu 里：

| 目的 | nu 写法 |
| --- | --- |
| 读文件内容 | `open file.txt` |
| 读原始字节 / 纯文本 | `open --raw file.txt` |
| 读 JSON（自动解析成 record） | `open data.json` |
| 读 Markdown（自动解析成表格） | `open README.md` |
| 用默认程序打开文件 | `start file.pdf` |
| 用指定程序打开 | `^open -a TextEdit file.txt` |

`open` 会**根据扩展名自动解析**：

- `.json` → record
- `.md` → 表格（列：element / content / content_span / attributes）
- `.txt` → 原始文本行

想让 `open` 永远给纯文本，用 `--raw`。

> 排错提示：`open xxx.md | lines` 会报 “Input type not supported”，
> 因为 md 被解析成了 table。要按行处理请用 `open --raw xxx.md | lines`。

### 3.6 `save` —— 写文件

```
"hello" | save -f out.txt          # -f 覆盖（不存在会创建）
"more"  | save -a -f out.txt       # -a 追加
```

### 3.7 `rm` —— 删除（nu 默认行为与 bash 不同！）

| 参数 | 作用 |
| --- | --- |
| `-t, --trash` | 移到系统废纸篓（macOS 支持） |
| `-p, --permanent` | 永久删除 |
| `-r, --recursive` | 递归删目录 |
| `-f, --force` | 文件不存在时不报错 |
| `-i / -I` | 交互确认 / 只确认一次 |
| `-a, --all` | 让 glob 也能匹配隐藏文件（任意层级） |

⚠️ **默认配置下 `rm` 是永久删除，不是进废纸篓**：

```
$env.config.rm.always_trash = false   # 当前默认值
```

想要更安全，建议在 `config.nu` 里改成：

```
$env.config.rm.always_trash = true    # rm 默认进废纸篓
```

删目录必须显式加 `-r`，否则报错：

```
$ rm --trash /tmp/nu-test/a
Error: Cannot remove /tmp/nu-test/a. try --recursive
```

### 3.8 `cp` / `mv` / `mkdir` —— 拷贝 / 移动 / 建目录

基于 uutils/coreutils 实现，参数与 GNU 基本一致：

```
cp -r src dst
mv -n a b          # 不覆盖已存在
mkdir -v a/b/c     # 自动建中间目录
```

### 3.9 `glob` —— 按模式找文件

```
glob "*.md"
glob "**/*.rs" -d 3          # 限制深度
glob "**/*" -e "target"      # 排除目录
```

### 3.10 `find` —— 在数据里搜内容（**不是**找文件）

nu 的 `find` 是在**输入数据**里找字符串，等价于 grep：

```
open --raw README.md | find "macos"

# 正则 + 忽略大小写
open --raw data.txt | find -r 'ERROR|WARN' -i

# 只输出匹配到的部分
open --raw data.txt | find -o "error"
```

> 找文件用 `glob` / `ls **/*`；找文件内容用外部 `rg`（见 macos/docs/rg.md）或把内容读进管道后用 `find`。

### 3.11 `where` / `select` / `get` / `sort-by` / `group-by` —— 数据处理四件套

```
ls | where type == file | where size > 1kb     # 多条件
ls | select name size                         # 只留这几列
ls | get name                                 # 只取这一列（变成 list）
ls | sort-by modified -r                      # -r 倒序；-i 忽略大小写；-n 自然序
ls | group-by type                            # 分组
[1 2 3 4] | math avg                          # 聚合
```

常用条件运算符：
`==` `!=` `<` `>` `<=` `>=`、正则 `=~` `!~`、包含 `in`、时间 `newer-than` `older-than`。

### 3.12 `str` / `path` / `format` —— 字符串 / 路径 / 格式化

```
"hello" | str uppercase        # 注意：str upcase 在 0.114 已废弃
"hello world" | str title-case
"a,b,c" | split row ','        # -> a b c
"foo.txt" | path basename      # foo.txt
"/a/b" | path dirname          # /a
"foo.txt" | path parse | get extension   # txt（0.117 没有 path extension 子命令）
date now | format date "%Y-%m-%d %H:%M"
```

### 3.13 `to` / `from` —— 数据格式转换

```
ls | first 2 | to json
ls | first 2 | to yaml
ls | first 2 | to csv
ls | first 2 | to md
open --raw data.json | from json
```

### 3.14 `history` / `keybindings` —— 历史与快捷键

```
history                       # 列：command / index
history | where command =~ 'git' | first 3 | get command
history -l                    # 长格式（不同版本附加列不同）
history -c                    # 清空
history session               # 当前会话 id
```

```
keybindings default           # 列出所有默认键位
keybindings list              # 可用的 modifier / keycode 名称
keybindings listen            # 交互式查看按键
```

### 3.15 `explore` —— 表格分页器（TUI）

```
ls | explore
ps | explore
```
进入后按 `:` 再按 `h` 看帮助。

### 3.16 `input` —— 交互输入 / 选择

```
name = input "你的名字: "
port = input --default "8080" "端口: "

# 交互式列表选择（方向键 + Enter）
pick = input list ["dev" "test" "prod"]

# 多选
picks = input list --multi ["a" "b" "c"]
```

### 3.17 `which` / `scope` —— 命令与环境自查

```
$ which nu
╭───┬─────────┬──────────────────────┬──────────╮
│ # │ command │        path         │   type   │
├───┼─────────┼──────────────────────┼──────────┤
│ 0 │ nu      │ /opt/homebrew/bin/nu │ external │
╰───┴─────────┴──────────────────────┴──────────╯

which -a                    # 所有同名的（内置 + 外部）
scope commands               # 当前作用域里所有命令
scope aliases
scope variables
scope modules
scope externs               # 外部可执行程序
```

---

## 4. 调用外部程序：`^` 前缀

当 nu 内置命令和你想要的系统命令同名时，用 `^` 强制走外部程序：

```
^git status --short
^ps aux
^ls -la
^cat file.txt
^open -a Safari https://example.com
^du -sh ~/Downloads
^stat -f "%z bytes" file.txt
```

其他要点：

- 外部命令的输出进入 nu 时是**字符串流**（不是 table），要按行处理加 `| lines`。
- 外部命令的参数里如果有特殊字符，建议加引号。
- `^` 后面接的是外部程序，nu 内置的管道命令（`where` 等）不能跟在 `^` 之后。

macOS 常用外部命令速查：

| 目的 | 命令 |
| --- | --- |
| 剪贴板复制 / 粘贴 | `^pbcopy` / `^pbpaste` |
| 用默认程序打开 | `start file`（nu 内置）或 `^open file` |
| 磁盘占用 | `^du -sh dir` |
| 文件时间戳详情 | `^stat -f "%Sm" file` |
| 网络请求 | `http get https://example.com`（nu 内置，返回字符串） |

---

## 5. 配置文件与个性化

### 5.1 配置文件的实际位置（macOS）

nu 0.117 在 macOS 上用 `~/Library/Application Support/nushell/`
（**不是** `~/.config/nushell`）：

```
$nu.config-path
/Users/lex/Library/Application Support/nushell/config.nu

$nu.env-path
/Users/lex/Library/Application Support/nushell/env.nu

$nu.history-path
/Users/lex/Library/Application Support/nushell/history.txt

$nu.loginshell-path
/Users/lex/Library/Application Support/nushell/login.nu
```

目录内容：

```
config.nu     主配置：别名、自定义命令、键位、显示选项
env.nu        环境变量（旧方式，新版推荐写进 config.nu）
login.nu      登录时执行
history.txt   命令历史
```

查看默认配置与全部选项（带注释）：

```
config nu                   # 用编辑器打开当前 config.nu
config nu --doc             # 打印带文档注释的完整默认 config.nu
config nu --default         # 打印内置默认 config.nu
config default              # 同上
config flatten | to json    # 当前生效的**全部**配置（扁平化 key-value）
config reset                # 重置为默认（旧文件备份为 oldconfig.nu / oldenv.nu）
config env                  # 编辑 env.nu
```

> 查配置项的技巧：`config flatten | to json` 里 grep，或
> `config nu --doc | grep -A5 keyword`。

### 5.2 推荐加入 `config.nu` 的几段

```nu
# ---------- 安全性：rm 默认进废纸篓而不是永久删除 ----------
$env.config.rm.always_trash = true

# ---------- 表格观感 ----------
$env.config.table.mode = light          # basic/thin/light/compact/frameless/rounded
$env.config.table.index_mode = always   # always / never / when_too_many / when_fits
$env.config.filesize.unit = metric      # metric / binary

# ---------- 别名 ----------
alias ll = ls -a
alias l  = ls

# ---------- 自定义命令 ----------
# 带 --env 才能改变当前工作目录
def --env gohome [] { cd ~ }

# 查看目录下最大的 5 个文件
def biggest [dir: path = "."] {
    ls $dir | where type == file | sort-by size -r | first 5 | select name size
}
```

改完保存后，**重启 nu** 即生效。

### 5.3 常用键位（默认 emacs 模式）

| 键 | 作用 |
| --- | --- |
| `Tab` | 补全 / 打开补全菜单 |
| `Ctrl+R` | 反向搜索历史 |
| `Ctrl+A` / `Ctrl+E` | 行首 / 行尾 |
| `Ctrl+W` | 删除前一个词 |
| `Ctrl+L` | 清屏 |
| `Ctrl+C` | 中断当前输入 |
| `Up/Down` | 历史上下翻 |

查看全部默认键位：`keybindings default`。

---

## 6. 实战配方（macOS 场景）

### 6.1 找出占空间的大文件

```
# 当前目录下大于 10MB 的文件，按大小倒序
ls **/* | where size > 10mb | sort-by size -r | first 10 | select name size

# 整个目录占用（需要外部命令）
^du -sh ~/Downloads
```

### 6.2 找出最近被改动的文件

```
ls **/* | where modified newer-than 1day | sort-by modified -r | first 20 | get name
```

### 6.3 在 Markdown 里找关键字

```
# 单文件
open --raw README.md | lines | where {|l| $l =~ 'TODO'}

# 全目录递归（外部 rg 更快，参考 macos/docs/rg.md）
^rg -n "TODO" .
```

### 6.4 批量整理

```
# 找出所有 .md
ls | where name =~ '\.md$' | get name

# 批量改扩展名
ls *.md | each {|f| mv $f.name ($f.name | str replace -r '\.md$' '.txt') }
# 注意：str replace 默认是「子串」匹配，正则要加 -r / --regex
```

### 6.5 进程排查

```
# 谁在吃 CPU
ps | where cpu > 1 | sort-by cpu -r | first 10 | select name pid cpu

# 杀掉某个进程（先查 pid，再杀）
ps | where name =~ 'Chrome' | first 1 | get pid
kill 88790          # 默认 SIGTERM
kill --force 88790  # SIGKILL
kill --signal 9 88790
```

### 6.6 与其他工具链配合

```
# git
^git log --oneline -10
^git status --short

# JSON 处理（nu 自带）
open data.json | get items | where price > 100 | select name price

# 导出成 JSON 喂给别的工具
ls | to json | save -f listing.json
```

### 6.7 一行脚本（`nu -c`）

```bash
nu -c 'ls | where size > 1mb | get name'
nu -c 'sys mem | get available'
nu -c 'ps | where cpu > 0 | sort-by cpu -r | first 3 | select name pid cpu'
```

脚本文件（`report.nu`）：

```nu
print $"报告生成于 (date now | format date '%Y-%m-%d %H:%M')"
ls | where size > 1mb | select name size
```

```bash
nu report.nu
```

⚠️ **脚本语义**：nu 脚本文件里**只有最后一个表达式的值会被打印**
（实测：`"a"` / `"b"` 两行脚本只输出 `b`）。
中间结果要显式 `print`，例如：

```nu
print "开始扫描"
ls | where size > 1mb | select name size   # 这一行是最后一个，会自动打印
print "扫描结束"
```

---

## 7. 常见坑（实测总结）

| 现象 | 原因 | 解法 |
| --- | --- | --- |
| `ls -h` 打印帮助 | nu 里 `-h` = help，不是 human-readable | 直接看默认输出，nu 本来就显示 `3.9 kB` |
| `open x.md | lines` 报 “Input type not supported” | md 被解析成 table | 用 `open --raw x.md` |
| `rm 目录` 报 “try --recursive” | nu 的 rm 不默认递归 | 加 `-r` |
| `rm` 误删无法撤销 | 默认 `rm.always_trash = false` | 配置成 `true`，或用 `rm --trash` |
| `ps | sort-by cpu` 结果乱 | 非 root 时别的进程列是 null | 排序前先 `compact cpu` |
| `ls -R` 不生效 | nu 没有 `-R` | 用 `ls **/*` |
| `grep` 找不到命令 | nu 里没这个内置命令 | 用 `find`（处理管道数据）或 `^rg` / `^grep` |
| `cat` 找不到命令 | nu 里没这个内置命令 | 用 `open` / `open --raw` |
| 想用系统版 `open` 打开文件 | nu 的 `open` 是读文件 | `start file` 或 `^open -a App file` |
| `str upcase` 报废弃警告 | 0.114 起废弃 | 用 `str uppercase` |
| 找不到 `~/.config/nushell` | macOS 上路径不同 | `~/Library/Application Support/nushell/` |
| 闭包里 `$it` 取不到 | 闭包里用 `$in`，row condition 里用 `$it` | 分清两种作用域 |
| `where` 里写 `$it.x` 报语法错 | row condition 不接受显式 `$it` | 直接写 `where x == 1` |
| 脚本里写了多条命令只输出一条 | nu 只打印**最后一个**表达式的值 | 中间结果用 `print` |
| `str replace -a '\.md$'` 没生效 | 默认是子串匹配，不是正则 | 加 `-r` / `--regex` |
| `"x" | path extension` 报 extra positional | 0.117 无此子命令 | `path parse | get extension` |

---

## 8. 官方手册在哪

| 资源 | 地址 / 命令 |
| --- | --- |
| 官方 The Book（最权威） | <https://www.nushell.sh/book/> |
| 命令速查表 | <https://www.nushell.sh/cheat-sheet.html> |
| 内置帮助 | `help <命令名>` —— 每个命令都有 Usage / Flags / Examples |
| 列出全部命令 | `help commands` |
| 搜索命令 | `help --find <关键字>` |
| 官方 playground | <https://www.nushell.sh/playground/> |
| GitHub | <https://github.com/nushell/nushell> |

**最该记住的两条**：

```
help ls          # 任何命令都能这样查
help --find disk # 不知道命令名时这样搜
```

升级：

```bash
brew upgrade nushell
nu --version
```

---

## 9. 与 bash 的速查对照表

| bash | nu | 说明 |
| --- | --- | --- |
| `ls -la` | `ls -al` | 基本一致 |
| `ls -R` | `ls **/*` | nu 无 `-R` |
| `ls -S` | `ls | sort-by size -r` | nu 需显式排序 |
| `cat f` | `open f` | `open --raw` = 纯文本 |
| `grep x f` | `open --raw f | find x` | 或 `^rg x f` |
| `ps aux | grep x` | `ps | where name =~ 'x'` | nu 不需要 grep |
| `ps aux | sort -k3 -rn | head` | `ps | sort-by cpu -r | first 5` | |
| `kill -9 PID` | `kill --force PID` | 或 `kill --signal 9` |
| `export A=1` | `$env.A = 1` | |
| `VAR=x cmd` | `with-env {VAR: "x"} { cmd }` | |
| `echo $PATH` | `$env.PATH` | |
| `which nu` | `which nu`（多一列 type） | `which -a` 看全部 |
| `find . -name "*.md"` | `glob "**/*.md"` | |
| `du -sh dir` | `^du -sh dir` | nu 无内置 du |
| `open file`（macOS） | `start file` | nu 的 open 是读文件 |
| `alias ll='ls -a'` | `alias ll = ls -a` | nu 用 `=` |
| `function f() { ... }` | `def f [] { ... }` | 改目录需 `def --env` |
| `seq 1 5` | `seq 1 5` | nu 内置 |
| `awk '{print $2}'` | `get 列名` | 用列名代替列号 |
| `wc -l` | `lines | length` | |

---

## 10. 一页速记（贴墙）

```
# 目录
ls | where type == dir | get name
ls | sort-by size -r | first 10
ls **/*                                  # 递归

# 进程
ps | where cpu > 0 | sort-by cpu -r | first 5
ps | compact mem | sort-by mem -r | first 5
kill --force <pid>

# 系统
sys host | get hostname
sys mem | get available
sys cpu | first 1
sys net
sys disks

# 文件
open --raw f.txt | lines | where {|l| $l =~ 'x'}
"text" | save -f out.txt
rm --trash -r dir
cp -r a b ; mv -n a b ; mkdir -v a/b

# 转换
ls | to json
open data.json | get key
date now | format date "%Y-%m-%d"

# 外部程序
^git status
^rg pattern .
^pbpaste

# 自查
help <cmd>
help --find <kw>
which <cmd>
config flatten | to json
history | where command =~ 'git'
```
