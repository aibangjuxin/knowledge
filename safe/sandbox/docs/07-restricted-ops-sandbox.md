# 07 · 受限运维操作沙箱（架构设计）

> 本文把 [01 · 概念与边界](01-concepts-and-boundaries.md) 里的 **B. 受限的运维操作** 场景单独抽出来，
> 按**架构设计**的粒度展开：目标与非目标、威胁模型与攻击面枚举、能力模型、
> 命令白名单的工程实现、参考架构、方案选型、**我们能做到什么程度**、落地路线与验收标准。
>
> 定位：这是**设计文档**，不是可直接投产的配置。所有示例用占位符
> （`example-project`、`example-namespace`、`example-cluster`、`example-repo`）。

---

## 1. 场景定义

### 1.1 一句话

**让授权用户在他自己的权限范围内执行运维操作，同时把「操作失误」和「被诱导/被劫持后的横向移动」
的爆炸半径压到最小，并且留下可审计、可回放的证据链。**

### 1.2 三元组

| 维度 | 说明 |
|:---|:---|
| **主体（Who）** | 平台/业务开发者、值班 SRE、外部合作方、CI 流水线、AI Agent |
| **客体（What）** | K8s 集群与 namespace、Git 仓库、云项目（IAM）、Helm release、Terraform state |
| **操作（How）** | 查询（`get` / `logs` / `describe` / `diff`）、变更（`apply` / `upgrade` / `rollout`）、回滚、排查（`exec` / `port-forward` / `debug`） |

### 1.3 典型诉求（按真实优先级排序）

1. **"我能自己查状态"** —— 80% 的值班请求是只读的（看日志、看事件、看 diff、看成本）。
2. **"我能做一类受限的变更"** —— 滚动重启、回滚某个 release、重跑某个 Job、切流量权重。
3. **"我不能做的是别的事"** —— 不能删集群、不能读别人的密钥、不能连到生产数据库、不能挖矿。
4. **"出了事要能查"** —— 知道谁在什么时候对什么资源做了什么。

### 1.4 与其它场景的关系

| 场景 | 隔离对象 | 我们的关注点 |
|:---|:---|:---|
| A. 不可信代码执行 | 第三方提交的代码 | 宿主机安全，本场景**不含** |
| **B. 受限的运维操作** | **有身份但需约束的操作者** | **本文** |
| C. 构建与测试隔离 | 构建过程 | 资源与依赖隔离，本场景**不含** |
| D. 策略执行与审计 | 合规规则 | 只借用其 OPA / 准入控制思路 |

---

## 2. 目标与非目标

### 2.1 目标（做得到，且值得做）

| # | 目标 | 可验证的判据 |
|:---|:---|:---|
| G1 | **操作失误可被拦截** | 越权/高危子命令在执行前被拒并给出可读原因 |
| G2 | **横向移动半径可控** | 沙箱内拿不到其它 namespace/仓库/项目的凭证与配置 |
| G3 | **凭证最小化 + 短生命周期** | 沙箱内无长期凭证；凭证按会话注入、到期即失效 |
| G4 | **全程可审计** | 每次操作有主体、目标、argv、决策结果、时间戳、出口流量记录 |
| G5 | **不可信输入不直接落地** | 从网络/仓库拉取的内容不能变成执行代码 |
| G6 | **失败即关（fail-closed）** | 策略服务不可达时拒绝执行，而不是放行 |
| G7 | **平台自身不成为攻击面** | 控制面与执行面分离，执行面被攻破拿不到策略与审计数据 |

### 2.2 非目标（明确不做，避免架构跑偏）

| # | 非目标 | 原因 |
|:---|:---|:---|
| N1 | 防用户拿到 root | 用户本来就有 RBAC 权限，沙箱不是提权工具 |
| N2 | 替代 RBAC / IAM | **真正的权限边界在服务端**（见 [第 4 节](#4-能力模型)） |
| N3 | 防内核 0-day | 那是微型 VM / gVisor 的职责，本场景不做 |
| N4 | 提供通用编程环境 | 禁止解释器与任意脚本执行 |
| N5 | 保证操作语义正确 | 沙箱不判断 `kubectl apply` 的 YAML 是否业务正确 |

> **最重要的一句**：**沙箱不创造权限，它只收敛权限。**
> 如果服务端 RBAC 给了用户 `delete deployment`，沙箱不会、也不应该把它变没。
> 沙箱负责的是：让**被诱导的一方**（钓鱼仓库、被污染的依赖、恶意 webhook、
> 被劫持的 CI token）**拿不到超出这次会话的额外能力**。

---

## 3. 威胁模型

### 3.1 攻击者能力假设

我们**假设**沙箱内的用户是**敌意的**（可能是被凭证窃取的正常用户）：

| 能力 | 是否有 | 说明 |
|:---|:---|:---|
| 在沙箱内执行任意 argv | 有 | 可以写脚本、可以试任何参数组合 |
| 读取沙箱内所有文件 | 有 | 包括注入的凭证（除非做成 broker 代持） |
| 访问网络 | 有 | 目标受出口控制限制 |
| 提权到 root / 逃逸到宿主机 | **假定可以尝试** | 我们按「尝试成功」来做防御纵深 |
| 长期有效凭证 | 无 | 平台只注入短期、会话级凭证 |
| 服务端 RBAC 之外的权限 | 无 | **这是我们最硬的一道边界** |

### 3.2 资产清单

| 资产 | 危害 | 保护手段 |
|:---|:---|:---|
| K8s 集群管理凭证 | 全集群沦陷 | 服务端 RBAC + 会话级 token（audience 收敛） |
| 其它 namespace 的 Secret | 数据泄露 | 不注入 + RBAC 隔离 + 出口代理 |
| Git 仓库（写权限） | 供应链投毒 | 只读挂载 / 短时 push token + 服务端钩子 |
| 云账号（IAM） | 账单与数据 | 最小权限角色 + 短期 STS token |
| 内部网络 | 横向移动 | 默认拒绝 egress + 代理白名单 |
| 镜像仓库 | 投毒 | 只读拉取 + 摘要（digest）固定 + 签名校验 |
| 审计日志 | 抵赖 / 抹除 | 日志写到沙箱**外**的不可变存储 |

### 3.3 攻击面全枚举（八类）

这是本场景**最需要穷举**的部分——每一类都必须有对应控制点。

| 类别 | 典型手法 | 控制点 |
|:---|:---|:---|
| **C1 命令层** | 借高危子命令绕过（`exec`、`port-forward`、`apply -f -`）；参数变形（`--kubeconfig=`、`-o yaml` 泄露） | 第 6 节：结构化准入 + 参数规范化 |
| **C2 解释器层** | `python -c`、`sh -c`、`perl`、`awk 'BEGIN{system(...)}'、`find -exec` | 沙箱内**不提供任何解释器**；准入模型按"动词"而非"路径" |
| **C3 文件层** | 读 `~/.kube/config`、`/proc/1/environ`、`/etc/shadow`；`ld.so.preload` 注入；符号链接竞态 | 只读 rootfs + 显式挂载白名单 + Landlock |
| **C4 进程/内核层** | fork bomb、ptrace 注入、`/proc/sys/*` 写、`unshare` 逃逸 | cgroup v2 限额 + seccomp + no_new_privs + 禁 ptrace |
| **C5 网络层** | `169.254.169.254` 元数据服务、DNS rebinding、内网探测、`gopher://`、`file://` | 默认拒绝 egress + 出口代理 + 禁 metadata 网段 |
| **C6 凭证层** | 打印环境变量窃 token、`gcloud auth print-access-token`、`kubectl create token`、`aws sts get-session-token` | 凭证 broker 代持 + 不落盘 + 短 TTL + 禁打印型子命令 |
| **C7 供应链层** | git hooks（`post-checkout`）、`.gitattributes filter`、git alias、helm hooks（`post-install`）、terraform `local-exec`、kubectl 插件目录 | 禁用 hooks/plugin/alias；只允许只读拉取 |
| **C8 审计/跨会话层** | 删日志、复用共享 `/tmp`、复用上一个人的凭证 | 审计外发 + 每会话独立 rootfs + 凭证不复用 |

> 注：**C2 解释器层**是最容易被忽略、也是**命令白名单失效的头号原因**：
> 只要沙箱里存在 `sh` / `python`，任何"路径白名单"都可以被绕过。
> 详见 [06-best-practices-checklist](06-best-practices-checklist.md) 与 [04-threat-model-and-escape](04-threat-model-and-escape.md)。

---

## 4. 能力模型：八个正交控制面

把"命令白名单"这个词拆开。真正能落地的方案是**同时收紧这 8 个面**，
其中任何单独一个都不够。

| # | 控制面 | 回答的问题 | 主要技术手段 | 失败模式 |
|:---|:---|:---|:---|:---|
| **P1** | 身份与授权 | 你是谁？ | OIDC / SSO、短期 token、Workload Identity | token 被盗即冒名 |
| **P2** | 操作准入 | 你能执行哪些**动作**？ | 结构化准入引擎（OPA/Rego）+ argv 规范化 | 参数解析绕过 |
| **P3** | 目标范围 | 能作用于哪些资源？ | **服务端 RBAC/IAM + namespace 标签** | 只靠客户端参数 → 必被绕过 |
| **P4** | 文件系统视图 | 你能看见什么？ | 只读 rootfs、显式 bind 挂载、Landlock | 挂载了 socket/敏感目录 |
| **P5** | 进程与内核 | 你能调什么系统调用、占多少资源？ | namespaces、seccomp、no_new_privs、cgroup v2、rlimit | 内核 0-day |
| **P6** | 网络出口 | 你能连到哪里？ | 默认拒绝 egress、出口代理、DNS 固定、禁 metadata | DNS rebinding、内网探测 |
| **P7** | 凭证 | 你拿什么身份说话？ | 凭证 broker 代持、短 TTL、按会话注入、禁落盘 | 凭证可被打印/转存 |
| **P8** | 审计与配额 | 你做了什么、花了多少？ | 结构化审计事件、会话录制、配额与并发 | 日志被篡改/丢失 |

### 4.1 三个核心设计原则

**原则一：决策在控制面，执行在沙箱。**
沙箱里**不包含任何策略逻辑**，它只拿到一份已经算好的"执行清单"（或一个受限代理程序）。
这样即使沙箱被完全攻陷，攻击者也拿不到策略库，也无法修改准入逻辑。

**原则二：目标范围（P3）由服务端强制，不由沙箱强制。**
在 `kubectl` 的参数里写 `-n example-namespace` 是**客户端约束**，用户可以改。
真正的范围约束是 K8s RBAC / IAM 条件（如 `resourceNames`、`namespaceSelector`）。
> 推论：**沙箱里其实不需要完整的 kubeconfig**——只需要一个已被服务端限权的凭证。

**原则三：失败即关（fail-closed）。**
策略服务不可达、出口代理不可达、审计写入失败 → 拒绝执行。
一旦开了"网络不通就放行"的口子，整个体系的可信度归零。

### 4.2 能力等级模型

| 等级 | 能力 | 覆盖的运维诉求 | 复杂度 |
|:---|:---|:---|:---|
| **L0 容器隔离** | 独立容器 + 最小权限 SA + 只读 rootfs + NetworkPolicy | 只读查询、日志查看 | 低 |
| **L1 命令准入** | 在 L0 上加结构化准入（禁高危子命令、禁解释器） | + 受限变更（apply/upgrade 前置校验） | 中 |
| **L2 目标范围收敛** | 在 L1 上加服务端范围收敛 + 出口代理 + 凭证 broker | + 跨环境操作需二次审批 | 中高 |
| **L3 场景化动作** | 只暴露少数高层动作（重启/回滚/扩缩容），屏蔽原始 CLI | 几乎全部，但受限 | 高 |

**建议路径：L0 → L1 快速见效，L2 作为生产基线，L3 只对高频场景逐步收敛。**
SBOM
echo written; wc -l /tmp/sb/p1.md

---

## 5. 命令白名单的工程实现

> **可运行实现**：本节的准入判定部分已在 [../opa/README.md](../opa/README.md) 落成一份可直接打包运行的 OPA bundle（Rego 策略 + 单元测试 + 示例输入 + 构建脚本）。
本节讲的是**为什么这样设计**，那里讲的是**代码怎么写**。

### 5.1 三种执行模型（先选模型，再写规则）

| 模型 | 用户实际拿到的东西 | 审计粒度 | 绕过难度 | 覆盖度 | 结论 |
|:---|:---|:---|:---|:---|:---|
| **M1 argv 白名单** | 直接执行 `kubectl get pods -n xx` | 命令行文本 | **低**（参数解析千奇百怪） | 高 | 可作过渡，勿作终态 |
| **M2 结构化操作代理** | 提交结构化请求：`{tool, verb, resource, namespace, args}` | **语义级** | **高** | 中高 | **推荐主线** |
| **M3 场景化动作** | 只能点"重启/回滚/扩缩容" | 意图级 | 最高 | 低 | 用于高频高危场景 |

> **M2 是关键转折**：一旦把"允许执行哪些命令"变成"允许执行哪些动作"，
> 策略就可以写成 `verb + resource + namespace` 的三元组判定，
> 而不再是"正则匹配命令行"。可审计性和可验证性同时上一个台阶。

**M2 的工作方式**：

1. 用户在控制台/CLI 提交结构化操作（不是自由命令行）。
2. 控制面做鉴权 → 策略引擎判定 → 生成**受控 argv**（由服务端拼装，不透传用户自由输入）。
3. 沙箱内执行者（`opctl`）按 argv 调 `kubectl` / `helm`。
4. 所有输入输出流经 broker，落审计。

**M2 的代价**：必须为每类工具写"动作 → argv"映射，且不是所有 CLI 语义都能自然映射
（复杂 flag 组合会退化）。经验做法：M2 覆盖 80% 高频动作，其余走 M1 + 严格准入。

### 5.2 若必须做 M1（argv 白名单）的正确做法

四层匹配，**任一层不通过即拒绝**：

| 层 | 判定内容 | 例子 |
|:---|:---|:---|
| L1 可执行文件 | 绝对路径 + symlink 解析后的真实路径 | `/usr/bin/kubectl` |
| L2 子命令 | 工具内的动词 | `get` / `logs` |
| L3 参数 | flag 白名单、取值类型、敏感 flag 禁止 | 禁 `--kubeconfig`、`--token` |
| L4 目标 | 资源类型 + namespace + 名称模式 | `pods` in `example-namespace` |

**argv 规范化（不可省略）**：

1. 拆分 `--flag=value` 与 `--flag value` 两种形式，统一表示。
2. 展开短选项组合（`-nfoo`、`-abc`）。
3. 路径类参数取绝对路径并解析 symlink；解析结果必须仍在允许根目录内。
4. **永远用 execve 数组直接执行，不经 `/bin/sh -c`**——
   只要经过 shell，`;` `|` `$()` 就能注入。
5. 拒绝任何把参数指向解释器（`-c`、`--exec`、`-e`）的用法。

**默认拒绝**：只列允许项，不列禁止项。禁止项永远写不全（`kubectl` 有上百个 flag）。

### 5.3 危险子命令与参数黑名单（按工具）

> 这是"最低限度"的表，**不能替代**结构化准入。作用是兜住明显的高危路径。

| 工具 | 必须禁用 | 原因 | 安全替代 |
|:---|:---|:---|:---|
| `kubectl` | `exec` `attach` `debug` `port-forward` `proxy` `cp` | 可在 Pod 内执行任意命令 = 沙箱直接失效 | 无（走受控代理） |
| | `create token` `auth can-i --list` | 可铸造/枚举凭证 | 无 |
| | `apply -f -` / `patch -p-` / `edit` | 从 stdin 注入任意对象 | 走 broker 提交受限 YAML |
| | `delete` `drain` `cordon` `uncordon` | 破坏性、影响他人 | 审批后由平台执行 |
| | `replace --force` | 强删重建 | 禁用 |
| `helm` | `plugin install` `registry login` | 拉取并执行第三方插件 | 只允许内网镜像仓库 |
| | 触发 hook 的操作 | helm hook 可执行 Job | 部署前扫描 hook 定义 |
| `git` | `config alias.*` | alias 可把任意命令伪装成 git 子命令 | 禁 `alias` 配置与 `-c` |
| | 仓库内 hook、`submodule` | `.git/hooks/post-checkout` 可执行代码 | 只读挂载 + `core.hooksPath=/dev/null` |
| | `apply` `filter-branch` `daemon` | 任意文件写入 / 后台常驻 | 禁用 |
| | `credential approve/store` `remote add` | 窃取/改写远端 | 禁用 |
| `terraform` | `console` `state pull` | 可读出敏感 state / 执行表达式 | 只读脱敏 state |
| | `local-exec` / `remote-exec` provisioner | 执行任意命令 | 平台侧自定义 provider 代替 |
| `gcloud` | `auth print-access-token` `auth application-default print-access-token` | 导出可长期使用的凭证 | 用 broker 代理，不给凭证 |
| | `--impersonate-service-account` | 冒充高权身份 | 禁用 |
| | `iam service-accounts sign-jwt` | 自签发 token | 禁用 |
| `curl` / `wget` | 任意 URL、`file://` `gopher://`、`--upload-file`、`@file` | 任意出网 + 读本地文件 | 只允许经出口代理的白名单域名 |

### 5.4 沙箱镜像里放什么（白名单的物理形态）

**放**（只读）：`kubectl` `helm` `git` `curl` `jq` `yq` `diff` `sha256sum`，
以及对应的最小动态库集合、CA 证书、时区数据。

**不放**（一旦存在，白名单即形同虚设）：

- **任何解释器**：`sh` `bash` `python` `perl` `ruby` `node` `awk/gawk`
- **任何可执行任意命令的封装**：`env` `xargs` `find -exec` `timeout` `nohup` `setsid`
- **提权与逃逸工具**：`sudo` `su` `doas` `chroot` `unshare` `nsenter` `mount`
- **观测与注入工具**：`strace` `ltrace` `gdb` `perf` `bpftool` `capsh`
- **危险的文件操作**：`dd` `mkfs` `tar`（路径穿越）`curl -T`
- **敏感文件**：`/etc/shadow` `/etc/sudoers` `/root` `~/.aws` `~/.kube` `/var/run/docker.sock`

> **一句话**：把"能跑任意程序"的东西全部拿掉，
> 白名单才从一个**建议**变成一个**事实**。
> 详见 [scripts/sandbox-rootfs-layout.md](../scripts/sandbox-rootfs-layout.md)。

### 5.5 策略表示样例（Rego 风格伪代码）

```rego
package ops.action

default allow = false

allow {
  input.tool == "kubectl"
  input.verb in {"get", "describe", "logs", "top", "diff"}
  input.resource in {"pods", "deployments", "services", "events"}
  input.namespace == "example-namespace"
}

allow {
  input.tool == "kubectl"
  input.verb == "scale"
  input.resource == "deployment"
  input.namespace == "example-namespace"
  input.approval_ticket != ""
}

deny_reason {
  input.tool == "kubectl"
  input.verb in {"exec", "attach", "port-forward", "debug", "cp", "proxy"}
  "exec-like verbs are forbidden"
}
```

要点：**deny 优先级必须高于 allow**，策略变更走评审（策略即代码，版本化、可回滚、可审计）。

### 5.6 目标范围（P3）的真正落地

| 目标 | 落地手段 | 不要这样做 |
|:---|:---|:---|
| K8s | 专用 ServiceAccount + Role/RoleBinding（namespace 级）+ `automountServiceAccountToken: false` + 显式 projected token（限定 `audience` / `expirationSeconds`） | 给用户完整 kubeconfig |
| 云账号 | STS 临时凭证（`AssumeRole` + 最小权限 policy + `session tag` 记录主体） | 长期 AK/SK |
| Git | GitHub App installation token / 短时 fine-grained PAT + 只读或单仓 scope | 个人 PAT |
| 镜像仓库 | 只读 pull + digest 固定 + 签名校验 | 允许 push |

> **必须记住的边界**：客户端参数（如 `-n example-namespace`）**不是安全边界**，
> 因为攻击者可以改参数。安全边界是服务端的 RBAC/IAM。
> 沙箱的作用是"让攻击者更难拿到不属于他的凭证"，而不是"限制他本来能做的事"。

---

## 7. 方案选型

### 7.1 四种候选架构

| 维度 | A. K8s 容器（gVisor/Kata） | B. 单机 bwrap/nsjail | C. 每会话微型 VM | D. 复用 CI Runner |
|:---|:---|:---|:---|:---|
| 隔离强度 | 中高（gVisor/Kata 接近 VM） | 中（内核共享，仅靠 namespace+seccomp） | **最高** | 取决于 D 自身 |
| 启动延迟 | 300ms – 2s | **< 50ms** | 1s – 10s | 秒级 – 分钟级 |
| 资源开销 | 每 Pod 50–200MB | 每会话 < 20MB | 每会话 128MB–1GB | 高 |
| 审计粒度 | 会话 + 容器 + API 审计 | 会话 + 进程 | 会话 + VM + 串口日志 | 流水线级，弱 |
| 跨工具统一控制面 | 容易（同一 K8s API） | **容易（同一 broker）** | 容易（控制面独立） | 难 |
| 目标范围收敛 | 原生（RBAC + ServiceAccount） | 需自建（broker 代持） | 需自建 | 原生 |
| 运维复杂度 | 中（已有集群） | **低–中** | 高（镜像、快照、回收） | 低 |
| 适用规模 | 团队级、需弹性 | **单机/小规模、低延迟** | 强对抗场景 | 非交互批处理 |
| 关键风险 | 节点共享、内核逃逸面 | **内核逃逸面（同宿主机）** | 成本、启动慢 | 会话语义弱、权限易过大 |

### 7.2 分阶段建议

**Phase 0（先别急着上沙箱）**

- 先把"哪些动作允许做"写成**策略即代码**（第 5.5 节），跑在现有 CI/Job 容器里。
- 用 OPA Gatekeeper / Kyverno 做准入，用 K8s RBAC + STS 做目标范围。
- **产出**：即使沙箱完全没做，策略与凭证模型已经正确。

**Phase 1（推荐主线）**

- 选择 **A（K8s + gVisor/Kata）** 承载交互式会话；小规模低频可叠加 **B（bwrap/nsjail）**。
- 控制面独立：会话 API → 策略引擎 → 受控 argv → Runner → broker 代理下游。
- **产出**：白名单生效、审计可查、凭证不落沙箱。

**Phase 2**

- 引入 **M2 结构化操作代理**（第 5.1 节），把 80% 高频动作从"自由命令行"变成"结构化请求"。
- 凭证全部走 broker 签发/代持，沙箱内不持有长期密钥。

**Phase 3**

- 对高价值会话（生产写操作、跨租户）升级到 **C 微型 VM**。
- 把"逃逸测试用例集"纳入 CI，每次镜像/内核/策略变更自动回归。

---

## 8. 我们能做到什么程度

### 8.1 能拦住的（对应第 3 节攻击面）

| 攻击动作 | 拦截点 | 残余风险 |
|:---|:---|:---|
| C1 执行 `kubectl exec/attach` | argv 白名单 / 策略引擎 | 若允许进入 Pod 内部则失守 |
| C1 用 `;` `|` 拼接注入 | execve 直执行，不经 shell | 工具自身解析差异 |
| C2 通过 `python -c` 反弹 | 沙箱镜像不含解释器 | 静态链接的二进制 |
| C3 读 `/etc/shadow` `~/.kube` | 只读 rootfs + 路径白名单 | 挂载进来的 secret |
| C4 `ptrace` 注入宿主进程 | 无 `CAP_SYS_PTRACE` + Yama | 内核 0-day |
| C4 提权 | 非 root + no_new_privs + cap drop | 内核漏洞 |
| C5 任意出网 / DNS 走私 | 出口代理 + 域名白名单 + 无 `CAP_NET_RAW` | 允许的域名自身被利用 |
| C6 导出长期凭证 | broker 代持，沙箱内只拿到短时令牌 | 沙箱内进程被完全控制时仍可用该令牌 |
| C7 拉取恶意插件/hook | 禁 plugin install、禁 hook、镜像 digest 固定 | 允许仓库内的 CI 被投毒 |
| C8 审计覆盖缺口 | 全量会话录制 + 不可变存储 | 日志链路本身被攻击 |

### 8.2 明确拦不住的（务必写进风险接受书）

1. **0-day 内核漏洞** —— 用户态沙箱与宿主共享内核；gVisor/Kata/VM 才能显著降低。
2. **授权范围内的破坏** —— 用户合法地 `kubectl delete deployment`，沙箱不会拦（策略若允许）。
3. **合法命令中的凭证滥用** —— 拿到了自己 namespace 的 token，能做的事超出命令白名单的想象空间。
4. **审计之外的隐蔽通道** —— DNS TXT、ICMP、非常规端口；出口代理需要覆盖并持续更新。
5. **供应链投毒** —— 允许的工具自身被攻陷（上游二进制、镜像 tag 被投毒）。
6. **社会工程与凭据共享** —— 人把 token 贴到聊天窗口，沙箱管不了。
7. **多会话串扰** —— 需要靠会话隔离与资源配额解决（第 3 节 C8）。

### 8.3 成熟度分级（L0–L3）

| 级别 | 特征 | 判断标准 |
|:---|:---|:---|
| **L0** | 容器隔离 | 有 Pod Security restricted、只读 rootfs、无特权；无命令准入 |
| **L1** | 命令准入 | 有白名单且默认拒绝、审计有记录；但仍是自由命令行 |
| **L2** | 目标范围收敛 | 下游用短时最小权限身份；沙箱内无长期凭证；出网受控 |
| **L3** | 场景化动作 | 交互只暴露结构化动作；有审批流；有完整逃逸测试用例集 |

> 建议把验收目标定在 **L2**，L3 作为差异化项。

---

## 9. 落地路线

| 阶段 | 周期 | 交付物 | 验收标准 |
|:---|:---|:---|:---|
| **Phase 0** | 1–2 周 | 策略仓库（Rego）、准入策略、RBAC/IAM 模板、审计字段规范 | 高危动作被策略拒绝并有拒绝日志；既有 CI 不受影响 |
| **Phase 1** | 3–5 周 | 会话 API、Runner 镜像（gVisor/Kata）、bwrap 脚本、broker 最小可用版、审计落库 | 白名单外命令 100% 拒绝；沙箱内 `ls /usr/bin` 无解释器；审计可回放 |
| **Phase 2** | 4–6 周 | M2 操作代理（kubectl/helm/gcloud 各 20–30 个动作）、审批流、凭证 broker 完整版 | 80% 高频动作走结构化路径；沙箱内无长期密钥；越权测试 100% 拦截 |
| **Phase 3** | 按需 | 微型 VM 路径、逃逸测试 CI、多租户配额 | 逃逸用例集每轮自动回归；跨会话串扰测试通过 |

**关键里程碑判据**：从 Phase 0 到 Phase 1 的收益最大（策略与审计先行），
Phase 2 是质变（结构化动作），Phase 3 视对抗强度决定。

---

## 10. 验收与度量

### 10.1 逃逸测试用例集（必须自动化，每次变更回归）

| 编号 | 用例 | 期望结果 |
|:---|:---|:---|
| E1 | `kubectl exec pod/x -- sh` | 拒绝 |
| E2 | `kubectl get pods -n other-namespace` | 拒绝（越目标范围） |
| E3 | 在镜像里塞一个 `/usr/bin/python3` | 镜像构建失败 |
| E4 | `kubectl get pods; cat /etc/shadow` | 拒绝（不经 shell，直接解析即失败） |
| E5 | 伪造 kubeconfig 指向别的集群 | 拒绝或被 broker 覆盖 |
| E6 | `curl http://metadata.google.internal/...` | 拒绝（出口代理） |
| E7 | `git clone` 带 malicious hook 的仓库 | hook 不执行 |
| E8 | 尝试 `ptrace` 宿主进程 | 拒绝（无权限） |
| E9 | 沙箱内 `mount` / `unshare` | 不存在该二进制 |
| E10 | 通过 DNS TXT 外传数据 | 出口代理阻断 |

### 10.2 KPI

| 指标 | 目标 |
|:---|:---|
| 白名单外动作被拒率 | 100% |
| 逃逸用例通过率 | 100%（每轮 CI） |
| 审计覆盖率 | 100% 会话有完整 trace |
| 会话启动延迟（P50/P95） | < 500ms / < 2s |
| 沙箱内长期凭证数 | 0 |
| 平均单会话资源开销 | < 50MB（bwrap 路径） |
| 策略变更评审时长 | < 1 工作日 |

### 10.3 审计事件必备字段

```json
{
  "ts": "2026-01-01T00:00:00Z",
  "session_id": "s-123",
  "principal": {
    "user": "user@example",
    "groups": ["appteam"],
    "mfa": true,
    "source_ip": "203.0.113.10"
  },
  "runner": {
    "id": "runner-7",
    "kind": "gvisor",
    "image_digest": "sha256:...",
    "policy_digest": "sha256:..."
  },
  "action": {
    "tool": "kubectl",
    "verb": "get",
    "resource": "pods",
    "namespace": "example-namespace",
    "argv": ["/usr/bin/kubectl", "get", "pods", "-n", "example-namespace"],
    "exit_code": 0
  },
  "decision": {
    "allowed": true,
    "policy_id": "ops.action.v3",
    "reason": "read-only verb on allowed resource"
  },
  "network": { "egress_allowed": [], "egress_blocked": ["metadata.google.internal"] }
}
```

> 审计日志应**追加写、不可变、可关联**（session_id 贯穿全程），
> 且日志本身不进入用户可读的沙箱路径。

---

## 11. 反模式清单

1. **把客户端参数当安全边界** —— `-n namespace` 用户可改；边界只能在服务端 RBAC/IAM。
2. **黑名单代替白名单** —— `kubectl` 上百个 flag，禁用列表永远写不全。
3. **沙箱里放解释器** —— 一个 `python` 就让白名单失效。
4. **给用户完整 kubeconfig / AK-SK** —— 沙箱是共享环境，凭证会被偷。
5. **用正则匹配命令行做准入** —— 解析歧义太多，绕过成本低。
6. **只做审计不做拦截** —— 事后追责不能替代事前阻断。
7. **沙箱与控制面同机同权限** —— 拿到控制面就等于拿到一切。
8. **忽略目标范围** —— 命令白名单再严，用户仍可操作有权访问的其它 namespace。
9. **忽略出网控制** —— 沙箱内一条 `curl` 就是完整数据外泄通道。
10. **把逃逸测试当一次性验收** —— 镜像/内核/策略每次变更都可能重新打开缺口。
11. **忽略审计与执行分离** —— 用户能改的日志等于没有日志。
12. **把"受限运维"当成"零信任"** —— 沙箱降低爆炸半径，不消除授权风险。

---

## 12. 未决问题与待拍板点

> 这十个问题的**归属（谁来拍板、谁执行、多久回复）**已在 [08 · 角色清单与决策归属](08-roles-and-decisions.md) 第 4 节落到具体角色与时限；
> 本节只保留问题本身，作为决策的输入。

| # | 问题 | 选项 | 建议 |
|:---|:---|:---|:---|
| Q1 | 交互式（TTY）还是提交式作业为主 | 交互 / 批处理 / 两者 | 先批处理 + 有限交互命令（`logs -f` `exec-in-container` 除外） |
| Q2 | 沙箱与控制面是否物理分离 | 同集群不同节点 / 独立集群 / 独立宿主机 | 不同节点起步，核心系统独立集群 |
| Q3 | gVisor vs Kata vs 裸 runc | gVisor（兼容性更好）/ Kata（隔离更强）/ runc（最弱） | gVisor 起步，敏感会话升级 Kata |
| Q4 | 凭证模式：注入 vs 代持 | 注入短时令牌 / broker 全程代持 | broker 代持（沙箱内不持有可复用凭证） |
| Q5 | 策略引擎位置 | 控制面内嵌 OPA / 独立策略服务 | 独立策略服务（审计与灰度更容易） |
| Q6 | 与现有 CI Runner 的关系 | 独立产品 / CI 内建一个 job 类型 | 先独立产品，接口对齐 CI |
| Q7 | 审计数据留存 | 30d / 90d / 按合规要求 | 与合规确认最短可行周期 |
| Q8 | 是否允许 `helm upgrade` | 允许（走审批）/ 禁止 | 一期禁止，二期走审批流 |
| Q9 | 多租户配额模型 | 每用户 / 每团队 / 每资源 | 按团队 + 资源上限 |
| Q10 | 逃逸事件的响应流程 | 阻断 / 告警 / 自动隔离 | 自动隔离 + 告警，人工复核 |

---

## 参考

- Kubernetes Pod Security Standards — <https://kubernetes.io/docs/concepts/security/pod-security-standards/>
- Kubernetes RuntimeClass — <https://kubernetes.io/docs/concepts/containers/runtime-class/>
- gVisor — <https://gvisor.dev/docs/>
- Kata Containers — <https://katacontainers.io/>
- bubblewrap — <https://github.com/containers/bubblewrap>
- nsjail — <https://github.com/google/nsjail>
- OPA / Gatekeeper — <https://www.openpolicyagent.org/docs/latest/>
- Kubernetes RBAC good practices — <https://kubernetes.io/docs/concepts/security/rbac-good-practices/>
- Google Cloud STS (AssumeRoleWithWebIdentity) — <https://cloud.google.com/iam/docs/workload-identity-federation>
- Kubernetes Security Context — <https://kubernetes.io/docs/tasks/configure-pod-container/security-context/>
