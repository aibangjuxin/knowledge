# disown 命令详解（bash / zsh 内建命令）

> 所属目录：`linux/shell-script/docs/` · 相关文档：[nohup.md](../../docs/nohup.md)、[cheatsheets-bash.md](cheatsheets-bash.md)

## 一句话结论

`disown` 是 **bash / zsh 的内建命令**（不是外部程序，`type disown` 会显示 "shell builtin"），
作用是把后台任务从 shell 的 **任务表（job table）** 里摘掉。摘掉之后：

1. shell 不再跟踪它 —— `jobs` 里看不见了，也不再上报它的退出状态；
2. shell 收到 SIGHUP（退出登录 / 关闭终端）时 **不再向它转发 SIGHUP**；
3. 代价是它再也找不回来了 —— 不能 `fg` / `bg` / `wait %1`，只能靠 PID 去找。

> ⚠️ **最常见的误解**：
> `disown` **不会**让进程"忽略 SIGHUP"，它只是让 **shell 别再主动发 SIGHUP** 给它。
> 想让进程本身免疫 SIGHUP，用的是 `nohup`；想彻底脱离终端，用的是 `setsid` / `tmux`。
> 这两件事经常被混为一谈，实测结果见下文「实测记录」。

---

## 任务表（job table）到底是什么？

先看一组**交互式 shell**里的真实输出（本机 bash 5.3.20，macOS）：

```
$ sleep 300 &
[1] 56327
$ jobs -l
[1]+ 56327 运行中                  sleep 300 &
$ ps -o pid,pgid,ppid,tpgid,stat,command -p $!
  PID  PGID  PPID TPGID STAT COMMAND
56327 56327 56326 56329 S    sleep 300
$ ps -o pid,pgid,ppid,tpgid,stat,command -p $$
  PID  PGID  PPID TPGID STAT COMMAND
56326 56326 56324 56331 Ss   bash --norc -i
```

解读：

- **PID 56327**：进程自己的身份证；
- **PGID 56327**：这个后台任务 **独占一个进程组**（PGID == PID）；
  shell 的 PGID 是 56326，两者不同 —— 所以终端关闭时内核发给"前台进程组"的 SIGHUP **碰不到它**；
- **PPID 56326**：它的父进程是 shell；
- 而 shell 心里还记着这样一行"账"：`[1] → PID 56327, PGID 56327, 状态=运行中, 命令=sleep 300`。
  **这一行账，就是"任务表"里的一个条目。**

`disown %1` 之后再看：

```
$ disown %1
$ jobs -l
                    # ← 空了，shell 不再"记得"这个任务
$ ps -o pid,pgid,ppid,tpgid,stat,command -p 56327
  PID  PGID  PPID TPGID STAT COMMAND
56327 56327 56326 56333 S    sleep 300
                    # ← 进程一模一样，还在跑，PID/PGID/PPID 都没变
```

👉 **"从任务表里摘掉" = 只是 shell 把自己账本上的那一行划掉了。**
进程本身毫发无损，还是那个进程、还在跑、还是 shell 的孩子。
打个比方：`disown` 相当于**从花名册上划掉这个人的名字**，人照旧上班，只是不再归你管、不再给他派活、也不再给他转发消息。

划掉之后，shell 对这个任务**失去的能力**：

| 操作 | disown 前 | disown 后 |
|:---|:---|:---|
| `jobs` 列出它 | ✅ | ❌ 看不到 |
| `fg %1` 切回前台 | ✅ | ❌ 无此任务 |
| `bg %1` 挂回后台 | ✅ | ❌ 无此任务 |
| `wait %1` 等它结束 | ✅ | ❌ 无此任务（但 `wait <pid>` 仍可用） |
| 结束时打印 `[1]+ 已完成` | ✅ | ❌ 不再上报 |
| shell 退出时向它转发 SIGHUP | ✅ | ❌ **不再转发** ← 这才是 disown 的主要价值 |
| 进程本身是否还活着 | ✅ | ✅ **照旧活着** |

---

## 语法

### bash

```bash
disown [-ar] [-h] [id ...]
```

| 参数 | 含义 |
|:---|:---|
| `id` | 任务说明符 `%1`、`%jobname`，也可以直接写 **PID**（bash 会找到包含该 PID 的任务） |
| `-a` | 不带 `id` 时，删除 **所有** 任务 |
| `-r` | 只处理 **运行中** 的任务 |
| `-h` | **不删除**，只打标记：shell 收到 SIGHUP 时不发给它（任务仍在 `jobs` 中可见） |

不带任何 `id`、也不带 `-a` / `-r` 时，作用于 **shell 眼中的"当前任务"**（刚敲完的那条后台命令）。

### zsh

```zsh
disown [ job ... ]
job &!      # 等价于 disown 当前任务
job &|      # 等价于 disown，并强制让（被 stop 的）任务继续运行
```

zsh **没有** `-a` / `-r` / `-h` 选项（实测 zsh 5.9.2：`disown -r` → `job not found: -r`）。

### POSIX sh / dash

**没有** `disown` 内建命令（实测 dash：`disown: not found`，退出码 127）。
写脚本时如果要兼容 dash，只能用 `nohup` 或 `setsid`。

---

## 底层原理：任务表与 SIGHUP 的"连锁转发"

bash 手册原文（`man bash` → SIGNALS 一节）：

> The shell exits by default upon receipt of a SIGHUP. Before exiting, an interactive shell
> resends the SIGHUP to all jobs, running or stopped. ... To prevent the shell from sending
> the signal to a particular job, remove it from the jobs table with the **disown** builtin
> or mark it not to receive SIGHUP using **disown -h**.

把这条链路拆开看：

```
关闭终端 / SSH 断开
        │
        ├─ 内核向【前台进程组】发送 SIGHUP  ──▶  shell 收到 SIGHUP
        │                                          │
        │                                          └─ shell 再把 SIGHUP 转发给
        │                                             【它任务表里的每个任务】
        │                                                  │
        │              ┌───────────────────────────────────┴──────────────┐
        │              ▼                                                  ▼
        │      任务还在表里 → 被转发 SIGHUP → 死              已 disown → 跳过 → 活
        │
        └─ 内核不会直接发给后台任务（后台任务在别的进程组）
```

另外还有一条独立链路：**任何人直接 `kill -HUP <pid>`**。
这条链路 `disown` 挡不住，只有 `nohup`（进程自己 `signal(SIGHUP, SIG_IGN)`）能挡。

---

## 为什么 `nohup` 和 `disown` 要一起用：两层防护

它们防的是 **两个不同层面** 的 SIGHUP，叠加起来才是"双保险"：

| 层面 | 谁在防护 | 手段 | 挡住什么 |
|:---|:---|:---|:---|
| 进程侧 | 目标进程自己 | `nohup` → `signal(SIGHUP, SIG_IGN)` | 任何人发来的 SIGHUP 都不死 |
| shell 侧 | 父 shell | `disown` → 从任务表移除 | shell 退出时**不再主动转发** SIGHUP |

典型的故障场景：

- **场景 A：正常关终端**
  内核 → SIGHUP 前台进程组 → shell 收到 → shell 转发给任务表里的任务。
  `nohup` 挡住（进程忽略 SIGHUP）；`disown` 也挡住（shell 根本不转发）。
- **场景 B：脚本/程序自己把 SIGHUP 恢复了**
  比如 `a.sh` 里写了 `trap '...' HUP`，或程序内部调用了 `signal(SIGHUP, SIG_DFL)`，
  这会把 `nohup` 设的 `SIG_IGN` **抹掉** → 这时只有 `disown` 还能救（shell 不会再发）。
- **场景 C：别人手动 `kill -HUP <pid>`**
  只有 `nohup` 挡得住，`disown` 完全挡不住（实测：disown 过的进程照样被 SIGHUP 打死）。

👉 结论：**`nohup` 是主力，`disown` 是补充**。
`disown` 真正不可替代的场景是 B（脚本内部重置了 SIGHUP），以及"想让 shell 彻底不管这个任务"的洁癖需求。

> `disown -a` 是"把任务表里所有任务都划掉"（一键清空），

> `disown %1` 只针对第 1 个任务。**用 `-a` 要当心**：如果还有别的任务你想用 `wait` 等它、

> 或者还想 `fg` 回去看输出，一并被划掉就找不回来了。

---

## 关掉终端后，进程还在吗？

**用了 `nohup cmd > log 2>&1 & disown` 之后：进程会继续在后台跑，不会消失。**

但要满足几个前提：

1. **输出必须显式重定向**。终端关闭后 pty 消失，进程再往 stdout 写会收到 `EIO`，
   很多程序会因此报错退出。`nohup` 只在 stdout 是终端时才自动写 `./nohup.out`，
   显式 `> a.log 2>&1` 最稳。
2. **没有其他外力干预**：机器重启、容器停止、OOM、内核杀进程，`disown` 一概管不了。
3. **systemd 系统的例外**：`systemd-logind` 的 `KillUserProcesses`（Ubuntu 24.04 默认开启）
   会在 **logout 时把该用户的所有残留进程一起杀掉** —— 这种场景 `nohup + disown` 也救不了，
   要长期存活请用 systemd service / tmux / screen。
4. 进程仍然是那个 shell 的孩子（PPID 不变）；shell 一死，它会被 `init`（PID 1）收养，
   以"孤儿进程"的身份继续运行。

确认进程还活着：

```bash
$ pgrep -af a.sh
12345 a.sh
$ ps -o pid,ppid,pgid,stat,etime,command -p 12345
```

---

## 你给的例子要改一下写法

```bash
nohup bash a.sh
disown
```

❌ **这样写是错的**，有两个问题：

1. 第一条命令没有 `&`，是 **前台运行**的 —— `a.sh` 没跑完，第二条 `disown` 根本不会执行；
   等它跑完了再执行 `disown`，此时根本没有后台任务，报错（实测 `disown: 当前: 无此任务`，退出码 1）。
2. `disown` 不带参数时作用于"当前任务"，没有当前任务就直接失败。

✅ **正确写法**：

```bash
nohup bash a.sh & disown %1     # 只 disown 这一条
nohup bash a.sh & disown -a    # disown 所有后台任务
```

✅ **更推荐的一行写法**（日志显式重定向，不要依赖 `nohup.out`）：

```bash
nohup bash a.sh > a.log 2>&1 & disown
```

> `nohup` 只有在 **stdout 是终端** 时才会把输出写进 `./nohup.out`；
> 如果 stdout 已经是管道/文件（像上面那样重定向），它就什么都不做（实测：
> `nohup sleep 0.2 > /dev/null` 不会生成 `nohup.out`，而在 pty 下会生成）。

---

## 实测记录（本机 macOS：bash 5.3.20 / zsh 5.9.2）

### 1. 任务表确实被清空

```bash
$ bash -c 'sleep 30 & echo "before: [$(jobs -p)]"; disown %1; echo "after: [$(jobs -p)]"'
before: [52267]
after: []
```

### 2. `disown -h` 保留任务、只打标记

```bash
$ bash -c 'sleep 30 & disown -h %1; echo "jobs after -h: [$(jobs -p)]"'
jobs after -h: [52598]        # 任务还在表里，但 shell 不会给它发 SIGHUP
```

### 3. 直接发 SIGHUP：nohup 活，disown 死

| 启动方式 | 收到 `kill -HUP` 后 | 说明 |
|:---|:---|:---|
| `sleep 50 &` | **DEAD** | 默认处理 SIGHUP，被杀死 |
| `nohup sleep 51 &` | **ALIVE** | 进程自己忽略了 SIGHUP |
| `sleep 52 & disown %1` | **DEAD** | disown 只改 shell 侧，进程本身没变 |

👉 **这张表就是"disown ≠ nohup"的直接证据**：disown 挡的是"shell 转发"，
挡不住外部直接投递的信号。

### 4. `wait` 的行为差异

```bash
$ bash -c 'sleep 0.3 & disown %1; wait %1'
bash: wait: %1: 无此任务          # 任务说明符失效（已不在任务表）

$ bash -c 'sleep 0.3 & p=$!; disown %1; wait $p; echo rc=$?'
rc=0                              # 按 PID 仍然可以等（进程仍是 shell 的子进程）
```

### 5. 非交互 shell 里，bash 退出本来就不转发 SIGHUP

```bash
$ bash -c 'sleep 41 & echo $! > /tmp/p1'   # 父 shell 退出，子进程仍存活
alive
```

👉 所以 **在脚本里 `cmd &` 通常就够了**，`disown` 主要的价值场景是
**交互式登录 shell 退出（logout）** 的场景。

---

## 效果对照表

| 手段 | 在 shell 任务表 | 进程忽略 SIGHUP | 脱离控制终端 | 能 fg/bg 找回 | 关闭终端后 |
|:---|:---:|:---:|:---:|:---:|:---|
| `cmd &` | ✅ | ❌ | ❌ | ✅ | 交互式 shell 会转发 SIGHUP → 死 |
| `cmd & disown` | ❌ | ❌ | ❌ | ❌ | 活（shell 不再转发） |
| `cmd & disown -h` | ✅（仅标记） | ❌ | ❌ | ✅ | 活 |
| `nohup cmd &` | ✅ | ✅ | ❌（stdin 会转 /dev/null，stdout 可能转 nohup.out） | ✅ | 活 |
| `setsid cmd` | ❌ | ❌ | ✅（新会话） | ❌ | 活 |
| `tmux` / `screen` | ✅（在 tmux 自己的会话里） | ❌ | ✅ | ✅（可 attach） | 活 |

---

## 常见坑

1. **状态拿不回来了**：disown 之后退出码、stderr 都收不到，日志必须显式重定向到文件。
2. **`wait %1` 失效**，只能记 PID 后用 `wait <pid>`（或直接 `ps`）。
3. **disown 不是 nohup**：进程仍绑在控制终端上，读 stdin 会拿到 `EIO`/`SIGTTIN`；
   要彻底脱离用 `setsid`（Linux util-linux；macOS 默认没有这个命令）或 `tmux`。
4. **`jobs` 里看不见了**：容易忘了还有野进程在跑，建议用 `pgrep -af a.sh` 复查。
5. **zsh 不支持 `-a` / `-r` / `-h`**，脚本要跨 shell 用时注意。
6. **dash / POSIX sh 没有 `disown`**，需要 `nohup` 兜底。
7. **`disown` 只影响当前 shell**：换一个终端/新开一个 shell 后它是新的"孩子"，管不到。

---

## 选型建议

| 场景 | 推荐 |
|:---|:---|
| 临时跑个后台任务，退出终端不管它 | `nohup cmd > log 2>&1 & disown` |
| 需要看日志、需要能重新 attach 回去 | `tmux` / `screen` |
| 真正的守护进程（开机自启、崩溃重启、资源限制） | systemd unit / Docker / k8s |
| 脚本里在后台跑一段，又想等它完成 | `cmd & pid=$!; ...; wait $pid`（别 disown） |

---

## 参考

- `man bash` → SIGNALS / SHELL BUILTIN COMMANDS (`disown`)
- `man zshbuiltins` → `disown`
- `help disown`（bash 内建帮助）
- [nohup.md](../../docs/nohup.md) —— 后台运行脚本的几种方案对比
- [cheatsheets-bash.md](cheatsheets-bash.md) —— Bash 命令速查表
