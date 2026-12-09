# 没有 shell 怎么运维 —— distroless 镜像的运行期操作手册

> **一句话结论**：distroless 把「**进容器看一眼**」这件事彻底删掉了，
> 所以运维模型必须从「**进容器操作**」改成「**从外面观察 + 用专门的调试容器进去**」。
> 真正要提前设计好的只有三件事：**调试入口、探针、配置注入**——其余都是细节。

配套阅读：[02-internal-image-catalogue.md](02-internal-image-catalogue.md)（镜像怎么造的）·
[01-what-is-distroless.md](01-what-is-distroless.md)（代价清单）·
[../docker/docs/03-from-scratch-multi-stage-build.md](../docker/docs/03-from-scratch-multi-stage-build.md)（scratch 路线的同类问题）

---

## 1. 运维模型的转变

| | 传统镜像 | distroless 镜像 |
|---|---|---|
| 排障入口 | `kubectl exec -it pod -- bash` | **进不去**（没有 `/bin/sh`） |
| 临时诊断 | 在容器里跑命令 | **从外面跑**（另起一个容器挂进去 / ephemeral container） |
| 改配置 | 进容器改文件 | **改 ConfigMap → 重启 Pod**（配置不入镜像） |
| 打补丁 | 进容器 `apt upgrade` | **重新构建 + 重新部署**（唯一的路） |
| 读版本 | `cat /etc/os-release` | 读镜像 label / digest，或另起容器看 |
| 看进程 | `ps aux` | **另起调试容器**（共享 PID namespace） |

> **原则**：**不要把「排障需要」当成「把 shell 烤进生产镜像」的理由**。
> 生产镜像保持无 shell，排障靠**独立的调试容器**——这样既不扩大攻击面，又保留了排障能力。

---

## 2. 调试手段矩阵

| 手段 | 命令 | 适用 | 注意 |
|---|---|---|---|
| **A · ephemeral container**（首选） | `kubectl debug -it <pod> --image=busybox --target=<container>` | 临时进容器看一眼 | 不改变原容器；K8s 1.23+；需要 `ephemeralcontainers` 权限 |
| **B · 独立调试 Pod 挂载卷** | 建一个 Pod，`volumeMounts` 挂同一个 PVC | 需要看/改共享数据 | 只能看**卷里**的东西，看不到进程 |
| **C · 共享 PID namespace 的 sidecar** | sidecar 加 `shareProcessNamespace: true` | 需要 `ps` 看进程树 | 生产常驻 sidecar 会增加攻击面，慎用 |
| **D · `:debug` 变体镜像** | 用 `gcr.io/distroless/base-debian13:debug-nonroot` 起临时 Pod | 本地开发 / 非生产环境 | **不要**用它构建生产镜像 |
| **E · 宿主机 / 节点上排查** | `crictl inspect` · `crictl ps` | 容器起不来时 | 需要节点权限 |
| **F · 镜像侧静态分析** | `crane export` · `crane config` | 「镜像里到底有什么」 | **不需要跑起来**，最安全 |

### 2.1 常用命令集

```bash
# F · 静态分析（不需要 shell，最常用）
crane export <image>@sha256:... - | tar -t | head -60
crane config  <image>@sha256:... | jq '.config.Env, .config.User, .config.Entrypoint'
crane manifest <image>@sha256:... | jq '.layers[].digest'

# A · 进容器看一眼
kubectl debug -it <pod> --image=busybox:1.36 --target=<container> -- sh
# 进去后可以看挂载的卷、/proc 里能看到宿主命名空间（取决于 shareProcessNamespace）

# E · 容器起不来时
crictl ps -a
crictl inspect <container-id> | jq '.status, .state'
kubectl logs <pod> -c <container> --previous   # 看上一次崩溃的日志

# 看 CrashLoop 的真实退出码
kubectl get pod <pod> -o jsonpath='{.status.containerStatuses[*].lastState.terminated}'
```

> **小技巧**：`kubectl debug` 进去后，`/proc` 里能看到**目标容器的进程**
> （前提是 Pod 开了 `shareProcessNamespace`）。这是「看进程但不给生产镜像加 shell」的折中。

---

## 3. PID 1 与信号转发（最容易被忽略的一条）

K8s 停止容器时发的是 **`SIGTERM`**，然后 ``SIGKILL``。
容器里的 **PID 1 有特殊语义**：它**默认不会转发信号给子进程**，也**不会处理默认的信号动作**。

| 场景 | 后果 | 处理 |
|---|---|---|
| `ENTRYPOINT ["nginx"]` | nginx master 是 PID 1，**它自己会处理 SIGTERM**（优雅退出） | ✅ 一般没问题 |
| `ENTRYPOINT ["myapp"]` 且 myapp 不处理 SIGTERM | **直接被 SIGKILL**，数据没落盘 | 应用要自己处理信号 |
| `ENTRYPOINT ["/opt/wrapper"]`（wrapper 拉起 squid） | **wrapper 收不到 SIGTERM → squid 收不到 → 强制 kill** | wrapper 必须**转发信号**给子进程 |
| shell 形式 `ENTRYPOINT "/opt/wrapper.sh"` | 需要 `/bin/sh` → **distroless 里根本没有** | 必须用 vector 形式 + 静态编译的 wrapper |

### 3.1 wrapper 的正确形态

```go
// 静态编译的 wrapper：转发信号 + 等子进程 + 正确退出码
package main

import (
    "os"
    "os/exec"
    "os/signal"
    "syscall"
)

func main() {
    cmd := exec.Command("/usr/sbin/squid", "-N", "-f", "/etc/squid/squid.conf")
    cmd.Stdout, cmd.Stderr, cmd.Stdin = os.Stdout, os.Stderr, os.Stdin
    if err := cmd.Start(); err != nil {
        os.Exit(127)
    }

    sigs := make(chan os.Signal, 1)
    signal.Notify(sigs, syscall.SIGTERM, syscall.SIGINT)
    go func() {
        s := <-sigs
        _ = cmd.Process.Signal(s)   // ★ 转发给子进程
    }()

    if err := cmd.Wait(); err != nil {
        if ee, ok := err.(*exec.ExitError); ok {
            os.Exit(ee.ExitCode())
        }
        os.Exit(1)
    }
}
```

> **编译必须是静态的**（`CGO_ENABLED=0`），否则 wrapper 自己会因为缺 `.so` 起不来——
> 讽刺的是：wrapper 是为了解决「没有 shell」而存在的。

---

## 4. 探针怎么做（没有 wget / curl）

| 探针类型 | 在 distroless 里能不能用 | 替代方案 |
|---|---|---|
| `httpGet`（K8s 发起） | ✅ **可以**！ | —— |
| `httpGet` 配 `command: ["wget"]` | ❌ 没有 wget | 去掉 `command`，让 kubelet 自己发 HTTP 请求 |
| `exec: ["wget", ...]` | ❌ | 改成 `exec` 跑应用自带的检查命令，或改 `httpGet` |
| `tcpSocket` | ✅ | 最省事的通用方案 |
| `grpc` | ✅ | 服务支持 gRPC health 时最精确 |

> **最容易踩的坑**：很多模板写的是
> `httpGet: {path: /healthz, port: 8080, command: ["wget", "--spider", ...]}`——
> 这个 `command` 会让 kubelet **在容器里执行 wget**，而 distroless 里没有 wget → **探针永远失败 → Pod 永远不 Ready**。
> 正确做法：**删掉 `command` 字段**，让 kubelet 直接发 HTTP 请求。

```yaml
livenessProbe:
  httpGet:
    path: /healthz
    port: 8080
    scheme: HTTP
  initialDelaySeconds: 10
  periodSeconds: 10
readinessProbe:
  httpGet:
    path: /readyz
    port: 8080
  periodSeconds: 5
startupProbe:
  httpGet:
    path: /healthz
    port: 8080
  failureThreshold: 30
  periodSeconds: 2
```

> **对 nginx 这类反向代理**：nginx 自带 `/healthz` 需要额外配置（`location = /healthz { return 200 'ok'; }`），
> 要在**构建期**把这段写进配置模板，或用 ConfigMap 注入。

---

## 5. 配置注入

| 方式 | 适合 | 注意 |
|---|---|---|
| **ConfigMap 挂载** | nginx.conf / squid.conf 这类**文件型配置** | **推荐**；改配置只需重启 Pod，不用重建镜像 |
| **Secret 挂载** | 证书、密码 | 同上；注意 `subPath` 挂载不会自动更新 |
| **环境变量** | 少量开关 | nginx 不支持环境变量插值 → 需要模板化 |
| **配置模板 + 启动时渲染** | 需要按环境渲染 | 需要渲染器（envsubst 之类），**distroless 里没有** → 要么静态编译进镜像，要么在 init container 里渲染 |

> **一条原则**：**配置不进镜像**。
> 「改一行 upstream 配置就要走一次完整发布」是 distroless 最常见的隐性成本。
> 做法：镜像里放**模板**，ConfigMap 挂载**真配置**，两者结合。

---

## 6. nginx / squid 的具体运维要点

### 6.1 nginx

| 点 | 说明 |
|---|---|
| **配置校验** | 构建期跑 `nginx -t`（在 build stage 里做，因为 runtime 没有完整依赖）；或用 `:debug` 变体临时跑 |
| **PID 文件** | 默认写 `/var/run/nginx.pid`——distroless 里这个目录**可能不可写** → 配 `pid /tmp/nginx.pid;` |
| **缓存/临时目录** | `client_body_temp_path` / `proxy_temp_path` / `fastcgi_temp_path` 默认在 `/var/cache/nginx/*` → **要么挂 emptyDir，要么改到 `/tmp`** |
| **日志** | 默认写 `/var/log/nginx/*.log` → 改成 `/dev/stdout` + `/dev/stderr`（容器惯例） |
| **非 root** | `listen` 端口 < 1024 需要 `CAP_NET_BIND_SERVICE`；更简单是监听 8080 并由 Service 映射 |
| **健康检查** | 加 `location = /healthz { return 200 'ok'; }` |
| **优雅退出** | nginx master 会处理 SIGTERM，**但前提是它是 PID 1**（不要用 shell 包一层） |

### 6.2 squid

| 点 | 说明 |
|---|---|
| **缓存目录** | `cache_dir` 指向的目录**必须存在且属主正确**，否则启动即失败 → 用 `emptyDir` + `fsGroup` |
| **`ssl_crtd`** | 生成过程需要工具链 → **构建期生成好**，runtime 只带产物 |
| **日志** | `access_log stdio:; cache_log /dev/stderr;` |
| **健康检查** | squid 没有内置 HTTP 健康端点 → 用 `tcpSocket` 探 3128，或用 `exec` 跑 `squidclient`（需要在镜像里带上） |
| **PID 1** | squid **不处理 SIGTERM** → **必须用 wrapper**（§3） |
| **权限** | squid 默认以 uid 3128 运行；镜像里要么补 `/etc/passwd` 条目，要么统一用 65532 并改配置 |

---

## 7. 升级与回滚

| 维度 | 做法 |
|---|---|
| **引用方式** | 永远 `image: repo@sha256:...`；tag 只用于人读 |
| **升级** | 改资产定义 → 构建 → 扫描 → 晋级 → 更新 Deployment 的 digest → 滚动 |
| **回滚** | 把 digest 换回上一个。**因为是 digest，回滚是精确的**——这是用 digest 最大的好处 |
| **灰度** | 同一个 digest 先给 1 个 Deployment 用，观察后再推全量 |
| **多架构** | 同一个 image index 里含多架构；节点架构变了会拉到不同 manifest，但**同一个 index digest** |

> **用 tag 的风险**：`latest` 被重新指向后，「回滚到上一版」变成不确定的事——
> 你得先知道上一版的 digest 是什么。用 tag 就必须额外维护一份「版本 → digest」的映射表。
> **digest 让这个映射表自动存在。**

---

## 8. 坑与注意事项

| 坑 | 表现 | 解决 |
|---|---|---|
| **探针里写了 `command: ["wget"]`** | 探针永远失败 → Pod 永不 Ready | 删掉 `command`；或改 `tcpSocket` |
| **shell 形式的 `ENTRYPOINT`** | 退出码 127，无错误信息 | 一律 vector 形式 |
| **wrapper 不转发 SIGTERM** | Pod 被 SIGKILL，数据丢失 | wrapper 转发信号（§3.1） |
| **wrapper 动态链接** | wrapper 自己起不来 | `CGO_ENABLED=0` 静态编译 |
| **nginx/squid 要写 `/var/cache`** | 只读根文件系统 → 启动失败 | 挂 emptyDir 或改到 `/tmp` |
| **没有 `/etc/passwd` 条目** | `USER squid` 形式解析失败 | 用数字 UID，或在镜像里补 passwd 条目 |
| **Pod 一直 Pending** | 探针失败（不是拉取失败） | `kubectl describe` 看 Events 里的 probe 报错 |
| **CrashLoop 但日志为空** | 应用没写日志到 stdout/stderr | 日志统一输出到 stdout/stderr；用 `--previous` 看上次日志 |
| **以为改了配置要重建镜像** | 白白走一次发布流程 | 配置走 ConfigMap 挂载 |
| **镜像里没有 `date`/`ps`** | 排障时缺工具 | 用调试容器，不要往生产镜像里加 |

---

## 9. 速查卡

| 维度 | 事实 |
|---|---|
| 排障首选 | `kubectl debug`（ephemeral container）+ 独立调试镜像 |
| 镜像自省 | `crane export` / `crane config`（**不需要跑起来**） |
| 探针 | 用 `httpGet`（**删掉 `command`**）/ `tcpSocket` / `grpc`；**绝不用 wget/curl 的 exec 探针** |
| PID 1 | nginx 可直接当 PID 1；**squid 必须用 wrapper** |
| wrapper | **静态编译** + 转发 SIGTERM + 透传退出码 |
| 配置 | ConfigMap 挂载（模板在镜像、真配置在 ConfigMap） |
| 目录 | nginx 临时目录 → `/tmp` 或 emptyDir；日志 → `/dev/stdout` |
| 升级回滚 | **digest 引用** → 回滚精确、无需映射表 |
| 铁律 | **不要因为「排障方便」就把 shell 烤进生产镜像** |

---

## 延伸

- [../../develop/java/java-auth/gke-pod-cert-verify/references/01-shell-access-strategies.md](../../develop/java/java-auth/gke-pod-cert-verify/references/01-shell-access-strategies.md)（无 shell 时的访问策略）
- [../docker/docs/03-from-scratch-multi-stage-build.md](../docker/docs/03-from-scratch-multi-stage-build.md)（scratch 路线的同类硬约束）
- [../docker/docs/02-crane-cli.md](../docker/docs/02-crane-cli.md)（crane 静态分析镜像）
- [02-internal-image-catalogue.md](02-internal-image-catalogue.md)（nginx / squid 镜像怎么造）
