# 02 · 隔离技术全景与对比

> 本文的语义以 Linux 内核官方文档为准（见 [../references.md](../references.md)）：
> Landlock / seccomp / cgroup v2 部分逐条对应内核文档；其余为通用工程实践总结。

## 1. 总览：一张"能挡住什么"的表

| 技术 | 解决哪一层 | 是否需要 root | 主要局限 |
|:---|:---|:---|:---|
| chroot | 可见性 | 需要 `CAP_SYS_CHROOT` | 不是安全边界（见 [04](04-threat-model-and-escape.md)） |
| pivot_root + mount namespace | 可见性 | 需要（配合 user namespace 可免） | 仍需配合其它层 |
| mount namespace | 可见性 | 需要（user ns 下可免） | 不限制 open() 以外的路径技巧 |
| user namespace | 身份 | 否（内核允许 unprivileged userns 时） | 内核 3.8+；发行版可能禁用 |
| capabilities | 权限 | 否（可主动 drop） | 粒度粗，cap 列表容易手滑 |
| `PR_SET_NO_NEW_PRIVS` | 权限（禁止提权） | 否 | 不阻止已获得的权限被使用 |
| seccomp-bpf | 可执行性（syscall） | 否（需 no_new_privs 或 CAP_SYS_ADMIN） | 只管 syscall，不理解 argv 语义 |
| Landlock | 可执行性（路径/动作） | 否（**非特权进程可自我限制**） | 内核 5.13+；需按 ABI 版本做降级 |
| rlimit / ulimit | 资源 | 否 | 粗粒度、无全局视图、可被绕过（多进程） |
| cgroup v2 | 资源 | 需要（delegation 可下放） | 需要 cgroup v2 统一层级 |
| network namespace | 权限（网络） | 需要（user ns 下可免） | 只隔离网卡，不做 L7 过滤 |
| LSM（AppArmor/SELinux） | 可执行性 + 权限 | 需要 | 策略学习成本高，容器内易被 profile 覆盖 |
| gVisor / Kata / 微型 VM | 全栈（用户态内核 / 硬件边界） | 需要（部分场景可 user ns） | 性能开销、镜像兼容 |

## 2. 可见性层

### chroot

* 语义：切换进程根目录，`..` 不能越过。
* 权限：`CAP_SYS_CHROOT`。
* 定位：**环境打包工具**，不是隔离原语。现代实现应优先用 pivot_root / mount namespace。

### pivot_root

* 语义：把旧根整体移到新根之下，再 umount 旧根——进去之后**回不去**。
* 必须配合新的 mount namespace（否则会污染宿主挂载表）。
* nsjail、bubblewrap、systemd-nspawn、容器运行时都在用。

### mount namespace

* 每个 namespace 有独立的挂载表：挂载点、nodev/nosuid/noexec 标志、bind mount。
* bubblewrap 的做法是"新建一个空 tmpfs 作为根，然后按参数逐条 bind 进去"，
  因此**挂什么、挂到哪、是否只读，完全由命令行参数决定**。
* bubblewrap README 强调：绑定进来的目录默认以 nodev 方式挂载，可指定只读。

### overlayfs（容器写层）

* 沙箱内"可写"的部分用 tmpfs 或 overlay upperdir，**任务结束即销毁**——
  这是防止"用户把东西留在宿主上"的关键手段。

### Landlock（路径级限制，可与非特权进程使用）

内核文档原文要点：

> The goal of Landlock is to enable restriction of ambient rights (e.g. global filesystem or network
> access) for a set of processes. Because Landlock is a stackable LSM, it makes it possible to create
> safe security sandboxes as new security layers... Landlock empowers any process, **including
> unprivileged ones, to securely restrict themselves.**

* 文件系统 access rights（部分）：`LANDLOCK_ACCESS_FS_EXECUTE`、`WRITE_FILE`、`READ_FILE`、
  `READ_DIR`、`REMOVE_DIR`、`REMOVE_FILE`、`MAKE_*`（CHAR/DIR/REG/SOCK/FIFO/BLOCK/SYM）、
  `REFER`（ABI ≥ 2）、`TRUNCATE`（ABI ≥ 3）、`IOCTL_DEV`（ABI ≥ 5）、`RESOLVE_UNIX`（ABI ≥ 9）。
* 网络规则：TCP 自 ABI v4，UDP 自 ABI v10。
* capability 规则与 namespace 规则自 ABI v12。
* **规则集必须显式声明"默认拒绝哪些 right"**（handled_access_fs），
  这既是前向兼容要求，也是"默认拒绝"语义的来源。
* 版本探测：`landlock_create_ruleset(NULL, 0, LANDLOCK_CREATE_RULESET_VERSION)`
  返回 ABI 号；ENOSYS = 内核不支持，EOPNOTSUPP = 内核支持但被禁用。
* 官方建议 "best-effort"：运行时探测 ABI，只启用支持的子集。

> 在"白名单命令沙箱"里，Landlock 可以作为第二道防线：
> 即使 rootfs 里意外多了一个二进制，也限制它只能访问白名单路径。

## 3. 身份与权限层

### user namespace

* 进程可以在 namespace 内拥有 root（uid 0），而宿主侧映射成一个普通 uid。
* 这是 bubblewrap **免 root 运行**的基础，也是 K8s `UserNamespacesSupport`
  （min server version v1.25）与 CRI-O 1.25+ 用户命名空间支持的基础。
* 注意：发行版可能通过 `kernel.unprivileged_userns_clone=0` 等 sysctl 关闭。

### capabilities

* 关键点：**root 用户 ≠ 全部能力**。在沙箱里应当 drop 掉 `CAP_SYS_ADMIN`、`CAP_SYS_CHROOT`、
  `CAP_SETUID`、`CAP_DAC_OVERRIDE` 等，只保留确有需要的（如 `CAP_NET_BIND_SERVICE`）。
* K8s Pod Security Standards 的 Restricted 策略要求：**drop ALL，再按需加回**
  （默认只允许加回 `CAP_NET_BIND_SERVICE`）。

### `PR_SET_NO_NEW_PRIVS`（no_new_privs）

* 设置后，进程及其子进程**无法通过 setuid/setgid/capability 获得更多权限**。
* seccomp 过滤器模式的前置条件（内核文档）：
  > Prior to use, the task must call prctl(PR_SET_NO_NEW_PRIVS, 1) or have CAP_SYS_ADMIN.
* bubblewrap 默认开启它，README 说明这是为了"关掉 setuid 二进制"这一传统逃逸路径。

## 4. 行为过滤层

### seccomp-bpf

* 三种模式：`SECCOMP_MODE_DISABLE`（关闭）、`SECCOMP_MODE_STRICT`（只允许 read/write/exit/sigreturn）、
  `SECCOMP_MODE_FILTER`（BPF 过滤器）。
* 过滤器模式的典型写法（内核文档）：

  ```c
  prctl(PR_SET_SECCOMP, SECCOMP_MODE_FILTER, prog);
  ```

* 优点：内核态强制、无法被用户态绕过；粒度到 syscall + 参数。
* 局限：**不理解参数语义**。允许 execve 就等于允许执行任何可执行文件；
  允许 open 就无法区分"打开配置"和"打开 /etc/shadow"。
  所以"命令白名单"不能靠 seccomp 实现，必须靠**文件系统可见性**实现。

### Landlock

见 `2。相比 seccomp，它理解"路径 + 动作"，适合做"只允许访问这些目录"。

### LSM（AppArmor / SELinux）

* 基于路径/标签的强制访问控制，粒度最细，但策略复杂、调试成本高。
* 在多租户 SaaS 里，容器内通常继承宿主 profile，容器之间隔离效果下降——
  实践中常与 seccomp/Landlock 叠加而非替代。

## 5. 资源层

### rlimit

* ulimit 层面：CPU 时间、地址空间、文件描述符数、核心转储大小、栈大小等。
* nsjail 直接映射为 `--time_limit`、`--rlimit_as`、`--rlimit_cpu`、`--rlimit_nofile`。
* 局限：**没有全局视图**。限制"每个进程 512MB"挡不住"fork 100 个进程"。

### cgroup v2

* 统一层级（v1 的多挂载点模型已淘汰），关键文件：
  * `memory.max` —— 内存上限（单值文件）
  * `pids.max` —— 进程数上限（单值文件）
  * `cgroup.subtree_control` —— 向下传播控制器（echo "+cpu +memory -io" > cgroup.subtree_control）
  * "no internal process" 约束：非 root cgroup 内部不能再放进程，必须分层（threaded subtree 除外），
    这是防止"绕过控制器"的关键。
* nsjail 暴露为 `--cgroup_mem_max`、`--cgroup_pids_max`、`--cgroup_cpu_ms_per_sec`。
* cgroup v2 是**资源侧唯一能真正兜底**的机制（rlimit 会被多进程绕过）。

## 6. 网络层

* network namespace：独立网卡/路由，只有 lo（bubblewrap 的 `--unshare-net`）。
  注意：**隔离网卡 ≠ 限制出网**。若需要访问 API，必须显式把网络接回去，
  并用 egress 策略限制目标（见 [03](03-command-whitelist-sandbox.md) `6）。
* K8s 侧用 NetworkPolicy 做 L3/L4 出口控制；云侧再叠一层（NAT 网关 / 代理 / 防火墙）。
* 云环境的 `169.254.169.254`（metadata）**必须在出口策略里显式封禁**，
  这是"沙箱内程序偷走云凭证"最常见的路径。

## 7. 更重的隔离

| 方案 | 机制 | 适用 |
|:---|:---|:---|
| gVisor | 用户态实现内核（Sentry），拦截 syscall | 容器兼容性好、性能可接受的中等强度隔离 |
| Kata Containers | 每个 Pod 一个轻量 VM | 需要接近 VM 强度又要 K8s 编排 |
| Firecracker | KVM 微型 VM + jailer（cgroup + chroot + seccomp） | Serverless / 多租户函数执行 |
| 完整 VM | 硬件虚拟化 | 强隔离、启动慢 |

> 层级越高，性能与运维成本越高。**先用进程级隔离（nsjail/bwrap/容器），
> 只有在威胁模型要求"面对恶意内核利用"时才上 VM。**

## 8. 选型原则

1. **先定威胁模型，再选技术**（见 [04](04-threat-model-and-escape.md)）。
2. **能免 root 就免 root**（user namespace），减少"沙箱逃逸 = root 逃逸"的爆炸半径。
3. **默认拒绝**：文件系统默认不给、syscall 默认不给、网络默认不给，**按需开口**。
4. **用内核机制而不是应用层检查**：
   "命令是不是在白名单里"应用层检查会漏；"rootfs 里只有白名单二进制 + seccomp"是内核层保证。
5. **纵深防御**：Landlock + seccomp + cgroup + 只读 rootfs + 出网控制，任意一层被绕过仍有兜底。
