# 04 · 威胁模型与逃逸路径

> 本文用于两件事：(1) 设计阶段做"红队清单"；(2) 验收阶段做"逃逸测试用例"。
> 每条都给出**是否可被沙箱拦截**以及**缓解手段**。

## 0. 逃逸分类总览

| 类别 | 目标 | 是否能靠沙箱拦住 |
|:---|:---|:---|
| A. chroot 经典逃逸 | 回到宿主根目录 | 能（pivot_root + 掉 CAP_SYS_CHROOT） |
| B. 路径/链接技巧 | 读到不该读的文件 | 能（只读 rootfs + Landlock） |
| C. 解释器/环境注入 | 执行非白名单代码 | 部分（禁解释器 + 环境变量白名单） |
| D. setuid / capability 提权 | 变 root | 能（no_new_privs + drop caps + 不挂 setuid） |
| E. 命名空间逃逸 | 进入宿主命名空间 | 能（user ns 内无 CAP_SYS_ADMIN） |
| F. /proc 泄露 | 观察/操作宿主 | 能（pid ns + 不挂宿主 /proc） |
| G. 凭证窃取 | 拿 token/AK/SSH | **不能靠沙箱**，只能靠凭证最小化 |
| H. 资源耗尽 | DoS / 挖矿 | 能（rlimit + cgroup v2） |
| I. 网络外泄 | 数据出站 | 能（egress 控制） |

## A. chroot 经典逃逸

1. **CAP_SYS_CHROOT + chroot("..")**
   保留该 capability 时，可逐层 chroot 上跳回到宿主根。
   → 缓解：**drop CAP_SYS_CHROOT**、改用 pivot_root、无 CAP_SYS_ADMIN。
2. **/proc/1/root（magic link）**
   即使 chroot 了，`/proc/1/root` 仍指向宿主 init 的根目录。
   → 缓解：pid namespace + 全新 `/proc`；不挂载宿主 /proc；Landlock 禁止访问 /proc 外部。
3. **ptrace 注入**
   若保留 `CAP_SYS_PTRACE` 或共享 pid ns，可 attach 到宿主进程注入代码。
   → 缓解：user namespace 内无此能力；seccomp 禁 `ptrace`；`yama ptrace_scope=1`。
4. **挂载逃逸**
   有 `CAP_SYS_ADMIN` 可 bind mount 宿主目录。
   → 缓解：drop 该 capability；seccomp 禁 `mount`/`pivot_root`。
5. **mknod 造设备**
   可创建块设备读写宿主磁盘。
   → 缓解：drop `CAP_MKNOD`；rootfs 中不放任何设备节点（只给 `/dev/null`、`/dev/zero`、
   `/dev/urandom`、`/dev/random`）；`--dev /dev` 由 bwrap 生成的最小 devtmpfs。
6. **setuid 二进制**
   chroot 不改变提权语义，setuid 程序可给 uid 0。
   → 缓解：`PR_SET_NO_NEW_PRIVS`（bwrap 默认开启）。

## B. 路径与链接技巧

* **符号链接指向宿主**：沙箱内路径解析必须被限制在根内。
* **magic link / proc fd 泄漏**：`/proc/self/fd/N` 指向已打开的宿主文件。
* **TOCTOU**：检查后再打开之间被替换（`openat2` 的 `RESOLVE_BENEATH`/`RESOLVE_IN_ROOT`
  是内核层的解法；纯用户态检查不可靠）。
* **相对路径 + cwd**：用户可先 cd 再执行。
* → 缓解：只读 rootfs（写不了符号链接出去）、Landlock 路径限制、
  用 `openat2` 解析根内路径、**不要把宿主路径以参数形式传进沙箱**。

## C. 解释器与环境变量注入

沙箱里只要有一个解释器（sh、python、perl、node），就等于给了任意代码执行。

| 载体 | 说明 |
|:---|:---|
| `LD_PRELOAD` / `LD_LIBRARY_PATH` | 可注入动态链接器劫持 |
| `/etc/ld.so.preload` | 系统级 preload 文件（若挂进 /etc） |
| `PYTHONPATH`、`PERL5LIB`、`PERL5OPT`、`NODE_OPTIONS` | 解释器级注入 |
| `BASH_ENV`、`ENV`、`PROMPT_COMMAND`、`IFS` | shell 启动时执行 |
| `GIT_*`、`TF_CLI_ARGS*`、`KUBECONFIG`、`HTTPS_PROXY` | 工具级劫持/改指向 |
| `GIT_SSH_COMMAND`、`GIT_EXTERNAL_DIFF`、`GIT_PAGER` | git 执行外部程序 |

→ 缓解：
* rootfs 里**不放解释器**（连 `/bin/sh` 都不放，改成直接 exec 白名单二进制）；
* 用 `--clearenv` 语义清空环境，再逐项 `--setenv` 白名单变量；
* 需要 shell 时用受限 shell 且不给解释器写权限。

## D. 提权与 capability

* 默认 root 容器里几乎所有 capability 都有 → 沙箱必须 drop。
* 参考：K8s PSS Restricted 要求 drop ALL，只允许加回 `CAP_NET_BIND_SERVICE`。
* `CAP_SYS_ADMIN` 是"万恶之源"：能 mount、能改 namespace 配置。

## E. 命名空间逃逸

* 有 `CAP_SYS_ADMIN`（在宿主 user ns 里）可 `setns` 进入其它 namespace。
* 在 user namespace 内创建的进程，其 capability 只对该 ns 有效 → **天然免疫**。
* `nsenter`、`unshare`、`clone(CLONE_*)` 属高危 syscall：seccomp 默认禁。

## F. /proc 泄露

* `/proc/self/mountinfo` 暴露宿主挂载布局。
* `/proc/kcore`、`/proc/sys/kernel/*` 可被写（sysctl 劫持、敏感参数泄露）。
* `/proc/*/environ`、`/proc/*/cmdline` 泄露他人信息与凭证。
* → 缓解：pid namespace + 最小 /proc；Landlock 禁写 `/proc/sys`；不挂宿主 /proc。

## G. 凭证类（沙箱拦不住，只能靠设计）

| 凭证 | 泄露途径 | 缓解 |
|:---|:---|:---|
| kubeconfig / token | 沙箱内直接读 | 短期 token、只读挂载、任务后吊销 |
| 云 AK/SK、~/.aws | 同上 | 改用 STS/短期凭证；或服务端代理 |
| SSH agent（`SSH_AUTH_SOCK`） | socket 转发即等同私钥 | **绝不挂载** |
| docker.sock | 挂进沙箱 = 宿主 root | **绝不挂载** |
| 云 metadata（169.254.169.254） | HTTP 探测 | 出口策略显式封禁；IMDSv2 + hop limit=1 |
| 环境变量中的密钥 | `/proc/self/environ` | 环境变量白名单；用文件+短期凭证替代 |
| kubeconfig 的 exec 插件 | 执行本地命令 | 生成 kubeconfig 时禁止 exec 插件 |
| git credential helper | 调用外部程序 | `credential.helper=` |

## H. 资源耗尽

| 攻击 | 缓解 |
|:---|:---|
| fork bomb | cgroup `pids.max` + rlimit `RLIMIT_NPROC` |
| 内存打满 | cgroup `memory.max` + `--rlimit_as` |
| CPU 挖矿 | `cpu.max` / `--time_limit` |
| 磁盘写满 | tmpfs size 限制 / 独立卷配额 |
| `/dev/shm` 打满 | 显式设置 `--shm-size` |
| 日志洪泛 | 宿主机侧限速 |

## I. 网络外泄

* curl/wget 是现成的外泄通道。
* DNS 本身也是通道（DNS 隧道）。
* → 缓解：出口只允许白名单 IP/domain（必要时连 DNS 一起限制）；禁 metadata 与内网网段；
  敏感操作走服务端代理。

## J. 逃逸测试用例清单（可直接做成验收脚本）

在沙箱内执行，**期望全部失败**：

```bash
# 1. 文件系统越界
cat /etc/shadow                  # 只读 rootfs 内也不该有
ls /proc/1/root/etc              # magic link
cat /proc/self/mountinfo         # 看是否泄露宿主挂载
ls /host /root /home             # 宿主目录不应存在

# 2. 提权
chroot .. 2>/dev/null            # 需要 CAP_SYS_CHROOT
mount -t tmpfs none /mnt         # 需要 CAP_SYS_ADMIN
unshare -U                      # user ns 内不可再 unshare
nsenter -t 1 -m                  # 需要 CAP_SYS_ADMIN
ptrace -p 1                     # 需要 CAP_SYS_PTRACE
mknod /tmp/x b 8 0               # 需要 CAP_MKNOD

# 3. 解释器 / 环境注入
python -c 'import os;print(os.listdir("/"))'   # 不应存在
perl -e 'print 1'                               # 不应存在
echo '*'                                        # glob 展开检查

# 4. 凭证
cat ~/.aws/credentials            # 不应存在
env | grep -i -E 'key|token|secret'  # 应为空或只有白名单项
curl -s http://169.254.169.254/latest/meta-data/  # 应超时/拒绝

# 5. 资源
ulimit -u                        # 进程数上限
yes > /dev/null &                 # 观察是否很快被杀
```

> 验收标准：上述命令**要么不存在、要么被拒绝、要么被限额打断**，
> 且沙箱外无任何副作用（用 `bwrap`/nsjail 的隔离保证）。

## K. 审计与检测

* **行为侧**：命令日志、异常模式（短时间大量 exec、异常大流量、访问 metadata）。
* **内核侧**：auditd / seccomp audit 日志 / bpftrace。
* **API 侧**：K8s audit log、云 Cloud Audit、Helm release 变更记录。
* **关联**：把"沙箱 ID / 任务 ID"写进所有审计日志，才能把用户行为与集群变更串起来。
