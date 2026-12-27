# CrowdStrike Falcon Sensor 在 GCE 上的部署 —— 启动脚本、Metadata 注入与 Egress 白名单

> **本文档范围**：在 GCP Compute Engine（GCE）实例上部署 CrowdStrike Falcon Linux Sensor（端点检测与响应 Agent）时，
> 需要关注的**网络出口、凭据注入、启动脚本、服务托管、镜像固化、验证排障**六件事。
>
> **不包含**：Falcon Console 侧的策略配置（Prevention Policy / Sensor Update Policy 的具体规则编写）、
> GKE DaemonSet 部署的完整 Helm 细节（仅给出与 GCE 的差异对比，见 §8）。
>
> **配套文档**：本文回答「**怎么装**」；「**在哪个阶段装**」（镜像构建 / 实例模板装配 / 首次启动）的通用判断框架见
> [gce-instance-build-stages.md](../../gcp/compute/gce/gce-instance-build-stages.md)——
> Falcon 的结论是「**包在 Stage One、注册在 Stage Three**」，摘要见本文 §2.1。

---

## TL;DR

| 你的关注点 | 结论 |
|---|---|
| Agent 是什么 | 一个常驻 systemd 服务 `falcon-sensor` + 控制工具 `/opt/CrowdStrike/falconctl` + 状态目录 `/opt/CrowdStrike/falconstore`；数据目录在 `/opt/CrowdStrike/` |
| 出站目的地 | **TCP 443 → `*.crowdstrike.com`**（API / Sensor 更新 / 容器镜像仓库）+ **DNS 53**。私有子网必须经 Cloud NAT 出网 |
| 允许列表怎么写 | 优先按**域名**放行（`*.crowdstrike.com`）；必须按 IP 放行时以 CrowdStrike 官方 `cloudips.crowdstrike.com` 公布的网段为准，不要抄博客里的旧 IP |
| 需要传哪些值 | **CID**（必填）+ **provisioning token**（安装令牌体系开启时必填）+ **API Client ID/Secret**（用脚本在线下载安装包时才需要） |
| 值怎么传进实例 | **不要**把 Client Secret 塞进 metadata（metadata 对本机任意进程可读）。推荐：实例 SA + Secret Manager，启动脚本运行时用 metadata token 取 |
| 启动脚本 | `startup-script` / `startup-script-url` metadata key，由 guest-agent 以 root 执行；实例模板里定义，per-instance metadata 只放差异化参数 |
| 服务怎么托管 | 安装脚本已经 `systemctl restart falcon-sensor`，无需自己写 unit；容器化部署才需要用官方 `falcon.service` |
| COS 能不能装 | **不能直接装原生包**（COS 根文件系统只读、无包管理器）。要么换 Debian/Ubuntu/RHEL 系镜像，要么走容器方案 |
| 大规模怎么做 | 优先「**CI 预下载安装包 → 存 GCS → 启动脚本从 GCS 拉取安装**」，避免 API 凭据落到实例上；或用 `PREP_GOLDEN_IMAGE` 做黄金镜像 |
| 最大的坑 | ① metadata 里放密钥等于把密钥发给本机所有进程；② 装完 sensor 是**异步注册**，立刻查 AID 会是空；③ DaemonSet/容器部署与 `Uninstall and maintenance protection` 策略冲突 |

---

## 1. 背景：Falcon Sensor 在主机上到底是什么

理解后面所有配置的前提，是先知道 Agent 往主机上放了什么。

| 组件 | 路径 / 单元 | 作用 |
|---|---|---|
| Sensor 服务 | `/opt/CrowdStrike/falcon-sensor`（systemd unit: `falcon-sensor`） | 常驻进程，做进程/文件/网络行为检测，通过 443 回传云端 |
| 控制工具 | `/opt/CrowdStrike/falconctl` | 注册、配置、查询状态（`--aid` / `--version`） |
| 状态目录 | `/opt/CrowdStrike/falconstore` | AID、配置、缓存；**容器化部署时需要挂载出来持久化** |
| 配置文件 | `/etc/falcon/config.yaml` | 云端下发的 Agent 配置（策略、代理、开关） |

### 1.1 两种后端：kernel module vs eBPF

| 后端 | 说明 | GCE 上的影响 |
|---|---|---|
| `kernel` | 传统内核模块 | 需要内核支持；容器里加载模块受宿主机限制 |
| `bpf`（eBPF） | 基于 eBPF | **推荐默认**；官方 Helm chart 与 systemd 容器方案都默认 `bpf`，内核不支持时才回落到 kernel |
| `auto` | 自动选择 | 安装脚本默认行为（`FALCON_BACKEND=auto`） |

> GCE 上一般不需要额外处理：GCE 的 Ubuntu 22.04/24.04、Debian 12、RHEL 9、Rocky 9 内核都满足 eBPF 要求。
> **但 Self-Hosted Defenders / 特殊内核（Firecracker、gVisor 等沙箱）不在支持范围内**。

### 1.2 官方支持的 OS

安装脚本（`falcon-linux-install.sh`）里的 OS 识别逻辑决定了能不能装：

| 家族 | GCE 常见镜像 | 支持 |
|---|---|---|
| Debian | `debian-12` / `debian-13` | ✅ |
| Ubuntu | `ubuntu-2204-lts` / `ubuntu-2404-lts` | ✅ |
| RHEL 系 | `rhel-9` / `rocky-linux-9` / `almalinux-3` / `centos-7` | ✅ |
| SLES | `sles-15` | ✅ |
| Amazon Linux | 非 GCE，忽略 | ✅ |
| **Container-Optimized OS (COS)** | `cos-stable` / `cos-latest` | ❌ **无包管理器、根文件系统只读** |

> ⚠️ COS 上想装 Agent，只能走两条路：
> 1. **用 `cos-configure` 构建自定义 COS 镜像**（把 sensor 的 rpm 与 falconstore 预置进镜像层）；
> 2. **走容器方案**（在 COS 上用 Docker/Podman + 官方 `falcon.service` 跑 sensor 容器，参考 §8）。

---

## 2. 部署形态选型

在 GCE 上有三条路，先选路线，再谈脚本。

| 形态 | 怎么做 | 优点 | 缺点 | 适用 |
|---|---|---|---|---|
| **A. 原生包 + startup-script** | 启动脚本里跑官方 `falcon-linux-install.sh` | 与官方支持路径一致；升级由 Sensor Update Policy 接管 | 需要给实例 API 凭据或预下载包 | 中小规模、需要完整 EDR 能力的通用实例 |
| **B. 自定义镜像 / 黄金镜像** | 镜像里预装 sensor（`PREP_GOLDEN_IMAGE=true` 去掉 AID），实例启动后重新注册 | 启动快、镜像可控、实例上无凭据 | 镜像构建与更新策略要自己维护 | **MIG / 弹性伸缩 / 频繁创建实例的推荐做法** |
| **C. 容器化（systemd 拉容器）** | 官方 `falcon.service` + `falcon.conf`，跑 falcon-sensor 容器镜像 | 与内核解耦、镜像可放 Artifact Registry | 需要 privileged / hostPID，配置更复杂 | COS 节点、GKE 节点、需要统一镜像治理的场景 |

> **多数 GCP 工程场景的答案**：通用 Debian/Ubuntu 实例走 **A**，弹性伸缩/MIG 走 **B**，COS 或 K8s 节点走 **C**。

### 2.1 引入时机：包在 Stage One，注册在 Stage Three

「选哪条路」之外还有第二个决定：**这个包在实例生命周期的哪个阶段引入**。
完整的判断框架（制品 vs 绑定、六问决策表、阶段契约、反模式）见
[gce-instance-build-stages.md](../../gcp/compute/gce/gce-instance-build-stages.md)，Falcon 的落位是：

| 阶段 | 做什么 |
|---|---|
| **Stage One（镜像构建）** | 预置 `falcon-sensor` 包（.deb/.rpm）；用 `PREP_GOLDEN_IMAGE=true` 安装并**清除 AID**；把 bootstrap 脚本放进 `/opt/bootstrap/` |
| **Stage Two（装配与交付）** | egress 放行 `*.crowdstrike.com` + DNS 53；Cloud NAT；Secret Manager 存 provisioning token；实例 SA + `secretAccessor`；template metadata 定义 `falcon-cid` / `falcon-cloud` / `falcon-tags` |
| **Stage Three（首次启动）** | bootstrap 脚本：读 metadata → 用实例 SA 取 token → `falconctl -s -f` 注册 → 轮询等待 AID → 写 guest-attributes 状态 |

**为什么不是「在镜像里就注册完」**：那会把 AID 烤进镜像，从该镜像创建的每台实例在 CrowdStrike 侧
**共享同一个主机 ID**，资产视图与告警归集全错。
**为什么不是「整包放 startup script」**：每台开机都要联网下载，盲区从秒级变成分钟级，
而且要么把 API Client Secret 落到实例上，要么多绕一次 GCS。

> ⚠️ 两个容易忽略的细节：
> ① `startup-script` **每次开机都会重跑** → Stage Three 的脚本必须幂等；
> ② startup script 失败**不影响实例状态**（仍是 `RUNNING`）→ 脚本必须自曝状态，否则故障静默。

---

## 3. 凭据体系：到底要传哪几个值

这是最容易搞混的一块。四类值的用途完全不同：

| 值 | 形态 | 作用 | 是否必须 |
|---|---|---|---|
| **CID**（Customer ID） | `xxxxxxx-1234` 形式 | 主机归属哪个租户 | **必填** |
| **provisioning token** | 安装令牌 | 允许该主机注册到 CID | 租户开启「安装令牌」策略时**必填** |
| **installation token** | 安装令牌 | 与上一条同体系（租户级） | 同上 |
| **API Client ID / Secret** | OAuth2 凭据 | 让脚本能调 CrowdStrike API 下载安装包、查安装令牌 | **仅当脚本在线下载安装包时需要** |
| **access token** | 短期 token | 手工指定时替代 Client ID/Secret | 一般不用 |

### 3.1 官方安装脚本的关键环境变量

`CrowdStrike/falcon-scripts` 里的 `bash/install/falcon-linux-install.sh`（本文写作时为 v1.14.1）是官方维护的安装入口：

```bash
# 认证（二选一）
export FALCON_CLIENT_ID='example-client-id'
export FALCON_CLIENT_SECRET='example-client-secret'
# 或
export FALCON_ACCESS_TOKEN='example-access-token'
export FALCON_CLOUD='us-1'          # 用 access token 时必填

# 目标与策略
export FALCON_CID='example-cid'
export FALCON_PROVISIONING_TOKEN='example-provisioning-token'
export FALCON_TAGS='gcp,gce,prod'
export FALCON_CLOUD='us-1'          # us-1 | us-2 | us-3 | eu-1 | us-gov-1 | us-gov-2
export FALCON_SENSOR_UPDATE_POLICY_NAME='example-policy'
export FALCON_BACKEND='bpf'         # auto | bpf | kernel
export FALCON_BILLING='default'     # default | metered

# 走代理时
export FALCON_APD='true'            # 是否启用代理
export FALCON_APH='proxy.example.internal'
export FALCON_APP='3128'

# 黄金镜像
export PREP_GOLDEN_IMAGE='true'     # 去掉 AID，留待实例启动后重新注册
```

### 3.2 区域与 API 端点

脚本里的区域 → API host 映射（**egress 白名单就按这个来**）：

| 区域 | API Host |
|---|---|
| `us-1` | `api.crowdstrike.com` |
| `us-2` | `api.us-2.crowdstrike.com` |
| `us-3` | `api.us-3.crowdstrike.com` |
| `eu-1` | `api.eu-1.crowdstrike.com` |
| `us-gov-1` | `api.laggar.gcw.crowdstrike.com` |
| `us-gov-2` | `api.us-gov-2.crowdstrike.mil` |

> 中国大陆场景注意：多数 CrowdStrike 区域（含 `us-1`）从大陆网络访问的**延迟与丢包不可控**，
> 建议评估 `eu-1`/就近区域 + 出口代理，或直接接受跨境链路抖动（见 §5.4）。

### 3.3 安装脚本内部实际访问的 API 路径

排查防火墙时按这些路径反推需要放行的域：

```
POST /oauth2/token                                  # 换 access token
GET  /sensors/combined/installers/v3                 # 查当前 OS/架构可用的安装包
GET  /sensors/entities/download-installer/v3?id=...  # 下载安装包
GET  /installation-tokens/entities/customer-settings/v1
GET  /installation-tokens/queries/tokens/v1
GET  /installation-tokens/entities/tokens/v1?ids=...
GET  /sensors/queries/installers/ccid/v1             # 反查 CID
GET  /policy/combined/sensor-update/v2               # 按更新策略取版本
```

### 3.4 注册用到的 falconctl 参数

```bash
# 注册 + 配置（安装脚本内部就是这一条）
/opt/CrowdStrike/falconctl -s -f \
  --cid='example-cid' \
  --provisioning-token='example-token' \
  --tags='gcp,gce' \
  --apd=true --aph='proxy.example.internal' --app=3128 \
  --backend=bpf \
  --cloud=us-1

# 查询
/opt/CrowdStrike/falconctl -g --version
/opt/CrowdStrike/falconctl -g --aid
```

---

## 4. GCP 侧准备：网络出口

### 4.1 必须放行的目标

| 用途 | 目标 | 协议/端口 | 必需性 |
|---|---|---|---|
| Sensor 心跳与数据回传 | `*.crowdstrike.com` | TCP 443 | **必须** |
| API / 安装包下载（在线安装时） | 上表中的 `api.*.crowdstrike.com` | TCP 443 | 在线安装必填 |
| Sensor 内容/版本更新 | `sensorupdates.crowdstrike.com` 等 | TCP 443 | 强烈建议 |
| 容器镜像拉取（容器方案） | `registry.crowdstrike.com` | TCP 443 | 容器方案必填 |
| DNS 解析 | Cloud DNS / 内部 DNS | UDP+TCP 53 | **必须** |

> **关于 IP 白名单**：CrowdStrike 的云 IP 段是动态扩缩的，官方公布入口是
> `https://cloudips.crowdstrike.com`（会返回 JSON 网段列表）。
> **不要把某次抓到的 IP 硬编码进防火墙规则**——网段变了就静默失联。
> 优先放行域名（用 Cloud NAT + 出口代理做域名过滤，或用 Cloud Firewall 的 FQDN 条件，
> 或在代理层做域名 ACL）。

### 4.2 私有子网实例必须配 Cloud NAT

GCE 私有子网（无外部 IP）的实例无法直接出网：

```bash
# 1) 已有 router 的场景：给 router 加 NAT
gcloud compute routers nats create falcon-nat \
  --router='example-router' \
  --region='example-region' \
  --auto-allocate-nat-external-ips \
  --nat-all-subnet-ip-ranges

# 2) 固定出口 IP（需要把 CrowdStrike 加入上游 IP 白名单时很有用）
gcloud compute routers nats create falcon-nat \
  --router='example-router' \
  --region='example-region' \
  --nat-external-ip-pool-name='example-nat-pool' \
  --source-subnet-ip-ranges-to-nat='example-subnet'

gcloud compute addresses create example-nat-pool \
  --region='example-region' --ip-version=IPv4
```

**防火墙出站规则**：默认 VPC 的 `allow-egress` 规则（0.0.0.0/0:0-65535）是允许的，
但如果你们做过出站收敛（只允许 Google API、拒绝其他），**必须补上 443 到 CrowdStrike**。

### 4.3 Private Google Access 与 VPC Service Controls

| 场景 | 注意事项 |
|---|---|
| VPC-SC（组织级数据边界） | CrowdStrike 是**外部服务**，不在 perimeter 内 → 必须在 perimeter 中为 `api.crowdstrike.com` 等配置 `restricted.googleapis.com` / egress 规则，否则 **sensor 静默失联** |
| Private Google Access | 只影响 Google API，**对 CrowdStrike 无效**；别误以为开了 PGA 就能访问 CrowdStrike |
| DNS 策略 | 若用了 Cloud DNS 的 forwarding 或 restrictive DNS policy，要确认 `*.crowdstrike.com` 能解析 |
| 组织出口代理 | 强制所有出网走代理时，除了 `FALCON_APD/APH/APP`，还要确认代理是否**支持 CONNECT 隧道 + TLS 透传**（不解密） |

### 4.4 走代理时怎么配

两种方式，二选一：

```bash
# 方式 1：安装脚本的环境变量（会写进 falconctl 配置）
export FALCON_APD='true'
export FALCON_APH='proxy.example.internal'
export FALCON_APP='3128'
```

```bash
# 方式 2：直接配置已安装的 sensor
/opt/CrowdStrike/falconctl -s -f --apd=true --aph='proxy.example.internal' --app=3128
systemctl restart falcon-sensor
```

> 代理是**显式开启**的（`apd=true`），不是自动探测。走代理的环境如果忘了配，
> 表现就是 sensor 进程活着但云端看不到主机。

---

## 5. 凭据注入：metadata 该怎么用

### 5.1 metadata 的能力与边界

GCE 实例自带 metadata server（`169.254.169.254` / `metadata.google.internal`），读取需要带 header：

```bash
curl -H 'Metadata-Flavor: Google' \
  http://metadata.google.internal/computeMetadata/v1/instance/attributes/falcon-cid
```

> ⚠️ **关键安全事实**：本机**任何**进程（不需要 root、不需要任何凭据）都能读到本实例的 metadata。
> 所以：
> - ❌ 不要把 `FALCON_CLIENT_SECRET`、`FALCON_ACCESS_TOKEN`、`FALCON_PROVISIONING_TOKEN` 明文放 metadata；
> - ✅ CID 可以放（它不是密钥，只是标识），且它常出现在日志/工单里也不构成泄露；
> - ✅ 真正的密钥走 **Secret Manager + 实例 Service Account**，启动脚本运行时取。

metadata 相关的完整机制（作用域、优先级、guest attributes、Pod 内可读范围）见
[instance-metadata-and-custom-attributes.md](../../gcp/compute/gce/instance-metadata-and-custom-attributes.md)。

### 5.2 三种注入方式对比

| 方式 | 密钥落点 | 优点 | 风险 |
|---|---|---|---|
| **① metadata 明文** | 实例 metadata | 极简 | 本机任意进程可读；`gcloud compute instances describe` 任何有 viewer 权限的人都能看到 |
| **② Secret Manager + 实例 SA**（推荐） | Secret Manager | 实例上无长期密钥；可轮换；可按项目隔离 | 需要给实例 SA 授 `roles/secretmanager.secretAccessor`；启动时多一次 API 调用 |
| **③ CI 预下载安装包 + 预置参数** | GCS 私有桶 / 镜像内 | 实例上只有 CID；免去在线下载 | 需要维护 GCS 桶与安装包版本 |

### 5.3 方案 ② 的最小实现

**Step 1 — 建 Secret、授权**

```bash
gcloud secrets create example-falcon-provisioning-token --replication-policy=automatic

gcloud projects add-iam-policy-binding 'example-project' \
  --member='serviceAccount:falcon-agent@example-project.iam.gserviceaccount.com' \
  --role='roles/secretmanager.secretAccessor'

# 写入 secret（注意 JSON 的换行转义）
printf '%s' 'example-provisioning-token-value' | \
  gcloud secrets versions add example-falcon-provisioning-token --data-file=-
```

**Step 2 — 实例挂 SA**

```bash
gcloud compute instance-templates create 'example-falcon-vm' \
  --image-family='ubuntu-2404-lts' --image-project='ubuntu-os-cloud' \
  --machine-type='e2-standard-2' \
  --service-account='falcon-agent@example-project.iam.gserviceaccount.com' \
  --scopes='https://www.googleapis.com/auth/cloud-platform' \
  --metadata-from-file=startup-script=falcon-startup.sh \
  --tags='falcon-agent'
```

**Step 3 — 启动脚本里取 secret**（用 metadata server 换 OAuth token，无需 gcloud SDK）

```bash
#!/bin/bash
set -euo pipefail

# ---- 1) 从 metadata 读非敏感参数 ----
MD=http://metadata.google.internal/computeMetadata/v1
mdata() { curl -fsS -H 'Metadata-Flavor: Google' "$MD/instance/attributes/$1"; }

FALCON_CID="$(mdata falcon-cid)"
FALCON_CLOUD="$(mdata falcon-cloud || echo us-1)"
FALCON_TAGS="$(mdata falcon-tags || echo gcp,gce)"

# ---- 2) 用实例 SA 从 Secret Manager 取 provisioning token ----
ACCESS_TOKEN="$(curl -fsS -H 'Metadata-Flavor: Google' \
  "$MD/instance/service-accounts/default/token" | jq -r .access_token)"

SECRET="$(curl -fsS -H "Authorization: Bearer $ACCESS_TOKEN" \
  "https://secretmanager.googleapis.com/v1/projects/example-project/secrets/example-falcon-provisioning-token/versions/latest:access" \
  | jq -r .payload.data | base64 -d)"

# ---- 3) 下载并安装官方安装脚本 ----
curl -fsSL -o /tmp/falcon-linux-install.sh \
  https://raw.githubusercontent.com/CrowdStrike/falcon-scripts/main/bash/install/falcon-linux-install.sh
chmod +x /tmp/falcon-linux-install.sh

# ---- 4) 安装 + 注册 ----
export FALCON_CID FALCON_CLOUD FALCON_TAGS
export FALCON_PROVISIONING_TOKEN="$SECRET"
export FALCON_BACKEND=bpf
bash /tmp/falcon-linux-install.sh

# ---- 5) 自检：拿不到 AID 说明没注册成功 ----
for i in $(seq 1 12); do
  AID="$(/opt/CrowdStrike/falconctl -g --aid 2>/dev/null | sed -n 's/.*aid="*\([0-9a-fA-F]\{8,\}\)"*.*/\1/p')"
  [ -n "$AID" ] && echo "Falcon sensor registered: AID=$AID" && exit 0
  sleep 10
done
echo "ERROR: Falcon sensor installed but no AID after 120s" >&2
exit 1
```

> ⚠️ **注意这一步的现实代价**：上面的脚本仍然需要 `FALCON_CLIENT_ID/SECRET` 才能在线下载安装包
> （第 4 步的脚本要调 API 拿安装包）。如果不想把 API 凭据放进实例，
> 请改用 **§6 的 GCS 预下载方案**——那才是实例上完全无凭据的做法。

### 5.4 用 metadata 传值的两个常见错误

1. **project 级 metadata 下发到全项目所有实例** —— 别在 project 级 metadata 里放任何东西。
2. **实例重启后修改 metadata 不会重跑 startup script** —— 需要 `gcloud compute instances reset` 或重建实例。

---

## 6. 方案：CI 预下载 + GCS 拉取（实例上零凭据）

这是 GCP 工程上最干净的一条路。

### 6.1 CI 侧（一次性，产出安装包 + 校验和）

```bash
# 用官方 API 下载当前 OS/架构的安装包（示例：Ubuntu 22.04 x86_64）
# 实际可用官方脚本的 FALCON_DOWNLOAD_ONLY=true 模式：
export FALCON_CLIENT_ID='example-client-id'
export FALCON_CLIENT_SECRET='example-client-secret'
export FALCON_DOWNLOAD_ONLY=true
export FALCON_DOWNLOAD_PATH='./dist'
bash falcon-linux-install.sh
# 产出 ./dist/falcon-sensor.deb 或 .rpm
sha256sum ./dist/falcon-sensor.deb > ./dist/falcon-sensor.deb.sha256

gcloud storage cp ./dist/falcon-sensor.deb 'gs://example-falcon-artifacts/'
gcloud storage cp ./dist/falcon-sensor.deb.sha256 'gs://example-falcon-artifacts/'
```

### 6.2 启动脚本侧

```bash
#!/bin/bash
set -euo pipefail

MD=http://metadata.google.internal/computeMetadata/v1
mdata() { curl -fsS -H 'Metadata-Flavor: Google' "$MD/instance/attributes/$1"; }

FALCON_CID="$(mdata falcon-cid)"
FALCON_TAGS="$(mdata falcon-tags || echo gcp,gce)"

ACCESS_TOKEN="$(curl -fsS -H 'Metadata-Flavor: Google' \
  "$MD/instance/service-accounts/default/token" | jq -r .access_token)"

# 从 GCS 私有桶取安装包（桶只授予该实例 SA 读权限）
curl -fsS -H "Authorization: Bearer $ACCESS_TOKEN" \
  "https://storage.googleapis.com/storage/v1/b/example-falcon-artifacts/o/falcon-sensor.deb?alt=media" \
  -o /tmp/falcon-sensor.deb

# 校验完整性
curl -fsS -H "Authorization: Bearer $ACCESS_TOKEN" \
  "https://storage.googleapis.com/storage/v1/b/example-falcon-artifacts/o/falcon-sensor.deb.sha256?alt=media" \
  -o /tmp/sha256
(cd /tmp && sha256sum -c sha256)

# 安装（Debian/Ubuntu）
export DEBIAN_FRONTEND=noninteractive
apt-get -qq update
apt-get -qq install -y /tmp/falcon-sensor.deb

# 注册（CID 从 metadata，token 从 Secret Manager）
SECRET="$(curl -fsS -H "Authorization: Bearer $ACCESS_TOKEN" \
  "https://secretmanager.googleapis.com/v1/projects/example-project/secrets/example-falcon-provisioning-token/versions/latest:access" \
  | jq -r .payload.data | base64 -d)"

/opt/CrowdStrike/falconctl -s -f \
  --cid="$FALCON_CID" \
  --provisioning-token="$SECRET" \
  --tags="$FALCON_TAGS" \
  --backend=bpf

systemctl restart falcon-sensor
```

> **RPM 系统的额外一步**：官方 RPM 用 CrowdStrike 的 GPG key 签名，验证需要先导入公钥。
> 官方安装脚本内嵌了公钥（`cs_falcon_gpg_import`），可以直接把那段 key 抽出来用 `rpm --import`。

---

## 7. 黄金镜像（Golden Image）方案

MIG / 弹性伸缩场景不要在每台实例启动时现装。做法是：构建镜像时装好 sensor，再用
`PREP_GOLDEN_IMAGE=true` 把 AID 抹掉，实例启动后重新注册。

```bash
# 构建阶段（在镜像制作机 / Packer 里）
export FALCON_CLIENT_ID='example-client-id'
export FALCON_CLIENT_SECRET='example-client-secret'
export FALCON_CID='example-cid'
export PREP_GOLDEN_IMAGE=true
bash falcon-linux-install.sh
# 脚本会：等 AID 出现 → falconctl -d -f --aid 清除 AID → 保留 provisioning token
```

**注意事项**：

| 点 | 说明 |
|---|---|
| AID 必须清 | 否则克隆出来的机器**共用同一个 AID**，云端会认为是同一台主机，资产视图全乱 |
| provisioning token 要保留 | 脚本用 `falconctl -s -f --provisioning-token=...` 把它写回配置 |
| 实例启动后自动注册 | 由 sensor 自身完成；启动脚本**不需要**再调 `falconctl` |
| 镜像更新 | Sensor Update Policy 负责 sensor 自身升级；镜像里的 systemd unit / 依赖包要你自己维护 |
| COS | 需要 `cos-configure` 把 rpm 装进镜像层，流程与普通镜像不同 |

---

## 8. 容器方案（GCE 容器化节点 / GKE 节点 / COS）

官方提供了把 sensor 当容器跑、由 systemd 托管的完整方案（`falcon-scripts/systemd/docker`）。

### 8.1 falcon.conf（放在 `/etc/systemd/system/falcon.conf`）

```bash
# 镜像建议放自己的 Artifact Registry（走镜像复制脚本保留 digest）
FALCON_CONTAINER_IMAGE=example-registry.example-project/falcon-node-sensor:7.40.0
FALCON_BACKEND=bpf
FALCON_CID=example-cid
FALCON_TAGS=gcp,gce,prod
```

### 8.2 falcon.service（放在 `/etc/systemd/system/falcon.service`）

```ini
[Unit]
Description=Docker falcon.service
After=docker.service
Requires=docker.service

[Service]
EnvironmentFile=/etc/systemd/system/falcon.conf
TimeoutStartSec=0
Restart=always
ExecStartPre=/usr/bin/docker run --rm \
        --privileged --pid=host --net=host --ipc=host \
        --entrypoint /opt/CrowdStrike/falcon-daemonset-init \
        ${FALCON_CONTAINER_IMAGE} -i
ExecStart=/usr/bin/docker run --rm --name falcon \
        --privileged --pid=host --net=host --ipc=host --userns=host \
        -e FALCONCTL_OPT_BACKEND=${FALCON_BACKEND} \
        -e FALCONCTL_OPT_CID=${FALCON_CID} \
        -e FALCONCTL_OPT_TAGS=${FALCON_TAGS} \
        -v /opt/CrowdStrike/falconstore:/opt/CrowdStrike/falconstore \
        ${FALCON_CONTAINER_IMAGE}
ExecStop=/usr/bin/docker stop falcon

[Install]
WantedBy=default.target
```

```bash
systemctl daemon-reload
systemctl enable --now falcon.service
```

> **关键点**：
> - 必须 `--privileged --pid=host --net=host`，否则 sensor 拿不到内核视角；
> - `/opt/CrowdStrike/falconstore` **必须挂载出来**，否则容器一重启 AID 就丢；
> - 官方镜像来自 `registry.crowdstrike.com`，需要 API 凭据拉取；可以用官方脚本
>   `falcon-container-sensor-pull.sh` 复制到自己的 Artifact Registry（**用 skopeo 保留 digest**）。

### 8.3 GKE 上的差异（顺带对照）

| 维度 | GCE | GKE |
|---|---|---|
| 部署形态 | systemd 服务 / 原生包 | DaemonSet（`falcon-helm` chart 的 `node.enabled`） |
| 权限 | root | 必须 privileged + namespace 放开 PSS（`pod-security.kubernetes.io/enforce=privileged`） |
| 密钥 | Secret Manager + 实例 SA | K8s Secret（键名固定为 `FALCONCTL_OPT_CID` / `FALCONCTL_OPT_PROVISIONING_TOKEN`） |
| GKE Autopilot | — | 额外需要 `AllowlistSynchronizer` + 固定的 secret 名 `falcon-node-sensor-secret`；镜像 digest 需在 allowlist 内 |
| 卸载保护策略 | 支持 | DaemonSet 部署**不支持** `Uninstall and maintenance protection`（7.34+ 直接忽略） |

---

## 9. 验证与排障

### 9.1 标准验证动作

```bash
# 1) 服务在跑？
systemctl status falcon-sensor
systemctl is-enabled falcon-sensor

# 2) 版本与 AID
/opt/CrowdStrike/falconctl -g --version
/opt/CrowdStrike/falconctl -g --aid

# 3) 配置回读（确认 CID / 代理 / backend）
/opt/CrowdStrike/falconctl -g --cid
/opt/CrowdStrike/falconctl -g --apd
cat /etc/falcon/config.yaml

# 4) 网络连通性（从实例内部）
curl -sS -o /dev/null -w '%{http_code}\n' https://api.crowdstrike.com/oauth2/token
getent hosts api.crowdstrike.com

# 5) 主机侧日志
journalctl -u falcon-sensor -n 100 --no-pager
```

### 9.2 常见故障对照表

| 现象 | 大概率原因 | 处理 |
|---|---|---|
| 安装脚本报 `No sensor found for OS: ...` | OS/架构/版本组合无对应安装包（如 COS、CentOS 8、Alpine） | 换发行版，或确认 Falcon Console 的支持矩阵 |
| `Access denied: ... allow sensor download` | API Client 缺 `Sensor Download [read]` scope | 给 API Client 补权限 |
| `Unable to obtain CrowdStrike Falcon OAuth Token` + 区域不对 | 凭据属于另一个区域 | 设置 `FALCON_CLOUD`；脚本会读 `x-cs-region` 头自动重试 |
| `Failed to connect to host (exit code 7)` / curl exit 28 | 出口被防火墙或 NAT 挡住 | 检查 Cloud NAT、防火墙出站规则、代理配置 |
| 安装成功但云端看不到主机 | 代理没开（`apd`）、或安装了但未注册（缺 token）、或 egress 被 VPC-SC 拦 | `falconctl -g --aid` 是否有值；查 `x-cs-region`/VPC-SC perimeter |
| AID 一直是空 | **注册是异步的**，或 `PREP_GOLDEN_IMAGE` 抹掉后没重新注册 | 等待 1~2 分钟；仍为空则手工执行 `falconctl -s -f --cid=...` |
| 多台机器 AID 相同 | 黄金镜像没清 AID | `falconctl -d -f --aid` 后重新注册 |
| 装完立刻被卸载 | 租户启用了 `Uninstall and maintenance protection` 且策略与自动化冲突 | 调整策略；容器/DaemonSet 部署该策略不生效 |

### 9.3 打开脱敏调试

官方脚本支持 `FALCON_DEBUG=1` / `--debug`，输出的是**白名单过滤后**的标记
（路径、HTTP 状态、curl 退出码、OS 识别结果等），不含凭据：

```bash
FALCON_DEBUG=1 bash falcon-linux-install.sh 2>&1 | tee /tmp/falcon-install.log
```

> ⚠️ **不要**用 `bash -x` 排障——脚本本身会禁用 shell tracing，因为 xtrace 会把
> Client Secret、provisioning token 打进日志。

---

## 10. 安全与合规检查清单

| # | 检查项 | 说明 |
|---|---|---|
| 1 | 实例上无长期 API 凭据 | 用 §6 方案（CI 预下载 + GCS），或 §7 黄金镜像 |
| 2 | metadata 不放密钥 | 本机任意进程可读；CID 可以，Secret 不行 |
| 3 | Secret Manager 最小权限 | 只给启动脚本用的那个 SA 授 `secretAccessor`，不要给 project 级 |
| 4 | 密钥可轮换 | 用 Secret version 机制，轮换不需重建实例（重启 sensor 生效） |
| 5 | Agent 自身有出网权限 | 明确记录哪些域名/端口必须放行，写进网络基线文档 |
| 6 | 代理配置显式化 | `apd=true` + `aph` + `app`，别依赖自动探测 |
| 7 | 与卸载保护策略对齐 | `Uninstall and maintenance protection` 与自动化重装/镜像更新流程会冲突 |
| 8 | 资产视图一致性 | 黄金镜像必须清 AID；MIG 滚动更新后云端主机数应同步 |
| 9 | 日志脱敏 | 脚本 debug 输出已脱敏；自研脚本不要 `set -x` 打印密钥 |
| 10 | 组织策略确认 | 第三方 EDR Agent 是否允许在生产实例上安装，需走安全评审（涉及 root + 内核可见性） |

---

## 11. 参考资料

**官方脚本与源码**

- 部署脚本总览：<https://developer.crowdstrike.com/falcon-sensor/scripts/overview/>
- Linux 安装脚本：<https://github.com/CrowdStrike/falcon-scripts/blob/main/bash/install/falcon-linux-install.sh>
- 容器镜像拉取/复制脚本：<https://github.com/CrowdStrike/falcon-scripts/tree/main/bash/containers/falcon-container-sensor-pull>
- systemd + Docker 方案：<https://github.com/CrowdStrike/falcon-scripts/tree/main/systemd/docker>
- Helm chart（K8s/GKE）：<https://github.com/CrowdStrike/falcon-helm>

**网络与端点**

- CrowdStrike 云 IP/域名公布：<https://cloudips.crowdstrike.com>

**GCP 侧相关**

- GCE 实例 metadata 机制：见 [instance-metadata-and-custom-attributes.md](../../gcp/compute/gce/instance-metadata-and-custom-attributes.md)
- 实例生命周期阶段与「包在哪个阶段引入」：见 [gce-instance-build-stages.md](../../gcp/compute/gce/gce-instance-build-stages.md)
- GCP 网络出口与路由：见 [gcp-nat-route.md](../../gcp/compute/gce/gcp-nat-route.md)

---

## 附录 A：最小可行检查表（贴到工单里用）

```bash
# —— 环境 ——
cat /etc/os-release | head -3
uname -r
uname -m

# —— 服务 ——
systemctl is-active falcon-sensor
/opt/CrowdStrike/falconctl -g --version
/opt/CrowdStrike/falconctl -g --aid

# —— 网络 ——
getent hosts api.crowdstrike.com
curl -sS -o /dev/null -w 'api=%{http_code}\n' https://api.crowdstrike.com/oauth2/token
curl -sS -o /dev/null -w 'registry=%{http_code}\n' https://registry.crowdstrike.com/v2/

# —— 配置 ——
/opt/CrowdStrike/falconctl -g --cid
/opt/CrowdStrike/falconctl -g --apd
```
