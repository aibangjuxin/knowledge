# GCP 公网入口「临时下线」方案手册（GLB / Cloud Armor / MIG backend）

> 场景：GCP project 里对外暴露的 public ingress（Global / Classic external Application LB，
> 后端是一组 MIG + nginx）。需要在**不改域名、不改 IP 绑定**的前提下，
> **临时把用户流量挡在服务之外**，要求执行快、可回滚、影响面可控。

---

## 0. 一句话结论（先看这里）

| 优先级 | 方案 | 生效 | 用户看到 | 回滚 |
|:--|:--|:--|:--|:--|
| **首选** | **A. Cloud Armor 顶层规则 `deny-404` / `deny-403`** | 秒级（~1-2s） | 404 / 403 | 删掉那条规则 |
| 次选 | B. Cloud Armor 顶层规则 `redirect` 到维护页 | 秒级 | 302 -> 维护页 | 删掉那条规则 |
| 次选 | D. MIG 缩容到 0 | 30s-2min | 503 | `resize` 回原值 |
| 次选 | E. 防火墙 DENY LB 代理/健康检查网段 | 秒级 | 502/503 | 删防火墙规则 |
| 兜底 | F/G. 从 URL map 摘掉 host rule / 删 proxy | 秒级 | 404 / 连接失败 | 恢复配置（需备份） |
| 需友好页面 | H. nginx 层返回 503/404 维护页 | 分钟级（滚动更新） | 503 + 页面 | 再次滚动更新 |

**默认选 A**：Cloud Armor 规则是**加在已有策略里的一条规则**（不是新建策略、不换策略），
不触碰 DNS、IP、证书、URL map、后端实例，回滚就是删一条规则——这是**最快、最安全、最容易在半夜 3 点执行**的方案。

> 只有当「连 Cloud Armor 策略都不允许改」时，才退到 D / E / H。

---

## 1. 约束与前提

- ❌ 不能改 DNS A/CNAME 记录（域名 -> 静态 IP 的绑定保持不变）
- ❌ 不能换 forwarding rule 的静态 IP、不能动证书
- ✅ 可以改：LB 之上的**策略层**（Cloud Armor）、**后端层**（MIG / 防火墙 / nginx）
- ⚠️ 后端如果被多个域名 / 多个 backend service 复用，任何「后端层」方案都会**连带影响**其他域名
  -> 这也是把 A（Cloud Armor，backend service 粒度）排在第一位的原因

---

## 2. 流量路径：在哪一层动手

```
用户 --DNS--> 静态IP(forwarding rule) --> target HTTPS proxy
                                            |
                                            v
                                         URL map
                                            |
                                            v
                                     backend service  <-- Cloud Armor policy 1  ★最好切这里
                                            |
                    +-----------------------+-----------------------+
                    v                                               v
            MIG (nginx)  --firewall 2                      zonal NEG (GKE)
                    |
                    v
              实例内 nginx 3
```

| 层 | 能做的事 | 生效速度 | 影响面 |
|:--|:--|:--|:--|
| 1 Cloud Armor | 整条 backend service 的流量放行/拒绝/跳转 | **秒级** | 该 backend service |
| 2 防火墙 | 切断 LB -> 实例的流量（健康检查也断） | 秒级 | 该网络标签的所有实例 |
| 3 实例内 nginx | 返回自定义维护页 | 分钟级 | 该实例 |
| MIG 生命周期 | 实例数归零 -> 无健康后端 | 30s-2min | 该 MIG 承载的所有服务 |

---

## 3. 方案总览对比矩阵

| 维度 | A. Armor deny | B. Armor redirect | D. MIG -> 0 | E. 防火墙 DENY | F. URL map 摘规则 | G. 删 proxy | H. nginx 维护页 |
|:--|:--|:--|:--|:--|:--|:--|:--|
| 生效时间 | 秒级 | 秒级 | 30s-2min | 秒级 | 秒级 | 秒级 | 分钟级 |
| 改 DNS/IP | 否 | 否 | 否 | 否 | 否 | 否 | 否 |
| 改证书 | 否 | 否 | 否 | 否 | 否 | 删 proxy 会断证书 | 否 |
| 用户响应 | 404/403 | 302 | 503 | 502/503 | 404 | 超时/拒连 | 503+页面 |
| 影响其他域名 | 同 backend service 才影响 | 同左 | **会**（同 MIG） | **会**（同标签） | 仅该 host rule | **会**（同 proxy） | **会**（同 MIG） |
| 回滚难度 | ⭐ 删一条规则 | ⭐ 删一条规则 | ⭐ resize 回去 | ⭐ 删规则 | ⚠️ 需备份 YAML | ⚠️ 需重建 | ⚠️ 需再部署 |
| 可重复/可编程 | ✅ 适合做成一键脚本 | ✅ | ✅ | ✅ | ⚠️ | ❌ | ⚠️ |
| 需要控制面写权限 | armor.* | armor.* | instanceGroups.* | firewall.* | urlMaps.* | proxy.* | 实例/部署权限 |
| 适合「静默止血」 | ✅ | ✅ | ✅ | ✅ | ⚠️ | ❌ | ⚠️ |

---

## 4. 方案详解

### A. Cloud Armor：加一条「全量拒绝」规则 ★推荐

**原理**：Cloud Armor security policy 挂在 backend service 上，规则按 **priority 从小到大** 依次评估，
数字越小越先评估（**0 = 最高优先级**）。每个策略都自带一条**隐式的默认 allow 规则，
它的 priority 固定是 2147483647（最低优先级、最后评估）**——保留的是 2147483647，**不是 0**。
所以自定义规则的 priority 可以用 **0 ~ 2147483646**，我们新增一条 **priority 尽量小** 的规则，
用 `expression: "true"` 匹配所有请求，动作选 `deny-404` / `deny-403`，
请求在 **GFE/Envoy 边缘**就被拒，**根本不会回源到 MIG**——所以后端完全不受影响。

**前提**：backend service 已经挂了 Cloud Armor policy。

```bash
PROJECT=example-project
POLICY=example-armor-policy        # 已挂在 backend service 上的策略
BS=example-backend-service

# 0) 先备份策略（回滚/审计双保险）
gcloud compute security-policies export $POLICY \
  --file-name=/tmp/$POLICY.before-cutoff.yaml --format=yaml

# 1) 确认 backend service 确实挂了这个策略
gcloud compute backend-services describe $BS \
  --format="value(securityPolicy)"        # 期望输出 $POLICY

# 2) 看现有规则的 priority（要插在最前面，就选一个比它们都小的数字；最小可用 0）
gcloud compute security-policies describe $POLICY \
  --format="value(rules[].priority)"      # 期望输出如 10 100 1000（末尾还有 2147483647 的默认 allow 规则）

# 3) 加一条全量拒绝规则（dry-run 时先加 --preview；priority=0 也可以，是最高优先级）
gcloud compute security-policies rules create 1 \
  --security-policy=$POLICY \
  --action=deny-404 \
  --expression="true" \
  --description="EMERGENCY cutoff $(date -u +%FT%TZ) - remove after incident"

# 4) 验证
curl -sI https://app.example.com/ | head -1        # 期望 HTTP/1.1 404
gcloud compute security-policies describe $POLICY --format=json \
  | jq '.rules[] | {priority, action, expression}'

# 5) 回滚（就这一条）
gcloud compute security-policies rules delete 1 --security-policy=$POLICY
```

**要点 / 坑**

- **数字越小 = 优先级越高**（gcloud 原话："0 is the highest priority and 2147483647 is the lowest"）。
  **priority=0 可以正常设置**：它是自定义规则能用的**最高优先级**（最先评估）。
  官方取值范围是 **0 ~ 2147483646（含）**；被保留的是 **2147483647（INT-MAX）**——
  那条**隐式的默认 allow 规则**（match-all、永远最后评估）所在的位置，自定义规则不能占用。
  同一个 policy 内 **priority 必须唯一**（不能两条同 priority）。
  命中即拒绝，后续规则（allow / rate limit / throttle）不再参与。
  如果现有最小已经是 0，就只能**原地修改** priority=0 那条规则（先记下它的原始
  `expression` / `action`，恢复时改回去），或者把它删掉重建两条。
  > 本手册早期版本曾误写「priority 0 被默认 allow 规则占用、不能用」——**这是错的**：
  > 保留给默认规则的是 2147483647；0 合法，且是最高优先级。详见附录 D。
- 一个 backend service **只能挂一个** security policy。所以「新建一个策略再 attach」会
  **顶掉原有策略**（原策略里的规则会失效）——除非确实想整体换策略，否则**不要**这么做。
- `deny-404` vs `deny-403`：语义上「服务临时下线」用 404 更贴切（资源不存在），
  「安全事件封禁」用 403。两者都返回 Google 默认错误页，不是自定义页面。
- **preview 模式**：`--preview` 只会对带 `X-Cloud-Trace-Context` 头的探测流量生效，
  且有有效时间窗（以官方文档为准）。适合「先小范围验证再全量放开」，不适合当作长期方案。
- 生效是**边缘秒级**，但要确认流量确实从 GFE/Envoy 进（不要在 LB 前还有一层自建 LB/CDN）。
- Cloud Armor **只作用于 HTTP(S) LB**。如果公网入口是 TCP/SSL proxy 或 NLB，这套不适用。
- 权限：需要 `compute.securityPolicies.update`（写规则）与 `compute.backendServices.update`（挂载）。

**粒度提醒**：Cloud Armor 是 **backend service 粒度**。如果一个 backend service 后面挂着
多个域名共用的 MIG，那么一条 `true` 规则会把它们一起挡掉；需要「只挡一个域名」时，
要么拆 backend service，要么改用下面的 URL map 方案 F。

---

### B. Cloud Armor：跳转到维护页（用户友好）

**原理**：把动作从 `deny` 换成 `redirect`，302 到一个静态维护页
（Cloud Storage 静态网站 / 另一个 GLB / 内部 wiki 的公开页）。

```bash
gcloud compute security-policies rules create 1 \
  --security-policy=$POLICY \
  --action=redirect \
  --redirect-type=302 \
  --redirect-target=https://maintenance.example.com/ \
  --expression="true" \
  --description="EMERGENCY: redirect to maintenance page"
```

**注意**

- 维护页域名必须**自己也有证书/HTTPS**，否则浏览器会告警。
- 维护页放在 Cloud Storage 静态网站时，是 `storage.googleapis.com` 域名，
  302 过去会换域名，个别客户端（App 内 WebView、SSO 回跳）可能不跟。
- 优点：秒级 + 页面友好；缺点：多一个外部依赖，恢复时别忘了删规则。

---

### C. 解除 / 临时绕过 Cloud Armor（不是拦截，仅备用）

```bash
# 查看当前挂载
gcloud compute backend-services describe $BS --format="value(securityPolicy)"
# 摘掉策略（注意：这会**放行**而不是拦截，只在「Armor 误伤、需要临时绕过」时用）
gcloud compute backend-services update $BS --no-security-policy
# 恢复
gcloud compute backend-services update $BS --security-policy=$POLICY
```

⚠️ 摘策略会让该 backend service 上**所有** Armor 规则（WAF、限流、IP 白名单）同时失效，
生产环境极其危险，仅在明确知道后果时使用。

---

### D. MIG 缩容到 0（后端层，30s-2min）

**原理**：实例数归零 -> 健康检查全部失败 -> backend service 无健康后端 ->
GLB 返回 **503 (no healthy upstream)**。

```bash
MIG=example-web-mig
REGION=example-region

# 0) 先停掉 autoscaler，否则它会把实例重新拉起来
gcloud compute instance-groups managed stop-autoscaling $MIG --region=$REGION
#   或者保留配置但置为 off / 缩小上下限：
gcloud compute instance-groups managed update-autoscaling $MIG --region=$REGION \
  --min-num-replicas=0 --max-num-replicas=0

# 1) 记录原值（回滚要用）
ORIG=$(gcloud compute instance-groups managed describe $MIG --region=$REGION \
        --format="value(targetSize)")

# 2) 缩容到 0
gcloud compute instance-groups managed resize $MIG --size=0 --region=$REGION

# 3) 回滚
gcloud compute instance-groups managed resize $MIG --size=$ORIG --region=$REGION
gcloud compute instance-groups managed set-autoscaling $MIG --region=$REGION ...   # 恢复 autoscaler
```

**坑**

- **autoscaler 必须先处理**，否则「缩容到 0」会被立刻拉回 N 台。
- **regional MIG** 要用 `--region`；zonal 用 `--zone`。
- 该 MIG **承载的其他服务会一起挂**（共用 backend service / 共用端口）。
- 实例被删除后再拉起，是**新实例**（新 IP），不是原来的机器；对有状态服务要注意。
- 成本上反而更低（没实例了），但注意 MIG 模板、日志、快照的保留策略。

---

### E. 防火墙 DENY（切断 LB -> 实例）

**原理**：在实例的 VPC 防火墙里加一条**高优先级 DENY**，
拒绝来自 GFE/Envoy 代理网段和健康检查网段的流量 -> 健康检查失败 -> 后端全 unhealthy -> 503。
好处是**顺带挡住任何直连实例的外部流量**（如果后端没做限制，这本身是个安全收敛）。

```bash
gcloud compute firewall-rules create tmp-emergency-block-lb \
  --network=example-vpc \
  --direction=INGRESS --action=DENY \
  --rules=tcp:80,tcp:443 \
  --source-ranges=35.191.0.0/16,130.211.0.0/22 \
  --target-tags=example-web \
  --priority=500 \
  --description="EMERGENCY cutoff - remove after incident"

# 回滚
gcloud compute firewall-rules delete tmp-emergency-block-lb
```

**要点**

- 防火墙 **priority 数字越小优先级越高**；默认 allow 规则是 1000，兜底 deny 是 65534，
  所以要用 < 1000 的值（如 500）。
- `35.191.0.0/16`（GFE/Envoy 代理）与 `130.211.0.0/22`（健康检查）必须**同时**挡：
  只挡代理不改健康检查的话，实例还是「健康」的，流量会被 LB 拒成 502/504，行为不确定。
- 会影响**同一网络标签**的所有实例 -> 影响面比 A 大。
- 也别忘了：原 allow 规则**不要删**，用新增 DENY 的方式，回滚更干净。

---

### F. 从 URL map 摘掉 host rule（改路由，不改 IP）

**原理**：把该域名的 host rule 路径改成不匹配（如 `/__maintenance__/*`），
真实路径就落到 default service / defaultUrlRedirect -> 通常返回 404，
也可以把 default 指向维护页。

```bash
gcloud compute url-maps export $URLMAP --file-name=/tmp/urlmap.before.yaml --format=yaml
# 编辑 /tmp/urlmap.before.yaml：
#   hostRules[].pathMatcher.paths: 改成 "/__maintenance__/*"
#   （或直接把 defaultUrlRedirect 指向维护页）
gcloud compute url-maps import $URLMAP --file-name=/tmp/urlmap.before.yaml --global

# 回滚：import 回改动前那份
gcloud compute url-maps import $URLMAP --file-name=/tmp/urlmap.before-cutoff.yaml --global
```

**要点**

- `gcloud` **没有 `url-maps update` 子命令**（只有 create/delete/describe/export/import/
  add-host-rule/add-path-matcher/...），所以改 host rule 走 **export -> 编辑 -> import**。
  （也有 `gcloud compute url-maps add-host-rule` 这类增量命令，但删改仍以 export/import 最稳。）
- 一定先 export 备份，回滚用同一份 YAML import 回去。
- 粒度是 host rule -> 可以做到「只挡一个域名」，比 A 更细，但操作更重、容易手滑。

---

### G. 删除 target HTTPS proxy / forwarding rule（最后手段）

```bash
gcloud compute target-https-proxies delete $PROXY
gcloud compute forwarding-rules delete $FR --global
```

**为什么放到最后**：DNS 还指着那个 IP，但 IP 已不再服务 -> 用户看到的是
**连接超时 / TLS 握手失败**，而不是明确的 4xx/5xx，排查体验很差；
而且**同一 proxy 上的所有域名一起挂**，重建还需要原证书与完整配置。

只在「必须让 IP 完全不可达」（例如发现该 IP 已被恶意滥用）时使用。

---

### H. nginx 层返回维护页（最可控，但最慢）

适合需要**友好页面**（说明预计恢复时间、给出客服入口）的正式下线。

**做法 1（推荐，可开关）：用 metadata 开关控制 nginx 行为**

在实例模板的 startup-script 里判断开关，开关打开就加载维护配置：

```bash
#! /bin/bash
# startup-script: 读取实例 metadata 决定是否进入维护模式
MAINT=$(curl -s -H "Metadata-Flavor: Google" \
        http://metadata.google.internal/computeMetadata/v1/instance/attributes/maintenance-mode || true)
if [ "$MAINT" = "on" ]; then
  cat > /etc/nginx/conf.d/maintenance.conf <<'EOF'
server {
  listen 80 default_server;
  listen 443 ssl default_server;
  server_name _;
  root /var/www/maintenance;
  location = /maintenance.html { root /var/www/maintenance; }
  location / { return 503 /maintenance.html; }   # 503 + 页面
  error_page 503 /maintenance.html;
}
EOF
  nginx -t && systemctl reload nginx
fi
EOF
```

切换开关（MIG 滚动更新，一次全量生效需几分钟）：

```bash
gcloud compute instance-groups managed set-instance-template $MIG \
  --template=$TEMPLATE --region=$REGION
gcloud compute instance-groups managed update-instances $MIG \
  --region=$REGION --minimal-action=refresh
```

**做法 2（最快，需实例访问权限）**：nginx 配置里 `include /etc/nginx/maintenance.conf;`，
值班同学直接写文件 + `nginx -s reload`（可经 IAP SSH / OS Config / SSM）。
无需滚动更新，秒级生效，且只影响这一台 -> 需要配合「逐台滚动」或一次刷全部实例。

**做法 3（不推荐）**：直接在模板里写死 503 -> 之后每次恢复都要再滚一次，容易漏。

**注意**：滚动更新期间新旧实例行为不一致（有的返回 503、有的还是正常服务），
要让「全量同时下线」，顺序是：**先 `resize --size=0` -> 再更新模板 -> 再 `resize` 回原值**。

---

### I. GKE Ingress / Gateway 场景（backend 是 NEG）

- GKE 的 NEG 由 controller 管理，**手工 `--remove-endpoint` 会被 reconcile 回去**，不要试。
- 可行做法：
  1. **`kubectl scale deployment <app> --replicas=0`** -> NEG 无端点 -> GLB 返回 503。
  2. 把 Ingress/Gateway 的 backend 指向一个只返回维护页的 Service（controller 会重新同步，十几秒生效）。
  3. GKE Ingress（GCE 模式）支持挂 **Cloud Armor** -> 回到方案 A，**最推荐**。
  4. nginx-ingress：改 ConfigMap / 加 `server-snippet` 返回 503，再 rollout restart。

```bash
kubectl -n $NS scale deployment $APP --replicas=0
kubectl -n $NS scale deployment $APP --replicas=$ORIG
```

---

## 5. 选型决策树

```
需要临时挡公网流量
│
├─ backend service 已挂 Cloud Armor?
│   ├─ 是 -> 【A】加 priority 最小的 deny-404/deny-403 规则  <- 默认选这个
│   │        需要友好页面？ -> 【B】改成 redirect 302 到维护页
│   └─ 否 -> 能不能新建 policy 并 attach?
│            ├─ 能，且原策略规则可整体迁移 -> 新建策略 + 一条 deny 规则
│            └─ 不能（配额/权限/合规）-> 往下
│
├─ 不允许动 Armor -> MIG 是这个域名独占的?
│   ├─ 是 -> 【D】MIG 缩容到 0（记得先处理 autoscaler）
│   └─ 否（共享）-> 【E】防火墙 DENY（会同时影响共享方，需知会）
│
├─ 需要友好维护页且可接受分钟级 -> 【H】nginx 维护页
└─ 必须让 IP 完全不可达 -> 【G】删 proxy/forwarding rule（最后手段）
```

---

## 6. 30 秒 Runbook（推荐，直接抄）

### 封锁（3 条命令）

```bash
gcloud compute security-policies export $POLICY \
  --file-name=/tmp/$POLICY.before-cutoff.yaml --format=yaml          # 备份

gcloud compute security-policies rules create 1 \
  --security-policy=$POLICY --action=deny-404 --expression="true" \
  --description="EMERGENCY cutoff $(date -u +%FT%TZ)"                 # 拦截

curl -sI https://app.example.com/ | head -1                           # 验证 404
```

### 恢复（1 条命令）

```bash
gcloud compute security-policies rules delete 1 --security-policy=$POLICY
curl -sI https://app.example.com/ | head -1                           # 验证 200
```

> 配套脚本：`gcp/network/glb/emergency-cutoff.sh`（block / unblock / status / dry-run）

---

## 7. 验证与观测

**验证**

```bash
curl -sI https://app.example.com/ | head -1                     # 期望 404/403/503
curl -s -o /dev/null -w '%{http_code}\n' https://app.example.com/
gcloud compute security-policies describe $POLICY --format=json \
  | jq '.rules[] | {priority, action, expression, preview}'
```

**看命中（Cloud Logging）**

```
resource.type="http_load_balancer"
jsonPayload.enforcedSecurityPolicy.name="example-armor-policy"
```

- Armor 命中日志字段：`jsonPayload.enforcedSecurityPolicy.outcome`（`DENY_` 开头即被拒）。
- 403/404 页面是 Google 默认错误页，会带 `Request ID`，用户截图后可以直接在日志里定位。
- 建议同时开 backend service 的 `--enable-logging` 日志，确认「确实没回源」（源站 nginx 的
  access log 里不应该有这段时间的请求）——这是判断「拦在边缘」还是「拦在源站」的关键证据。

---

## 8. 反模式与已知坑

| ❌ 别这么做 | 原因 | ✅ 应该这样 |
|:--|:--|:--|
| 删掉原来的 firewall allow 规则 | 影响面不可控，回滚要重建 | 加高优先级 DENY，事后删掉 |
| 删 forwarding rule / proxy | 用户只看到超时，问题难定位；同 proxy 域名全挂 | 用 Armor deny 或 URL map 改路由 |
| 改 DNS A 记录 | 题目约束不允许；且证书/回源都受影响 | 在 LB 策略层解决 |
| 新建 policy 并 attach 到已有 backend service | 顶掉原策略，原有 WAF/限流/白名单全部失效 | 在原策略上加规则 |
| 以为 priority=0 被保留而不敢用，白白让出最高优先级 | 0 其实合法且是最高优先级；被保留的 2147483647 才是默认规则所在 | 要最高优先级就直接用 0（合法范围 0~2147483646） |
| MIG 缩容到 0 却不管 autoscaler | 几秒内被 autoscaler 拉回来 | 先 `stop-autoscaling` / `update-autoscaling --min-num-replicas=0` |
| 手工改 GKE 的 NEG endpoint | controller 会 reconcile 回去 | scale Deployment / 挂 Armor |
| 只改一半实例的 nginx | 新旧实例行为不一致 | 先缩容到 0 再更新模板 |
| 手工改 LB 配置但 LB 由 Terraform 管 | 下一次 `terraform apply` 直接覆盖回去 | 用变量开关：`armor_cutoff = true` |
| 没有演练过 | 真出事时手抖 | 每季度演练一次封锁+恢复，并记录耗时 |

**Terraform / IaC 场景**：把「封禁」做成 IaC 的一个变量开关

```hcl
variable "armor_cutoff" { type = bool, default = false }

resource "google_compute_security_policy" "main" {
  rule {
    # priority 合法范围 0 ~ 2147483646；0 = 最高优先级。
    # 2147483647 保留给默认 allow 规则（由 API 自动生成，不要自己写）。
    priority    = 1
    action      = var.armor_cutoff ? "deny(404)" : "allow"
    expression  = "true"
    description = var.armor_cutoff ? "EMERGENCY cutoff" : "default allow"
  }
}
```

这样封锁 = `terraform apply -var armor_cutoff=true`，恢复 = `apply -var armor_cutoff=false`，
有 plan diff、有审计，且不会被下一次的普通 apply 悄悄覆盖。

---

## 9. 演练 checklist

- [ ] 确认当前 backend service 挂了哪个 security policy（`describe` 存档）
- [ ] export 策略 YAML 存档
- [ ] 记录现有规则的 priority 列表
- [ ] 执行封锁 -> **记录从下命令到用户看到 404 的实际耗时**（本方案预期 < 5s）
- [ ] 验证源站 nginx access log **没有**这段时间的请求（证明拦在边缘）
- [ ] 执行恢复 -> 验证 200
- [ ] 在 Cloud Armor 日志里确认命中记录
- [ ] 记录：演练时间、耗时、遇到的问题、改进项

---

## 附录 A：Cloud Armor 常用表达式

| 需求 | expression |
|:--|:--|
| 全量匹配 | `true` |
| 只挡某个路径 | `request.path.matches("/admin/.*")` |
| 只挡某个 Host | `request.host == "app.example.com"` |
| 只挡某方法 | `request.method == "POST"` |
| 排除某个来源 | `origin.region_code != "US"` |
| 挡指定 IP 段 | `origin.ip in ["1.2.3.0/24"]` |
| 挡指定 UA | `origin.user_agent == "badbot"` |

> 表达式是 CEL 子集，写错会在控制台报错但**不会影响已有规则**；上线前用 `--preview` 先验。

## 附录 D：Cloud Armor 规则 priority 速查（已核对官方文档）

| 取值 | 谁能用 | 说明 |
|:--|:--|:--|
| **0** | ✅ 自定义规则可用 | **最高优先级，最先评估** |
| 1 ~ 2147483646 | ✅ 自定义规则可用 | 数字越大优先级越低；允许留空档，方便以后插规则 |
| **2147483647**（INT-MAX） | ❌ **保留** | 隐式的**默认 allow 规则**（match-all）所在位置，永远最后评估 |

- 同一个 security policy 内 **priority 必须唯一**，重复会直接报错。
- 评估规则：**数字从小到大**；命中第一条匹配的规则即执行其 action，后面的规则不再评估。
- 官方出处（已核对）：
  - [Security policy overview → Rule evaluation order](https://docs.cloud.google.com/armor/docs/security-policy-overview)
    —— "The minimum numeric priority is 0."、"The priority for each rule must be set to a number from
    **0 to 2147483646 inclusive**. The priority value **2147483647, also known as INT-MAX, is reserved
    for the default rule**."
  - [Create and view Cloud Armor security policy rules](https://docs.cloud.google.com/armor/docs/create-security-policy-rules)
    —— 控制台 Priority 输入框："enter an integer from **0 to 2,147,483,646**"、
    "The **default rule has a priority of 2,147,483,647**"。
  - [Compute REST reference: securityPolicies](https://cloud.google.com/compute/docs/reference/rest/v1/securityPolicies)
    —— "There must always be a default rule which is a rule with **priority 2147483647** and match all
    condition"；以及 "If no rules are provided when creating a security policy, a default rule with action
    \"allow\" will be added."
  - `gcloud compute security-policies rules create --help`
    —— "Rules are evaluated in order from highest priority to lowest priority where **0 is the highest
    priority** and 2147483647 is the lowest priority."

**自己验证默认规则在哪儿**：

```bash
gcloud compute security-policies describe $POLICY --format=json \
  | jq '.rules[] | {priority, action, expression}' | sort -n
# 期望：最后一条 priority=2147483647 action=allow（match-all），这就是被保留的那个位置
```

---

## 附录 B：常用网段

| 用途 | 网段 |
|:--|:--|
| GFE / Envoy 代理（Global & Classic external ALB） | `35.191.0.0/16` |
| 健康检查来源（需放行，否则后端永远 unhealthy） | `130.211.0.0/22` |

## 附录 C：命令速查（本机 gcloud 526.0.1 已验证）

```bash
# Cloud Armor
gcloud compute security-policies list
gcloud compute security-policies describe $POLICY --format=json
gcloud compute security-policies export $POLICY --file-name=p.yaml --format=yaml
gcloud compute security-policies import $POLICY --file-name=p.yaml --global
gcloud compute security-policies rules create 1 --security-policy=$POLICY \
  --action=deny-404 --expression="true" --description="..." [--preview]
gcloud compute security-policies rules delete 1 --security-policy=$POLICY

# backend service
gcloud compute backend-services describe $BS --format="value(securityPolicy)"
gcloud compute backend-services update $BS --security-policy=$POLICY
gcloud compute backend-services update $BS --no-security-policy

# MIG / autoscaler
gcloud compute instance-groups managed resize $MIG --size=0 --region=$REGION
gcloud compute instance-groups managed stop-autoscaling $MIG --region=$REGION
gcloud compute instance-groups managed update-autoscaling $MIG --region=$REGION \
  --min-num-replicas=0 --max-num-replicas=0
gcloud compute instance-groups managed update-instances $MIG --region=$REGION --minimal-action=refresh

# URL map（没有 update 子命令，走 export/import）
gcloud compute url-maps export $URLMAP --file-name=u.yaml --format=yaml
gcloud compute url-maps import $URLMAP --file-name=u.yaml --global

# 防火墙
gcloud compute firewall-rules create NAME --network=NET --direction=INGRESS --action=DENY \
  --rules=tcp:80,tcp:443 --source-ranges=35.191.0.0/16,130.211.0.0/22 \
  --target-tags=TAG --priority=500
gcloud compute firewall-rules delete NAME
```
