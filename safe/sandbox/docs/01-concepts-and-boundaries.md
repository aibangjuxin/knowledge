# 01 · Sandbox 的概念与边界

## 1. 一词多义：Sandbox 在计算机领域的三层含义

日常说的"沙箱"其实混着三层不同的问题。先拆开，后面的所有选型都建立在这三层之上。

| 层 | 问题 | 典型技术 | 失败后果 |
|:---|:---|:---|:---|
| **可见性层** | 进程能看到哪些文件/目录/设备？ | chroot、pivot_root、mount namespace、overlayfs | 读到宿主密钥、配置、其他租户数据 |
| **可执行性层** | 进程能执行哪些程序/系统调用？ | 只读 rootfs + 白名单二进制、seccomp-bpf、Landlock、PATH 隔离、受限 shell | 执行未授权程序、利用 syscall 提权 |
| **权限层** | 进程能对外部做什么（网络、CPU、内存、API）？ | network namespace、NetworkPolicy、cgroup v2、rlimit、RBAC、云侧 IAM | 挖矿、占满资源、横向访问其他集群/账号 |

**关键认知：三层是正交的，缺一层就有一类逃逸路径。**
只做可见性层（chroot）→ 用户能执行沙箱里的任意二进制；
只做可执行性层（PATH 白名单）→ 用户能读宿主任意文件。

## 2. chroot 是什么，不是什么

### chroot 做了什么

* 系统调用 `chroot(path)` 把调用进程的"根目录"切换为 `path`，之后 `..` 不能再越过该根。
* 需要 `CAP_SYS_CHROOT`（root 拥有）。
* 之后仍然使用**宿主内核**、**宿主文件系统**（除了被切换的根下可见部分）、**宿主网络栈**（除非另行隔离）。
* 常见于"打包一个最小运行环境"：`debootstrap`、`apk --root`、静态编译工具链自解压、容器镜像构建。

### chroot 不是什么

* **不是安全边界**。历史上有大量经典的 chroot 逃逸（详见 [04-threat-model-and-escape.md(04-threat-model-and-escape.md)）：
  * 保留 `CAP_SYS_CHROOT` 时，`chroot("..")` 可以层层上跳；
  * `/proc/1/root`、`/proc/<pid>/root` 是指向宿主根目录的"硬链接"；
  * `ptrace`、`mount`、`mknod` 等能力可被用来重新取得宿主视图；
  * setuid 程序在 chroot 内仍可提权（chroot 不改变 `no_new_privs` 语义）。
* **不改变凭证**。chroot 里的 `~/.aws`、`~/.kube/config`、`~/.config/gcloud` 一样能读到（除非不挂进去）。
* **不限制网络**。能出网就能访问云 metadata（`169.254.169.254`）或内网服务。

### 现代替代：pivot_root / mount namespace

* `pivot_root` 把"旧根"整体挪到新根之下，配合 mount namespace 可做到"进去了就回不来"，
  比 chroot 更适合做一次性沙箱。
* 现代工具（bubblewrap、nsjail、systemd-nspawn、containerd、podman）默认都用
  **new mount namespace + pivot_root（或等价方案）**，而不是裸 chroot。
* bubblewrap 的 README 明确说明：它用 `PR_SET_NO_NEW_PRIVS` 关掉 setuid 二进制，
  而 setuid 正是"从 chroot 里逃出去"的传统方式之一。

## 3. Sandbox 与容器的关系

> 容器 = namespaces（看得见什么）+ cgroup v2（能用多少资源）+ overlayfs（文件系统视图）
> ` + capabilities（能做什么特权操作）+ seccomp（能调哪些 syscall）` + LSM（可选加强）

所以：

* **容器就是"通用沙箱"**，只是默认策略太宽松（网络共享、root 用户、几乎全部 syscall 可用）。
* **"沙箱化一个命令"= 给容器/人名空间收窄策略**，而不是另一套完全不同的技术。
* 反过来，`chroot` 可以理解为"容器的文件系统那一半"。只做 chroot ≈ 只做了容器的五分之一。

## 4. Sandbox 的四类典型应用场景

| 场景 | 典型诉求 | 常用技术组合 | 对应文档 |
|:---|:---|:---|:---|
| **A. 不可信代码执行** | 跑用户/外部提交的代码，崩了不影响宿主 | nsjail / gVisor / 微型 VM + seccomp + rlimit + cgroup | [05](05-reference-architectures.md) 第 5 节 |
| **B. 受限的运维操作** | 让用户能 kubectl/helm/gcloud，但不许乱来 | 只读 rootfs + 命令白名单 + RBAC/IAM + 出网控制 | [07](07-restricted-ops-sandbox.md)（架构设计，另有 [03](03-command-whitelist-sandbox.md) 讲实现） |
| **C. 构建与测试隔离** | 构建不污染宿主、依赖干净 | 容器 / rootless podman + overlayfs + cgroup | [05](05-reference-architectures.md) 第 3 节 |
| **D. 策略执行与审计** | 把安全策略变成可执行、可审计的规则 | OPA Gatekeeper / Kyverno + seccomp/capability 校验 | [05](05-reference-architectures.md) 第 4 节 |

本目录以 **B** 为主线展开（用户原始场景），其余场景作为对照。

## 5. 一条贯穿全文的主线

判断任何"沙箱方案"是否靠谱，只问三个问题：

1. **谁在里面跑？**（可信运维 vs 不可信用户）——决定要不要对抗性设计。
2. **能碰到什么凭证？**（kube token、云 AK、SSH agent、metadata）——决定横向移动半径。
3. **失败了会怎样？**（只影响自己 / 影响宿主 / 影响其他租户）——决定投入多少隔离强度。

> 与本仓库 [OPA-Gatekeeper/](../../OPA-Gatekeeper/) 目录的关联：
> 场景 B 与 D 常常需要联动——沙箱负责"跑起来不越界"，
> 准入策略（Gatekeeper/Kyverno/OPA）负责"不许创建这种沙箱"。
> 两层都要有，只有一层等于没有。
