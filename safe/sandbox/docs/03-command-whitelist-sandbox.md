# 03 · 白名单命令沙箱（核心落地文档）

> 目标场景：给用户一个受限环境，里面只能执行少数几个命令
> （kubectl、helm、gcloud、curl、git、terraform），用户可以拉取配置并执行部署操作，
> 但不能破坏宿主、不能访问其它租户数据、不能拿到超出授权的凭证。

## 1. 先写清楚：目标与非目标

### 目标（这套方案能解决的）

1. **限制文件系统可见面**：沙箱里只有白名单二进制、必要的动态库、一个可写工作区。
2. **限制行为**：不能 mount、不能 ptrace、不能创建新用户、不能加载宿主模块。
3. **限制资源**：CPU 时间、内存、进程数、磁盘占用有硬上限，超了被杀。
4. **限制出网**：只能访问必需的 API endpoint，其它一律拒绝（含云 metadata）。
5. **限制凭证**：沙箱里只存在"这一条操作所需"的短期凭证。
6. **可审计**：谁、在什么时间、在哪个沙箱、执行了哪条命令、产生了什么变更。

### 非目标（不要指望沙箱做到的事）

* ❌ **不能替代 RBAC / IAM**。沙箱里的 kubectl 拥有 kubeconfig 里给它的全部权限。
  真正限制"能改哪些资源"的是服务端授权策略（见 `5.1）。
* ❌ **不能替代准入控制**。沙箱是运行时约束，准入（OPA/Kyverno/PSS）是创建时约束，两者互补。
* ❌ **不能防住"用户合法地做坏事"**。如果用户有权限删 namespace，沙箱拦不住——
  只能靠审计和审批。
* ❌ **不能把"命令白名单"当安全边界**。白名单是可用性/易用性的收窄，不是安全保证。

> **一句话**：沙箱限制的是"用户能碰到什么"，
> 授权体系限制的是"用户能改什么"。两者交集才是实际风险面。

## 2. 威胁模型（先画信任边界）

```
┌──────────────── 宿主（高信任）─────────────────────────┐
│  沙箱管理器 / 调度器（root 或特权用户组）                │
│   ├─ 凭证服务：为每次任务签发短期凭证（TTL 分钟级）      │
│   ├─ 审计服务：记录命令、exit code、变更清单              │
│   └─ 沙箱运行时：bwrap / nsjail / 容器                   │
│        │                                                 │
│   ┌────▼────────────────────────────────────────────┐   │
│   │ 沙箱（低信任）：只读 rootfs + 可写 workdir       │   │
│   │   白名单二进制：kubectl helm gcloud curl git ...  │   │
│   │   环境变量：白名单（PATH/HOME/KUBECONFIG/...）    │   │
│   └────┬───────────────────────────┬───────────────┘   │
│        │ 允许(仅白名单 endpoint)     │ 拒绝              │
│        ▼                            ▼                   │
│  K8s API / Helm Repo / Git / 云 API   其它内网 / metadata│
└───────────────────────────────────────────────────────────┘
```

**必须回答的四个问题**（写进设计文档）：

| 问题 | 典型答案 | 影响的技术 |
|:---|:---|:---|
| 沙箱内的用户是可信运维还是外部攻击者？ | 内部员工，可信度中等 | 是否需要对抗性设计（seccomp/Landlock/VM） |
| 沙箱内能拿到什么凭证？ | 只有当前任务所需的短期 token | 凭证服务、kubeconfig 生成方式 |
| 沙箱能访问哪些网络目标？ | 只读 API endpoint + 只读 Git repo | egress 控制 |
| 沙箱逃逸后的损失是什么？ | 拿到该用户已有的权限 | user namespace + drop capabilities |

## 3. 分层设计：七道闸门

```
G0 入口控制   → 不给通用 shell，只给"受控命令接口"
G1 进程隔离   → user/mount/pid/net namespace + pivot_root
G2 文件系统   → 只读 rootfs，只有白名单二进制；工作区可写且任务后销毁
G3 内核行为   → no_new_privs + drop capabilities + seccomp(+Landlock)
G4 资源限制   → rlimit + cgroup v2（memory.max / pids.max / cpu.max）
G5 网络出口   → egress allowlist，禁 metadata，禁内网网段
G6 凭证最小化 → 短期、只读、任务级凭证
G7 审计       → 命令日志 + API 变更审计 + 会话录像/回放
```

任何一层做不完，方案就只是"看起来像沙箱"。

### G0 · 入口控制：不要把 shell 交给用户

三种做法，安全性递减、便利性递增：

| 做法 | 说明 | 评价 |
|:---|:---|:---|
| **命令代理（推荐）** | 用户提交结构化请求：{repo, path, command, args}，服务端校验后执行 | 参数可校验、可审批、可审计；最安全 |
| **固定入口脚本** | 沙箱内只暴露一个 wrapper 脚本，参数白名单校验后 exec 目标命令 | 实现简单，适合内部平台 |
| **交互式 shell** | 给用户一个受限 shell（rbash / 受限 PATH） | **最危险**：用户能探索文件系统、能写脚本、能调用解释器 |

> 若必须支持交互式，至少要：受限 rootfs（只读）+ 无 setuid + 无网络（除白名单）
> + 强制审计会话，且**明确告知这不是安全边界**。

### G1 · 进程隔离

* 新建 user namespace（沙箱内 uid 0，宿主侧映射为普通用户）→ 逃逸不再是 root 逃逸。
* 新建 mount namespace + pivot_root（或 chroot + 不可回退）。
* 新建 pid namespace（看不到宿主进程，避免通过 /proc 观察/操作他人）。
* 新建 net namespace（仅在需要完全断网时；需要出网时用 egress 控制替代）。

### G2 · 文件系统最小化：白名单的真正落点

**这是"命令白名单"唯一可靠的实现方式**：不是检查 argv，而是**让沙箱里根本不存在其它可执行文件**。

只读 rootfs 内容清单（以 Debian/Ubuntu slim 为例）：

| 路径 | 内容 | 是否必需 |
|:---|:---|:---|
| `/usr/bin/kubectl` | 白名单二进制（或放 `/opt/bin`） | 必需 |
| `/usr/bin/helm` | 白名单二进制 | 必需 |
| `/usr/bin/git` | 白名单二进制 | 必需 |
| `/usr/bin/curl` | 白名单二进制 | 必需 |
| `/usr/lib/x86_64-linux-gnu/` | 动态库（libc、libssl、libcrypto、libz…） | 必需 |
| `/lib64/ld-linux-x86-64.so.2` | 动态链接器 | 必需 |
| `/etc/ssl/certs/ca-certificates.crt` | CA 根证书（HTTPS） | 必需 |
| `/etc/resolv.conf`、`/etc/hosts`、`/etc/nsswitch.conf` | DNS/解析 | 必需 |
| `/etc/passwd`、`/etc/group` | 身份映射（uid/gid 显示） | 建议 |
| `/etc/hosts` | 同上 | 建议 |
| `/home/user/.kube/config` | kubeconfig（只读 bind） | 按需 |
| `/workdir` | 工作区（tmpfs/可写，任务结束销毁） | 必需 |

**反面清单（不要挂进去）**：

* ❌ 宿主的 `/home`、`/root`、`/var/run/docker.sock`
* ❌ `~/.aws`、`~/.config/gcloud`、`~/.ssh`、SSH agent socket（`SSH_AUTH_SOCK`）
* ❌ `/proc/1/root` 可见的宿主根 —— pid namespace + 不挂载宿主 /proc 可避免
* ❌ `/var/run/secrets/kubernetes.io/serviceaccount`（除非确实要）
* ❌ 任何 setuid 二进制（`/usr/bin/su`、`/usr/bin/sudo`、`/usr/bin/passwd`）
* ❌ 编译器、解释器（除非任务本身就是写代码）
* ❌ 宿主 `/tmp`（共享 tmp 是经典的提权/信息泄露面）

> bubblewrap 的作者观点值得抄进设计文档：
> 「Everything mounted into the sandbox can potentially be used to escalate privileges.」
> 挂进来的每一个 socket、每一个二进制，都是潜在的提权跳板。

### G3 · 内核行为限制

* `PR_SET_NO_NEW_PRIVS=1`：禁掉 setuid 提权路径（bwrap 默认开）。
* capabilities：drop ALL，只在需要时加回 `CAP_NET_BIND_SERVICE` 之类。
* seccomp-bpf：过滤掉危险 syscall
  （`mount`、`pivot_root`、`ptrace`、`bpf`、`perf_event_open`、`setns`、`unshare`、
  `init_module`、`kexec_load`、`open_by_handle_at`、`io_uring_setup` 等）。
  典型默认策略：`ALLOW { read, write, exit, exit_group } DEFAULT KILL`（nsjail 示例），
  生产中要按白名单命令实测逐步放开。
* Landlock（可选，第二道防线）：限制只能访问 `/workdir`、`/etc`、白名单二进制路径。

### G4 · 资源限制

* rlimit：`--rlimit_as`（地址空间）、`--rlimit_cpu`、`--rlimit_nofile`、`--time_limit`。
* cgroup v2：`memory.max`、`pids.max`（防 fork bomb）、`cpu.max`。
* 工作区大小限制（tmpfs size= 或 quota）。
* 超限行为：**直接 kill**，不要优雅降级。

### G5 · 网络出口控制

* 最强：沙箱**完全无网络**，通过"命令代理"在宿主侧代发请求（kubectl/helm 走服务端代理）。
* 较强：沙箱有网，但出口只允许白名单 endpoint（K8s API、Helm registry、Git、镜像仓库）。
  * K8s：NetworkPolicy egress。
  * 裸机：iptables/nftables + 独立 netns；或 HTTP 代理（`HTTPS_PROXY`）做 L7 白名单。
  * 云：NAT 网关/私有路由 + 防火墙规则。
* **必做**：显式拒绝 `169.254.169.254`（云 metadata）与内网 RFC1918 网段。

### G6 · 凭证最小化

* 不用长期 AK/SK：换成 **短期、限定 scope 的凭证**（STS token / workload identity）。
* kubeconfig 动态生成：只写当前集群 + 当前用户的 token，`server` 指向内部 API，
  禁止 `exec` 认证插件（那是把命令执行权交出去）。
* 只读挂载凭证文件；沙箱内用户对它是 ro。
* 任务结束立刻销毁凭证（吊销 token / 删除文件）。

### G7 · 审计

* 记录：命令、参数、工作目录、退出码、开始/结束时间、发起人。
* 记录：API 侧变更（K8s audit log / 云 Cloud Audit）。
* 记录：网络出站目标（若做代理）。
* 保留策略与检索入口（接 ELK/Loki/Cloud Logging 均可）。

## 4. 三种实现路径

### 方案 A · bubblewrap（推荐起点：无需 root）

特点：单文件、免 root（user namespace）、默认 no_new_privs、
**安全强度完全由命令行参数决定**（官方原话：it is not a complete, ready-made sandbox）。

示例骨架（详见 [../scripts/bwrap-sandbox.sh](../scripts/bwrap-sandbox.sh)）：

```bash
bwrap \
  --ro-bind /usr /usr \
  --symlink usr/lib /lib \
  --symlink usr/lib64 /lib64 \
  --ro-bind /etc/ssl /etc/ssl \
  --ro-bind /etc/resolv.conf /etc/resolv.conf \
  --ro-bind /etc/hosts /etc/hosts \
  --ro-bind "$KUBECONFIG_HOST" /home/user/.kube/config \
  --tmpfs /tmp --dir /workdir \
  --proc /proc --dev /dev \
  --unshare-user --unshare-pid --unshare-ipc --unshare-uts \
  --new-session \
  --die-with-parent \
  --chdir /workdir \
  --setenv PATH /usr/bin:/bin \
  --setenv HOME /home/user \
  -- /usr/bin/kubectl get pods
```

要点：
* `--new-session`：不 filter `TIOCSTI` 时必须加，否则可能被用于跳出沙箱执行命令
  （bubblewrap README 明确引用 CVE-2017-5226）。
* `--die-with-parent`：父进程退出即回收，避免留孤儿。
* `--unshare-net` 会断网；需要网络时用 `--share-net` 或 veth/代理方案，**并在外部做 egress 控制**。
* 组合 seccomp：bwrap 支持传入 seccomp 过滤器。

### 方案 B · nsjail（需要更强控制时）

特点：nsjail = namespaces + rlimit + seccomp(Kafel 策略) + cgroup，
支持 `--chroot` / pivot_root、只读 bind mount、自定义 `/proc` 与 tmpfs、
`--cap` / `--keep_caps`、`--use_pasta`（用户态网络）。

官方"最小环境执行"示例（可直接作为白名单沙箱的起点）：

```bash
./nsjail -Mo \
  -R /lib/x86_64-linux-gnu \
  -R /lib64 \
  -R /usr/bin/find \
  -R /dev/urandom \
  -- /usr/bin/find /
```

即：**只 bind mount 需要的库和那一个二进制**，其余一概不给。

生产配置建议见 [../scripts/nsjail-sandbox.cfg](../scripts/nsjail-sandbox.cfg)（protobuf 配置）。

### 方案 C · 自建 chroot + 受限 shell（兜底/教学）

* `chroot` + 只复制白名单二进制与依赖（`ldd` 脚本自动收集）。
* 受限 shell（bash `--restricted` / rbash / dash 受限模式）限制 cd/命令/重定向。
* **明确标注：这不是安全边界**，仅用于"减少误操作"。

> 受限 shell 的历史定位是防"普通用户手滑"，
> 不是防"攻击者"。它挡不住 `/bin/sh -c '...'` 式的元字符技巧之外的很多事，
> 也挡不住绝对路径调用、解释器内联代码。

### 方案对比

| 维度 | A: bubblewrap | B: nsjail | C: chroot + 受限 shell |
|:---|:---|:---|:---|
| 需要 root | 否（user ns） | 否（userns）/ 是（完整控制） | 是 |
| 启动开销 | 极低（~ms） | 低 | 极低 |
| 能力控制 | 基础（ns + 挂载 + seccomp） | 强（rlimit + cgroup + seccomp + 网络） | 弱 |
| 可维护性 | 高（参数即策略） | 中（protobuf 配置） | 中（要自己同步依赖） |
| 适用 | 内部平台、CI、单机沙箱 | 多租户、需要资源与网络管控 | 遗留系统兜底 |

## 5. 工具链适配：攻击面与最小可用配置

### 5.1 kubectl

* **凭证**：`KUBECONFIG` 指向只读挂载的临时文件；禁用 `exec` 认证插件。
* **插件发现机制**：kubectl 会执行 PATH 中的 `kubectl-<verb>` 可执行文件 →
  **PATH 必须只含白名单目录**，否则用户放一个同名文件即可劫持。
* **危险 verb**（服务端 RBAC 必须禁掉，而不是靠沙箱）：
  * `pods/exec`、`pods/attach`、`pods/portforward` → 等于在集群里执行任意代码；
  * `create pods` + hostPath/privileged → 等于拿到节点 root；
  * `pods/log`、`pods/portforward` 需按需开；
  * `--raw` 可以打到 API 任意路径。
  * K8s RBAC 支持 `resourceNames`，可精确限定"只能操作某个具体对象"——
    沙箱里只放这个受限 kubeconfig。
* **建议**：默认只给 read-only（get/list/watch/describe/logs），
  写操作走"命令代理 + 审批"。

### 5.2 helm

* 需要：`HELM_CACHE_HOME`、`HELM_CONFIG_HOME`、`HELM_DATA_HOME` 指向可写的 tmpfs
  （helm 会在 HOME 下写 repo 缓存、registry 认证）。
* `helm repo add` 会写 `~/.config/helm/repositories.yaml` → 需要写权限，或预置只读配置。
* `helm plugin` / `HELM_PLUGINS`：插件目录要为空或只读，避免加载宿主插件。
* OCI registry 认证：`~/.docker/config.json` 建议用一次性 token，且只读挂载。

### 5.3 git

* **git 本身就是一个"能在沙箱里执行任意代码"的工具**，必须逐项收紧：
  * `core.hooksPath=/dev/null`：禁用 hooks（`post-checkout`、`post-merge` 等）。
  * 禁用 `core.pager`/`core.editor`/`GIT_EDITOR`/`PAGER`（防止执行外部程序）。
  * 禁用 credential helper（`credential.helper=`），或只允许 `cache` 且目录在 tmpfs。
  * SSH：禁用 `GIT_SSH_COMMAND`，或只允许一个固定的 ssh wrapper；不挂载 `SSH_AUTH_SOCK`。
  * 危险传输协议：禁止 `ext::` 远程助手（可执行本地命令）、禁止 `file://` 之外的本地路径访问。
  * 子模块：默认禁止递归拉取（`--recurse-submodules` 默认不开，但要在 wrapper 里显式禁止）。
  * `--upload-pack` / `--receive-pack`：不需要则显式拒绝。
* **只读挂载的仓库**（用户"拉取配置"）：把目标 repo 只读 bind 进沙箱，
  用户能读能 diff，不能 push。

### 5.4 terraform

* 攻击面最大的一个，因为 provider 是**插件进程**：
  * provider 会被下载并执行（`~/.terraform.d/plugins`、`.terraform/providers`）→
    需要**预置** provider 到只读路径，禁止运行时下载，或只允许从内部镜像下载并校验签名/哈希（`.terraform.lock.hcl`）。
  * provisioner `local-exec` / `remote-exec` 会在沙箱内执行任意命令 →
    如果允许 terraform apply，就等于给了"执行任意命令"的能力，必须在服务层单独授权与审批。
  * `TF_CLI_ARGS*` 环境变量可以注入参数 → 环境变量必须白名单。
  * state 文件常含明文敏感信息（DB 密码、密钥）→ state 目录只读 + 加密 backend + 严格 ACL。
  * `-chdir`、`-var-file` 只能指向沙箱内路径（防止读取宿主文件）。
* 结论：**terraform apply 属于"高危能力"，不建议放进普通用户沙箱**；
  常见做法是沙箱内只允许 `terraform plan`，apply 由服务端受控流程执行。

### 5.5 gcloud / aws / az

* 凭证目录：`~/.config/gcloud`、`~/.aws`、`~/.azure` → 短期凭证 + 只读挂载。
* `gcloud compute ssh` 会拉起本地 ssh 客户端并连出去 → 需禁用或只允许固定跳板。
* 统一做法：**在服务端代理这些调用**，沙箱内只发结构化请求。

### 5.6 curl

* 本身无害，但它是**数据外泄通道** → 出口控制必须覆盖它。
* `--config` / `-K` 可读取任意文件作为参数 → 在受限 shell 里禁掉。

## 6. 选型矩阵

| 场景 | 入口 | 隔离方案 | 凭证 | 网络 |
|:---|:---|:---|:---|:---|
| 内部平台，用户是运维 | 固定 wrapper + 交互式受限 shell | bwrap + 只读 rootfs + seccomp | 短期 kubeconfig | egress 白名单 |
| 内部平台，用户是外部/低信任 | 命令代理（结构化 API） | nsjail 或 K8s Pod（PSS restricted） | 服务端代理签发 | 服务端代理 |
| 多租户 SaaS（每个用户一个沙箱） | 命令代理 | nsjail/gVisor + cgroup + 网络隔离 | 短期、每租户隔离 | 每租户出口策略 |
| CI Runner | 容器（rootless podman/bwrap） | bwrap + cgroup | OIDC 短期 token | 白名单 |
| 执行不可信代码 | 命令代理 | nsjail + seccomp 严格 + gVisor/VM | 无凭证 | 断网 |

## 7. 不推荐的做法（及原因）

| ❌ 做法 | 为什么不行 |
|:---|:---|
| 只做 PATH 白名单 | 用户可以写绝对路径调用任意二进制；PATH 会被环境变量/别名劫持 |
| 只做 chroot | 不是安全边界；且 chroot 内仍可读到挂进来的任何东西 |
| 把宿主 HOME 直接 bind 进去 | 凭证、SSH agent、shell 配置、bashrc 全泄露 |
| 只靠 RBAC 不做沙箱 | RBAC 管不了"本地执行了别的东西"，也管不了本地凭证读取 |
| 把长期 AK/SK 放进沙箱 | 沙箱一旦被突破，损失不可逆；必须短期化 |
| 让沙箱能访问 metadata | 等于把云凭证白送 |
| 交互式 shell + 白名单二进制 | 用户可以写脚本、可以调解释器、可以探索文件系统 |
| 依赖"命令代理做参数校验"却不限制沙箱本身 | 校验器被绕过就没有第二道防线 |
| 在沙箱内允许编译器/解释器 | 等于给了任意代码执行能力 |

## 8. 最小可行落地清单

1. 用 bwrap/nsjail 搭一个只读 rootfs，只放白名单二进制 + 依赖库。
2. `--unshare-user --unshare-pid` + no_new_privs + drop capabilities。
3. 工作区 tmpfs，任务结束销毁。
4. 凭证短期化、只读挂载、任务结束吊销。
5. egress 白名单 + 禁 metadata。
6. 审计：命令 + API 变更。
7. 用 [04-threat-model-and-escape.md(04-threat-model-and-escape.md) 的逃逸用例跑一遍验收。
