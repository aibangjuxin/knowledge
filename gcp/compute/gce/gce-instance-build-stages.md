# GCE 实例构建三阶段模型 —— 第三方包引入时机的决策框架

> **本文档范围**：把一台 GCE 实例的完整生命周期拆成 **Stage One（镜像构建）/ Stage Two（装配与交付）/ Stage Three（首次启动与运行）** 三个阶段，
> 给出「一个第三方包（EDR、日志采集、监控 exporter、证书代理、运行时……）到底应该在哪个阶段引入」的判断标准与落地做法。
>
> **不包含**：单个包的安装参数细节（Falcon 的具体安装见 [crowdstrike-falcon-sensor-on-gce.md](../../../safe/docs/crowdstrike-falcon-sensor-on-gce.md)）、
> Terraform 模块细节、镜像仓库治理。

---

## TL;DR

| 你的关注点 | 结论 |
|---|---|
| 三阶段怎么分 | **Stage One = 产出镜像**（跑在构建机上）；**Stage Two = 产出契约**（instance template / MIG / IaC，不碰机器）；**Stage Three = 实例真正跑起来**（startup script / 首次引导） |
| 一句话原则 | **制品放 Stage One，绑定放 Stage Three** —— 「不可变的东西进镜像，需要实例身份/密钥/网络才能确定的东西在运行时注入」 |
| Stage Two 放什么 | 放**契约**：metadata key 命名、实例 SA、firewall / NAT / VPC-SC、Secret Manager 里的密钥、instance template、镜像 family 版本 |
| Stage Three 放什么 | 只放**引导逻辑**：读 metadata → 取密钥 → 调 vendor API 完成注册/激活 → 写状态。**必须幂等**（startup script 每次开机都跑） |
| CrowdStrike Falcon 怎么放 | **Stage One 装包（PREP_GOLDEN_IMAGE=true 清 AID）+ Stage Three 注册**。详见 §4 |
| 最容易踩的坑 | ① 把实例级密钥/身份（AID、instance ID、IP）烤进镜像 → 克隆出来的实例身份重复；② startup script 失败实例照样 RUNNING → 必须自曝状态；③ template 不可改 → 脚本要进镜像，template 只留一行 shim |
| 判断口诀 | 问自己三个问题：**这东西需要知道「我是谁」吗？需要知道「现在网络通不通」吗？能被两个实例共用吗？** |

---

## 1. 为什么需要阶段划分

### 1.1 现状痛点

GCE 上装一个第三方包，实际动作会散落在三个互不相干的地方：

| 现在常见做法 | 问题 |
|---|---|
| 构建镜像时装好 → 一切正常 | 但**注册/激活**忘了在运行时做 → 云端看不到这台机器 |
| 运行时 startup script 装 → 一切正常 | 但**每台机器开机都要联网下载**，慢、脆、且密钥要落到实例上 |
| 装在镜像里 + 在镜像里就注册完 | **AID / 主机身份被烤进镜像** → 克隆出来的 N 台机器在云端是同一台 |
| 一半装镜像、一半装运行时 | 没人说得清哪一步失败、失败了怎么办 |

根因是：**这些阶段有严格的先后依赖，但工程上没有统一的「阶段契约」**——不知道每个阶段应该交付什么、验收什么。

### 1.2 三阶段定义

```
                        ┌──────────────────────────────────────────────┐
   Stage 0（前置）      │ 网络出口 / VPC-SC perimeter / IAM / Secret     │  ← 必须先于 Stage 1 存在
   （平台级，不算三阶段）└──────────────────────────────────────────────┘
                                        │
        ┌───────────────────────────────┘
        ▼
  ┌─────────────────────────┐    产出：image family
  │ Stage One              │    跑在：构建机 / Cloud Build / Packer
  │ 镜像构建（Image Build）  │    特点：可重跑、产物不可变、离线可复现
  └─────────────────────────┘        │
                                       │ 引用
                                       ▼
  ┌─────────────────────────┐    产出：instance template / MIG / 契约
  │ Stage Two               │    跑在：Terraform / CI 流水线
  │ 装配与交付（Assembly）    │    特点：**不碰机器**，只定义「这台实例长什么样」
  └─────────────────────────┘        │
                                       │ 启动
                                       ▼
  ┌─────────────────────────┐    产出：运行中的实例 + 注册状态
  │ Stage Three             │    跑在：实例内（guest agent 触发）
  │ 首次启动与运行（Runtime） │    特点：每台实例都跑一次、**每次开机都会重跑**
  └─────────────────────────┘
```

| 维度 | Stage One | Stage Two | Stage Three |
|---|---|---|---|
| 执行位置 | 构建机 / CI | 控制面（IaC） | 实例内部 |
| 产物 | image family、snapshot | instance template、MIG、metadata key 契约 | 生效的服务、注册状态 |
| 典型动作 | 装包、烘焙配置、写 /opt/bootstrap/、构建镜像 | 定义 metadata、SA、scopes、tags、防火墙、发布模板 | 读 metadata、取密钥、注册、启动服务、健康上报 |
| 失败可见性 | 构建日志（**可见**） | plan 差异（**可见**） | serial console（**容易被忽略**）⚠️ |
| 可重入性 | 每次构建从干净镜像重跑 | terraform apply 幂等 | **必须幂等**（开机重跑、reset 重跑） |
| 能否离线 | ✅ 可以 | ✅ 可以 | ❌ 依赖网络 |
| 谁在改 | 平台 / 镜像 owner | 平台 / IaC owner | 运行时 owner |

### 1.3 Stage 0：必须先存在的前置

严格说这三件事不属于任何一个阶段，但它们是 Stage Three 的**硬依赖**——没做好，实例照样 RUNNING，agent 静默失联：

| 前置项 | 为什么必须提前 | 校验方式 |
|---|---|---|
| 出站放行（TCP 443 → vendor 域） | agent 首次注册必须能出网 | 在同 subnet 起一台临时实例 curl 验证 |
| Cloud NAT（私有子网） | 无外部 IP 的实例无法出网 | gcloud compute routers nats describe |
| VPC-SC perimeter egress 规则 | vendor 是外部服务，默认被 perimeter 拦住 | perimeter 规则 review |
| 实例 SA + IAM（secretAccessor） | Stage Three 取密钥靠它 | gcloud projects get-iam-policy |
| Secret Manager 里的 token | 同上 | gcloud secrets versions list |
| DNS 解析 | 域名放行的前提 | getent hosts <vendor-domain> |

---

## 2. 决策框架：什么时候放哪个阶段

### 2.1 六问决策表

依次问自己，命中哪条就归哪个阶段：

| # | 问题 | 若是「是」 | 若是「否」 |
|---|---|---|---|
| Q1 | 这东西需要知道**实例身份**吗？（instance id / 主机名 / IP / 唯一主机 ID） | **Stage Three** | 继续 Q2 |
| Q2 | 这东西需要**密钥 / 凭据**吗？（API key、token、license） | **Stage Three**（密钥来自 Secret Manager） | 继续 Q3 |
| Q3 | 这东西需要**外部网络**才能装好或激活吗？ | 装在 Stage Three，或**制品在 Stage One 下载好** | 继续 Q4 |
| Q4 | 这东西能被两台实例**完全共用**吗？（同一份二进制、同一份配置模板） | **Stage One** | 回到 Q1 重新判断 |
| Q5 | 它的**身份 / 注册状态**能被「预置后再清除」吗？（有官方 PREP_GOLDEN_IMAGE 之类的机制） | 制品 Stage One + **绑定 Stage Three** | 制品与绑定**都放 Stage Three** |
| Q6 | 它需要**随实例一起分发**（每台都有）还是**随模板分发**（组内一致）？ | Stage One（进镜像，每台都有） | Stage Two（进 template metadata，组内一致） |

> **Q5 是安全 / 合规类包（EDR、审计代理）的分水岭**：有官方「清除身份」机制的，制品可以进镜像；
> 没有的，就必须整包放 Stage Three。

### 2.2 二维矩阵：制品位置 × 绑定时机

绝大多数第三方包都是「一个制品 + 一次绑定」两件事，它们的阶段可以分开选：

|  | **绑定在 Stage Three**（推荐） | **绑定在 Stage One** |
|---|---|---|
| **制品在 Stage One**（推荐） | ✅ **黄金组合**：包 / 二进制 / 客户端进镜像，注册与配置在运行时。启动即可用、无需联网下载、实例上无长期凭据。例：Falcon Sensor、Ops Agent、Fluent Bit、exporter | ⚠️ 仅当有官方「清身份」机制时才可接受。例：PREP_GOLDEN_IMAGE=true。**必须确认清除生效**，否则资产视图错乱 |
| **制品在 Stage Three** | 🔸 次优：运行时下载安装。适合「包体巨大」「版本必须最新」「授权与下载强绑定」。代价：开机慢、依赖网络、密钥要落到实例 | ❌ **反模式**：镜像里没有包，构建时却把注册结果烤进去 → 克隆实例身份重复、资产视图错乱 |

### 2.3 决策树

```
                        需要引入一个第三方包
                              │
              ┌───────────────┴───────────────┐
        这东西需要知道                这东西与实例身份无关
        「我是谁」（唯一主机 ID、         （二进制、运行时版本、
         实例专属密钥、license）            配置模板）
              │                               │
              ▼                               ▼
        ┌─────────────┐              ┌─────────────┐
        │ 绑定 → S3   │              │ 制品 → S1   │
        └──────┬──────┘              └──────┬──────┘
               │                            │
     ┌─────────┴─────────┐          ┌───────┴────────┐
  有官方「清身份」机制？    没有        需要联网下载？      不需要
     │            │          │            │              │
     ▼            ▼          ▼            ▼              ▼
  制品→S1     制品→S3    制品→S3    制品→S1(预先下载)   制品→S1
  绑定→S3                  绑定→S3    绑定→S3           无绑定
```

### 2.4 按包类别的默认归属

| 包类别 | 制品 | 绑定 / 配置 | 例子 | 备注 |
|---|---|---|---|---|
| 安全 EDR / HIDS | Stage One | **Stage Three** | CrowdStrike Falcon、SentinelOne | 官方通常提供 PREP_GOLDEN_IMAGE 类清身份机制 |
| 漏洞扫描 / 合规基线 | Stage One | Stage Three | OSV-Scanner、Config Connector | 合规检查项要在 Stage Three 拉取云端策略 |
| 日志采集 | Stage One | Stage Three | Ops Agent、Fluent Bit | 配置（project id / sink）走 metadata |
| 指标采集 | Stage One | Stage Three | Prometheus exporter | endpoint 可用 metadata 注入 |
| 证书 / 密钥代理 | Stage One（客户端） | Stage Three（凭据） | cert-manager、gVisor | 私钥**绝不能**进镜像 |
| 补丁 / 配置管理代理 | Stage One | Stage Three（策略来自云端） | unattended-upgrades | |
| 语言运行时 / 依赖 | Stage One | — | JDK、Node、Python | 版本必须固定、可复现 |
| 应用制品 | Stage One 或 CI 产物 | Stage Three（配置） | 业务 jar / 二进制 | |
| 商业授权软件 | Stage One（包） | Stage Three（激活） | 数据库、商业中间件 | license 激活必须运行时做 |

### 2.5 反模式清单

| # | 反模式 | 为什么错 | 正确做法 |
|---|---|---|---|
| 1 | 把实例专属密钥烤进镜像 | 镜像可被任何人读；快照 / 导出后密钥泄漏 | 密钥放 Secret Manager，Stage Three 用实例 SA 取 |
| 2 | 在镜像里完成注册 / 激活但不清理身份 | N 台克隆实例在 vendor 侧是**同一台主机** | 用官方清身份机制，或把绑定放到 Stage Three |
| 3 | 把实例级值（IP / 主机名 / instance id）写进镜像 | 镜像不可复用，每台实例都得重建镜像 | 只在 Stage Three 通过 metadata 动态获取 |
| 4 | 把 bootstrap 脚本整段写在 instance template 的 metadata 里 | template **不可修改**，改一行就要发新 template + 滚动更新 | 脚本进镜像，template 只留一行 shim（§3.4） |
| 5 | Stage Three 脚本不做幂等 | startup script **每次开机都跑**，重复注册 / 重复安装会炸 | 幂等 + 状态检查（§4.4） |
| 6 | 以为 startup script 失败实例就会失败 | 实例照样 RUNNING，故障静默 | 自曝状态（§6.2） |
| 7 | Stage One 里安装包时不 pin 版本 | 镜像不可复现，回归难查 | 锁版本 + 记录 SBOM |
| 8 | 每个实例第一次开机都去公网下载大包 | 慢、脆、跨境链路抖动放大风险 | 下载放 CI，制品进镜像或 GCS |

---

## 3. 阶段契约（Stage Contract）

每个阶段都应该有**明确的输入、输出、验收标准**。没有契约，就会出现「东西装在不该装的地方」。

### 3.1 Stage One 契约

**可以放**：
- 操作系统与运行时（版本固定）
- 第三方包的**二进制 / 包文件**（含 GPG 公钥、校验和）
- 与实例无关的配置**模板**（config.yaml.tpl）
- /opt/bootstrap/ 下的引导脚本
- Guest Environment（自建镜像必须手动装，否则 metadata / startup script 全废）
- 硬化配置：sysctl、内核参数、SSH 策略、auditd 规则

**不能放**：
- 任何密钥 / token / password
- 实例级身份（AID、instance id、主机名、IP）
- 环境专属值（prod endpoint、project id）——除非它对所有实例一致且不是秘密
- 注册 / 激活的结果

**验收**：

```
# 1) 镜像里不该有密钥（构建产物里做一次全量扫描）
gcloud compute images describe myimg --format='value(labels)'

# 2) 构建机上验证包状态（Falcon 例子）
/opt/CrowdStrike/falconctl -g --version
/opt/CrowdStrike/falconctl -g --aid   # 期望：空（已清除）

# 3) 确认 guest environment 存在
systemctl is-active google-guest-agent

# 4) 确认 bootstrap 脚本在镜像里且语法正确
ls -l /opt/bootstrap/
bash -n /opt/bootstrap/bootstrap.sh
```

### 3.2 Stage Two 契约

Stage Two **不碰机器**，产出的是「这台实例长什么样」的契约：

| 契约项 | 说明 | 谁消费 |
|---|---|---|
| **metadata key 契约** | key 命名、单位、默认值、是否敏感。**先定稿再构建镜像**——镜像里的脚本要按这个契约写 | Stage One 的脚本 + Stage Three |
| 实例 SA + scopes | 决定 Stage Three 能取哪些密钥 | Stage Three |
| 网络契约 | subnet、NAT、firewall、tag、egress 白名单 | Stage Three / vendor agent |
| 镜像版本 | 用 --image-family 固定 family，不用 latest | Stage Three |
| instance template | 组合上述；**创建后不可修改** | MIG / 实例创建 |
| 密钥引用 | Secret Manager secret name（**只放名字，不放值**） | Stage Three |

**验收**：

```
gcloud compute instance-templates describe mytmpl \
  --format='yaml(metadata.items, serviceAccounts, tags, image)'
terraform plan   # 期望：No changes
```

> ⚠️ metadata key 契约必须**在 Stage One 之前**冻结。契约变更 = 镜像与模板双改 = 滚动更新。
> 建议把契约写成一份 YAML / JSON 放在 IaC 仓库里，两边都从它生成。

### 3.3 Stage Three 契约

Stage Three 只做四件事，顺序固定：

1. **读**——从 metadata 取非敏感参数
2. **取**——用实例 SA 从 Secret Manager 取密钥（内存里用完即弃）
3. **做**——完成注册 / 激活，写回本地配置，启动服务
4. **报**——把结果写到 guest-attributes / 监控指标（失败也要报）

**必须满足**：
- 幂等（重跑不产生副作用）
- 有超时（不能无限等 vendor API）
- 失败**可观测**（不能静默）
- 不写死实例专属值

### 3.4 bootstrap 脚本该放哪：镜像内 + template 一行 shim

这是最容易做错、也最值得单独拎出来的一条：

| 方案 | 改一行脚本要做什么 | 评价 |
|---|---|---|
| 脚本全写在 template metadata | **发新 template → 滚动更新 MIG → 全组重启** | ❌ 太贵 |
| **脚本进镜像，template 只留 shim** | **重建镜像 → 滚动更新 MIG**（脚本随镜像版本走） | ✅ **推荐** |

```
# template 里只有这一行（shim）
# --metadata-from-file=startup-script=./shim.sh
#!/bin/bash
exec /opt/bootstrap/bootstrap.sh
```

好处：
- 脚本与镜像**同版本**，不会出现「新模板跑旧脚本」
- 脚本有版本号，可回滚（回滚 = 回滚镜像 family）
- template 只承载契约，不承载逻辑
- 脚本可以留在 Git 仓库里做 code review

> ⚠️ 脚本放在镜像里意味着**它必须能访问外部资源**（Secret Manager、GCS、vendor API）。
> 若把脚本放 GCS 用 startup-script-url，则 GCS 桶要放行 + 实例要有取对象的权限，
> 换来的是「不改镜像也能改脚本」的灵活性——适合临时排障，不适合常态。

---

## 4. 实例项目：CrowdStrike Falcon Sensor

> 完整安装细节见 [crowdstrike-falcon-sensor-on-gce.md](../../../safe/docs/crowdstrike-falcon-sensor-on-gce.md)。
> 本节只回答**引入时机**。

### 4.1 结论

| 阶段 | 动作 |
|---|---|
| **Stage One** | 把 falcon-sensor 包（.deb / .rpm）**预置进镜像**；用 PREP_GOLDEN_IMAGE=true 安装并**清除 AID**；把 /opt/CrowdStrike/ 依赖（falconctl、空 falconstore）留在镜像里 |
| **Stage Two** | egress 放行 *.crowdstrike.com + DNS 53；建 Cloud NAT；Secret Manager 存 provisioning token；实例 SA + secretAccessor；template metadata 定义 falcon-cid / falcon-cloud / falcon-tags |
| **Stage Three** | bootstrap 脚本：读 metadata → 用实例 SA 取 token → falconctl -s -f 注册 → 轮询等待 AID → 写状态 |

**一句话**：**包在 Stage One，身份在 Stage Three。**

### 4.2 Stage One 具体做什么

```
# 构建机上（CI 里有 API 凭据，实例上没有）
export FALCON_CLIENT_ID='example-client-id'
export FALCON_CLIENT_SECRET='example-client-secret'
export FALCON_CID='example-cid'
export FALCON_BACKEND=bpf
export PREP_GOLDEN_IMAGE=true          # ★ 关键：装完清掉 AID
bash falcon-linux-install.sh

# 验证：AID 必须为空
/opt/CrowdStrike/falconctl -g --aid    # 期望无输出
/opt/CrowdStrike/falconctl -g --version
```

> ⚠️ **构建机自己也要能出网到 *.crowdstrike.com**——PREP_GOLDEN_IMAGE 模式下脚本会真的注册再清除，
> CI 环境（常在境内）访问 CrowdStrike 的延迟 / 丢包往往比生产实例更糟，需要提前评估。

> ⚠️ **RPM 系统**：把官方 GPG 公钥一并导入镜像（RPM 签名校验需要），
> 否则后续从镜像内重装 / 升级时会签名校验失败。

### 4.3 Stage Two 具体做什么

```
# 1) 出站放行（按域名，不要硬编码 IP）
#    TCP 443 -> *.crowdstrike.com ; UDP/TCP 53 -> DNS

# 2) 密钥入 Secret Manager
gcloud secrets create example-falcon-provisioning-token --replication-policy=automatic
printf '%s' 'example-provisioning-token-value' | \
  gcloud secrets versions add example-falcon-provisioning-token --data-file=-

# 3) 实例 SA 与权限
gcloud projects add-iam-policy-binding 'example-project' \
  --member='serviceAccount:falcon-agent@example-project.iam.gserviceaccount.com' \
  --role='roles/secretmanager.secretAccessor'

# 4) template：契约（非敏感参数走 metadata）
gcloud compute instance-templates create 'example-falcon-vm' \
  --image-family='example-golden' --image-project='example-project' \
  --machine-type='e2-standard-2' \
  --service-account='falcon-agent@example-project.iam.gserviceaccount.com' \
  --scopes='https://www.googleapis.com/auth/cloud-platform' \
  --metadata-from-file=startup-script=./shim.sh \
  --metadata=falcon-cid=example-cid,falcon-cloud=us-1,falcon-tags=gcp,gce \
  --tags='falcon-agent'
```

> **metadata 里只放 CID 这类非敏感标识**。本机任何进程都能读 metadata，
> 密钥绝不能明文放进去（详见 [instance-metadata-and-custom-attributes.md](instance-metadata-and-custom-attributes.md)）。

### 4.4 Stage Three 具体做什么

```
#!/bin/bash
# /opt/bootstrap/bootstrap.sh（随镜像版本走）
set -euo pipefail

MD=http://metadata.google.internal/computeMetadata/v1
mdata() { curl -fsS -H 'Metadata-Flavor: Google' "$MD/instance/attributes/$1"; }
set_status() {   # 状态自曝：成功失败都写
  curl -fsS -X PUT -H 'Metadata-Flavor: Google' \
    --data "$2" "$MD/instance/guest-attributes/bootstrap-status" || true
}

CID="$(mdata falcon-cid)"
CLOUD="$(mdata falcon-cloud || echo us-1)"
TAGS="$(mdata falcon-tags || echo gcp,gce)"

# 幂等：已注册就直接收工（startup script 每次开机都会跑）
if /opt/CrowdStrike/falconctl -g --aid 2>/dev/null | grep -q aid; then
  set_status ok; exit 0
fi

# 用实例 SA 取 token（凭据只在内存里）
ACCESS_TOKEN="$(curl -fsS -H 'Metadata-Flavor: Google' \
  "$MD/instance/service-accounts/default/token" | jq -r .access_token)"
TOKEN="$(curl -fsS -H "Authorization: Bearer $ACCESS_TOKEN" \
  "https://secretmanager.googleapis.com/v1/projects/example-project/secrets/example-falcon-provisioning-token/versions/latest:access" \
  | jq -r .payload.data | base64 -d)"

# 注册（包已在镜像里，这里只做绑定）
/opt/CrowdStrike/falconctl -s -f \
  --cid="$CID" --provisioning-token="$TOKEN" \
  --tags="$TAGS" --backend=bpf --cloud="$CLOUD"

systemctl restart falcon-sensor

# 等待 AID（注册是异步的！）
for i in $(seq 1 12); do
  if /opt/CrowdStrike/falconctl -g --aid 2>/dev/null | grep -q aid; then
    set_status ok; exit 0
  fi
  sleep 10
done
set_status failed
echo "ERROR: falcon-sensor installed but no AID after 120s" >&2
exit 1
```

> 注意：即使 falconctl -s -f 返回成功，AID 也可能要 1~2 分钟才出现（注册异步）。
> **不要**用「命令返回 0」当成功判据，要用 AID。

### 4.5 为什么不选另外两种方案

| 方案 | 问题 |
|---|---|
| **Stage One 完成注册，不清 AID** | 镜像里残留 AID → 从该镜像创建的每台实例在 CrowdStrike 侧**共享同一个主机 ID** → 资产视图、告警归集、资产数量全错 |
| **整包放 Stage Three（startup script 在线安装）** | ① 每台开机都要跨境下载，盲区从秒级变成分钟级；② 要么把 API Client Secret 放到实例上（不可接受），要么多绕一次 GCS；③ 依赖启动脚本网络可用性 |

### 4.6 盲区窗口对比

「盲区」= 实例已运行、但 agent 还没生效的这段时间：

| 方案 | 盲区 | 实例上有无长期凭据 | 资产视图正确 | 评价 |
|---|---|---|---|---|
| **S1 装包 + S3 注册**（推荐） | 开机→注册完成，约 **30–120s**；且本地采集能力从开机就有 | 无（token 从 Secret Manager 现取） | ✅ | **推荐** |
| 整包 S3 在线安装 | 下载+安装+注册，约 **数分钟**，跨境抖动时更久 | 视方案而定 | ✅ | 次优 |
| S1 装包 + S1 注册（清 AID） | 同推荐方案 | 无 | ✅ | 等价，但把注册放构建机会引入「构建机网络依赖」 |
| S1 装包 + S1 注册（不清 AID） | 同推荐方案 | 无 | ❌ **资产视图错乱** | 禁止 |

### 4.7 COS / 容器变体

COS 没有包管理器，**Stage One 走 cos-configure 把 rpm 预置进镜像层**，
Stage Three 仍然只做注册；或者走容器方案：

| 变体 | Stage One | Stage Three |
|---|---|---|
| COS 原生 | cos-configure 预置 rpm + 空 falconstore | 启动脚本注册 |
| 容器（systemd 拉容器） | 镜像推到自己的 Artifact Registry（保留 digest） | 拉镜像 + 起容器 + 注册；falconstore 必须挂持久卷 |

> 容器方案与 Uninstall and maintenance protection 策略不兼容，引入前需和 vendor 策略对齐。

### 4.8 存量实例纳管

新镜像只对**新建**实例生效。存量机器要单独排期：

1. 盘点存量实例（哪些模板、哪些 OS）
2. 给存量实例挂上同样的实例 SA / metadata 契约（注意：改 metadata **不会**自动重跑 startup script）
3. 用 gcloud compute instances reset 触发 Stage Three 重新引导（幂等，脚本会自己判断装没装）
4. 或者：统一走 MIG 滚动更新换新镜像（更干净，但有业务影响窗口）

---

## 5. 各阶段验证清单

| 阶段 | 验证动作 |
|---|---|
| Stage One | 镜像里无密钥；包版本符合预期；AID 已清空；guest agent 存活；bootstrap 脚本存在且 bash -n 通过 |
| Stage Two | terraform plan 无差异；template metadata 与契约文件一致；SA 权限可读；egress 规则存在 |
| Stage Three | falconctl -g --aid 非空；systemctl is-active falcon-sensor；guest-attributes/bootstrap-status = ok；serial console 无 ERROR |

---

## 6. 失败模式与可观测性

### 6.1 最危险的坑：startup script 失败 ≠ 实例失败

**实例状态会一直是 RUNNING**，因为 startup script 的退出码不影响实例生命周期。
表现：实例看起来完全正常，但 agent 根本没装上——**直到出事那天才发现**。

### 6.2 三种状态自曝手段

| 手段 | 做法 | 适合 |
|---|---|---|
| **guest-attributes**（推荐） | curl -X PUT --data "<status>" .../instance/guest-attributes/<key> | 外部可直接 gcloud compute instances describe 读到 |
| **Ops Agent 自定义指标** | 采集脚本写一个 metric 到 Cloud Monitoring | 接告警、接 SLO |
| **外部探针** | Cloud Monitoring 里对该实例组做合成探测 / uptime check | 面向 SLO 与值班 |

> 外部也能读 guest-attributes：
> gcloud compute instances describe VM --format='value(metadata.items.filter("key : guest-attributes/bootstrap-status").value)'

### 6.3 幂等与重跑

| 触发 | 行为 |
|---|---|
| 实例重启 | startup script **再次执行** → 脚本必须幂等 |
| gcloud compute instances reset | 重新引导，脚本再跑一次 |
| MIG 自动修复 / 滚动更新 | 新实例首次启动 |
| 手动排障 | 改 metadata 后**不会**自动重跑，需 reset |

### 6.4 版本与升级策略

| 组件 | 谁负责升级 |
|---|---|
| OS / 基础包 | 镜像重建（family 版本递进，如 example-golden-v3） |
| Falcon sensor 本体 | **Sensor Update Policy**（vendor 侧）接管，不用你发镜像 |
| bootstrap 脚本 | 随镜像版本走（§3.4） |
| metadata 契约 | template / all-instances config |

> instance template **创建后不可修改**。任何契约变更 → 新 template → MIG 滚动更新。
> 用 all-instances config 可以不改 template 就改 metadata / labels（仅这两个属性）。

---

## 7. 参考资料

- 自定义 metadata 与 startup script 机制：见 [instance-metadata-and-custom-attributes.md](instance-metadata-and-custom-attributes.md)
- GCP 网络出口与 NAT：见 [gcp-nat-route.md](gcp-nat-route.md)
- CrowdStrike Falcon Sensor 部署细节：见 [crowdstrike-falcon-sensor-on-gce.md](../../../safe/docs/crowdstrike-falcon-sensor-on-gce.md)
- 自定义镜像安装 Guest Environment：<https://docs.cloud.google.com/compute/docs/images/install-guest-environment>
- Startup script 元数据键：<https://docs.cloud.google.com/compute/docs/startup-script>
- 官方安装脚本：<https://github.com/CrowdStrike/falcon-scripts>

---

## 附录 A：决策速查卡（贴工单用）

```
引入一个第三方包时，问 6 个问题：

  Q1 需要知道「我是谁」（唯一主机 ID / 实例专属密钥 / license）吗？
       → 是：绑定放 Stage Three
  Q2 需要密钥 / token 吗？
       → 是：Stage Three，从 Secret Manager 取（用实例 SA），不放 metadata
  Q3 安装 / 激活本身需要外网吗？
       → 是：要么 Stage Three 装，要么在 CI 里预下载，制品进镜像
  Q4 能被两台实例完全共用吗？
       → 是：制品放 Stage One
  Q5 有官方「清身份」机制（如 PREP_GOLDEN_IMAGE）吗？
       → 是：制品 Stage One + 绑定 Stage Three
       → 否：制品与绑定都放 Stage Three
  Q6 每台实例都要有，还是组内一致即可？
       → 每台都要：Stage One（进镜像）
       → 组内一致：Stage Two（进 template metadata）

三个硬性红线：
  ✗ 实例专属密钥 / AID / instance id 绝不能进镜像
  ✗ startup script 必须幂等（每次开机都跑）
  ✗ startup script 失败实例仍是 RUNNING → 必须自曝状态
```
