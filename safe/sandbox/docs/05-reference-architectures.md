# 05 · 参考架构

> 五种典型落地形态。核心差异只在**谁提供沙箱**、**沙箱里跑什么**、**凭证怎么给**。

## 0. 选型决策树

```
代码/命令来源可信吗？
├── 完全不可信（第三方 PR、外部贡献者、用户上传脚本）
│   └── 需要强隔离 → 微型 VM / gVisor / Kata（架构 E）
├── 半可信（内部用户跑自己的 kubectl/helm/terraform）
│   ├── 能否接受"限制网络出口 + 短期凭证"？
│   │   ├── 能 → 用户命名空间 + 只读 rootfs + seccomp（架构 A / B）
│   │   └── 不能 → 让沙箱完全无网，走服务端代理执行敏感操作（架构 A 代理模式）
└── 可信但需要边界（CI、测试环境、生产兜底）
    └── 轻量沙箱即可（bwrap/nsjail），重点在配额与审计（架构 C）
```

## 1. 架构 A · 内部 DevOps 沙箱服务（最贴近本文主线）

**目标**：用户只能执行 kubectl / helm / terraform / gcloud 的有限子集，
既跑不了别的程序，也碰不到别人的资源与凭证。

### 1.1 组件

```
        ┌──────────────┐
        │  用户 / IDE  │  只提交"结构化任务"，不是自由 shell
        └──────┬───────┘
               │ HTTPS + OIDC
        ┌──────▼───────────────┐
        │  沙箱控制面 (API)    │  认证 / 授权 / 任务队列 / 审计
        └──────┬───────────────┘
               │ 创建任务
        ┌──────▼───────────────┐        ┌─────────────────┐
        │  沙箱运行时          │◀──────▶│  出口代理        │
        │  bwrap / nsjail      │  允许 │  (只放行白名单    │
        │  + Landlock + seccomp│  的域名│   并注入短期凭证) │
        └──────┬───────────────┘        └─────────────────┘
               │ stdout/stderr
        ┌──────▼───────────────┐
        │  日志 / 审计存储      │
        └──────────────────────┘
```

### 1.2 关键设计决策

| 决策 | 选择 | 理由 |
|:---|:---|:---|
| 用户能否拿到交互 shell | **不能**，只能提交白名单任务 | 交互 shell = 任意命令执行，G0 闸门失效 |
| 命令如何传给沙箱 | 参数数组（argv），不经 shell | 避免注入与 glob/IFS 玩法 |
| 凭证 | 沙箱内**没有**凭证，敏感操作由出口代理代持 | 凭证泄漏是最大风险，沙箱拦不住 |
| 网络 | 沙箱**完全无网**（net ns），所有出网经代理 | 最强可控；代理可做审计与限速 |
| rootfs | 只读镜像（OCI/distro），工作目录 tmpfs | 每次任务干净、可复现 |
| 落地方式 | 每任务一个容器/沙箱（K8s Pod 或本地 bwrap） | 隔离与回收简单 |

### 1.3 任务 API 示例

```http
POST /v1/tasks
{
  "tool": "kubectl",
  "argv": ["get", "pods", "-n", "example-namespace"],
  "timeout": "60s",
  "network": "none",
  "mounts": [],
  "secrets": []
}
```

服务端校验：
1. `tool` 必须在白名单（kubectl/helm/terraform/gcloud/curl/git…）。
2. `argv[0]`（子命令）必须在该工具的白名单（见 03 文档的 `kubectl 动词矩阵`）。
3. 所有参数中出现的**路径**必须落在沙箱允许目录内，禁止 `..` 与绝对路径逃逸。
4. 超时、CPU/内存配额来自租户配额。
5. 全量记录 argv / stdout / 退出码到审计。

### 1.4 沙箱 rootfs 布局（只读）

```
/usr/bin/kubectl        # 只放白名单二进制
/usr/bin/helm
/usr/lib/...            # 对应共享库（只读）
/etc/ssl/certs         # 只放 CA 包
/work                   # tmpfs，工作目录
/tmp                    # tmpfs，helm/git cache
/proc /dev              # 最小化
```

> 关键：**不放解释器**。若必须支持组合命令，把组合逻辑放在服务端（多个 task），
> 或提供受限 shell 变体并明确它不是安全边界。

### 1.5 出口代理模式（更安全，适合长任务）

沙箱完全无网；需要出网的操作（如 `git pull`、`helm registry`、`gcloud` API）
由代理代做：

* 用户请求 → 代理校验（域名/路径/方法白名单）→ 代理出网 → 返回结果。
* 凭证只在代理侧，代理按租户注入短期 token。
* 代理写审计（谁、什么时候、哪个域名、哪个路径）。
* `git pull` 的实现：代理侧执行 fetch，再把结果以 tar 形式送到沙箱内的工作区。

## 2. 架构 B · Kubernetes 多租户沙箱 Pod

**目标**：每个租户/任务一个 Pod，命名空间级隔离 + 网络策略 + 准入约束。

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: task-sandbox
  labels:
    app.kubernetes.io/name: sandbox
spec:
  runtimeClassName: gvisor          # 强化内核隔离（可选，见下）
  automountServiceAccountToken: false   # 关键：默认挂 token
  hostNetwork: false
  hostPID: false
  hostIPC: false
  securityContext:
    runAsNonRoot: true
    runAsUser: 1000
    runAsGroup: 1000
    seccompProfile:
      type: RuntimeDefault          # 或 Localhost + 自定义 profile
    allowPrivilegeEscalation: false
    readOnlyRootFilesystem: true
    capabilities:
      drop: ["ALL"]
      add: []                       # 必要时仅加 CAP_NET_BIND_SERVICE
  volumes:
    - name: work
      emptyDir:
        sizeLimit: 1Gi              # 防止写满
    - name: tmp
      emptyDir:
        medium: Memory
        sizeLimit: 256Mi
  containers:
    - name: tool
      image: example-sandbox/kubectl-tools:1.0
      command: ["/usr/local/bin/entrypoint"]
      args: ["kubectl"]
      resources:
        limits:
          cpu: "1"
          memory: 1Gi
          ephemeral-storage: 2Gi
      securityContext:
        allowPrivilegeEscalation: false
        readOnlyRootFilesystem: true
        capabilities:
          drop: ["ALL"]
      volumeMounts:
        - { name: work, mountPath: /work }
        - { name: tmp,  mountPath: /tmp }
```

配套四件套：

| 层次 | 手段 | 目的 |
|:---|:---|:---|
| 集群 | Pod Security Admission（`restricted`） | 禁止特权容器、强制 drop ALL |
| 集群 | NetworkPolicy（默认 deny + egress 白名单） | 封 metadata、封内网横向 |
| 集群 | RBAC + `resourceNames` | 限定具体 clusterrole/deployment 名 |
| 命名空间 | ResourceQuota / LimitRange | 配额与默认限额 |
| 容器 | `userNamespacesEnabled: true`（v1.30+ 特性门控） | 免 root 也能建隔离环境 |

`resourceNames` 精确授权示例（只允许操作名为 example-app 的 Deployment）：

```yaml
rules:
  - apiGroups: ["apps"]
    resources: ["deployments"]
    resourceNames: ["example-app"]
    verbs: ["get", "list", "watch", "patch"]
```

> 提醒：`list`/`watch` 会看到整个集合，`resourceNames` 对 list 不生效；
> 若必须用 list，请在 API 侧再加一层"只返回自己命名空间"的代理。

## 3. 架构 C · CI / 测试隔离

* 每个流水线任务：独立容器或独立沙箱实例，跑完即销毁。
* 用 namespace 隔离 + 网络策略限制依赖下载源（只放行制品库）。
* 凭证在任务结束后立即吊销（短期 token / OIDC 换取）。
* 缓存目录不要跨租户共享（缓存投毒是常见逃逸路径）。
* 沙箱镜像用 digest 固定，不信任"latest"。

## 4. 架构 D · 策略执行点（沙箱与准入控制联动）

沙箱负责"运行时隔离"，准入控制负责"事前拒绝"：

```
用户提交 Helm release / K8s 变更
        │
        ▼
  准入控制 (OPA Gatekeeper / Kyverno / K8s ValidatingAdmissionPolicy)
        │  校验：镜像来源、resource 字段、命名空间、是否挂 hostPath
        ▼
  变更执行服务（沙箱）
        │  真正执行 kubectl apply / helm upgrade 的进程跑在沙箱内
        ▼
  集群
```

与本仓库 `docs/OPA-Gatekeeper/` 的策略配套：策略判定"该不该改"，
沙箱保证"改的时候只能碰到该碰的东西"。两者职责不要混淆。

## 5. 架构 E · 不可信代码执行（最高强度）

适用：OJ/CTF 判题、用户脚本、模型训练数据处理、多租户插件执行。

* 首选 **微型 VM**（Firecracker / Kata / Cloud Hypervisor）：VMX 边界强于容器。
* 次选 **gVisor**（用户态内核，syscall 面被拦截）：K8s 通过 runtimeClass 启用。
* 再选 **容器 + gVisor/Kata** 或 **强 seccomp + Landlock + 极小 rootfs**。
* 关键要求：
  * 完全无网（出网靠代理或完全禁止）。
  * 无任何凭证。
  * 短生命周期 + 严格 CPU/内存/进程数/时间配额。
  * 宿主机侧零信任：镜像最小化、无宿主 socket、无宿主路径挂载。
* 参考 Firecracker 的 jailer：把 jailer 进程与 guest 分离，guest 的文件视图由 jailer 决定。

## 6. 组件选型速查

| 组件 | 轻量 | 中等 | 强 |
|:---|:---|:---|:---|
| 文件系统视图 | chroot（**仅隔离用途**） | bwrap / nsjail + pivot_root | 微型 VM |
| 进程隔离 | 无 / 受限 shell | namespaces + user ns | VM / gVisor |
| 系统调用过滤 | 无 | seccomp-bpf | seccomp + Landlock + gVisor |
| 资源限制 | rlimit | rlimit + cgroup v2 | cgroup + 独立 VM |
| 网络隔离 | 无 | net ns + iptables | net ns + 代理 + 强制无网 |
| 凭证 | 短期文件 | 代理代持 | 完全不给 |

## 7. 落地建议

1. 先做**架构 A 的最小版本**：控制面 + bwrap 沙箱 + 完全无网 + 审计。
2. 把敏感操作（部署、鉴权、仓库访问）放到**代理侧**。
3. 需要提权或集群级操作时，再引入**架构 B**（K8s + PSS restricted + NetworkPolicy）。
4. 面对真正不可信的代码，直接上**架构 E**，不要在容器层面打补丁硬扛。
