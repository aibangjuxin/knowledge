# Nginx 知识库

## 目录描述
本目录包含Nginx Web服务器和反向代理相关的知识、配置技巧、性能优化和故障排除方案。

## 目录结构
```
nginx/
├── buffer/                           # 缓冲区配置相关
├── config/                           # 配置文件
├── diagrams/                         # 交互式 HTML 图解（Archify 生成，浏览器直接打开）
├── docs/                             # Markdown文档
├── gce-nginx-l4-enhance/             # GCE Nginx L4增强相关
├── gke-egress-proxy/                 # GKE 出口代理可部署清单（ClusterIP + NetworkPolicy）
├── ingress-control/                  # 入口控制相关
├── nginx-logs/                       # Nginx日志相关
├── tools/                            # 工具和资源文件
└── README.md                         # 本说明文件
```

## 子目录说明 (按功能分类)
### docs/ - 文档
- `nginx-conf.md`: Nginx配置文件详解
- `nginx-conf-syntax-error.md`: **配置语法错误速查** —— `emerg invalid number of arguments`（add_header 参数个数）等启动即失败的排查与修复
- `nginx-add-header-space-check.sh`: 配套验证脚本 —— 空格/引号如何影响 `add_header` 参数个数（23 个用例，本机 nginx 或 docker 一键复现）
- `nginx-feature.md`: Nginx功能特性
- `nginx-110.md`, `nginx-111.md`: Nginx版本相关
- `nginx-enhance.md`, `nginx-enhance-chatgpt-claude.md`: Nginx性能增强
- `nginx-cpu.md`: CPU相关优化
- `nginx-gzip.md`: Gzip压缩配置
- `nginx-size-enhance.md`: 尺寸相关优化
- `nginx-proxy-pass.md`, `nginx-proxy-pass-usersgent.md`: 代理配置
- `nginx-proxy-buffer.md`: 代理缓冲区
- `upstream.md`: Upstream配置
- `L7+L4.md`: 7层和4层负载均衡
- `nginx-l4-stream-explorer.md`: Nginx L4 (stream) 能力探索: TCP处理、SNI/ssl_preread分流、PROXY protocol与GCP选型
- `nginx-l4-user-case.md`: 出口代理 User Case 落地方案: 集群内Pod经Nginx统一出网、三种模式选型、GKE部署与验证回滚
- `nginx-mtls.md`: mTLS双向认证
- `nginx-safe.md`: 安全配置
- `nginx-cors-deep-dive.md`: CORS 深度解析 —— UI/API 跨域触发矩阵、12 个场景、Nginx 授信模板、Debug 手册、服务间调用授信
- `cors-unified-guide.md`: **CORS 统一实战手册（推荐入口）** —— 场景总表（S1~S10）、定位流程、Nginx 白名单配置、落地清单、验证脚本、上线检查清单
- `cors-chain-locate.md`: 链式调用（A 调 B 调 C）的 CORS 问题**定位**手册 —— 形态判定、Hop Ladder 逐跳探针、关联 ID 跨跳追踪、归因决策树
- `ssl_client_certificate_chain.md`: SSL客户端证书链
- `nginx-499-502.md`, `nginx-502.md`: HTTP错误码处理
- `nginx-error.md`: Nginx错误处理
- `nginx-log.md`, `nginx-debug-log-example.md`: 日志配置和调试

### config/ - 配置文件
- YAML配置文件

### diagrams/ - 交互图解（HTML）
- `a-b-c-cors-chain.html`: 跨域 CORS 链路与各层职责（A UI → B / C）
- `a-b-c-cors-triage.html`: CORS 跨域故障排查流程（现象 → 判定 → 归因 → 修复）

### gke-egress-proxy/ - GKE 出口代理清单
- `00-namespace.yaml` ~ `50-pdb-hpa.yaml`: 按序 apply 的命名空间/配置/工作负载/中间服务/Service/网络策略/弹性
- `examples/`: 凭证模板与验证客户端 Pod

### tools/ - 工具和资源
- 图片资源

## 快速检索
- Nginx基础: 查看 `docs/` 目录中的 `nginx-conf.md`, `nginx-feature.md`
- 性能优化: 查看 `docs/` 目录中的 `nginx-enhance*.md`, `nginx-size*.md` 文件
- 代理配置: 查看 `docs/` 目录中的 `nginx-proxy*.md` 文件
- L4/stream 分流: 查看 `docs/` 目录中的 `nginx-l4-stream-explorer.md`, `nginx-l4-proxy.md`, `L7+L4.md` 文件
- 集群统一出网: 查看 `docs/` 目录中的 `nginx-l4-user-case.md` 与 `gke-egress-proxy/` 目录
- 错误处理: 查看 `docs/` 目录中的 `nginx-502.md`, `nginx-499-502.md`, `nginx-error.md`
- 启动即失败 (配置语法错): 先看 `docs/nginx-conf-syntax-error.md`（`[emerg]` 类报错），再用 `nginx -t` / `nginx -T` 定位
- add_header 参数个数 / 空格引号问题: 跑 `bash docs/nginx-add-header-space-check.sh` 复现行为矩阵
- 安全配置: 查看 `docs/` 目录中的 `nginx-mtls.md`, `nginx-safe.md`
- 跨域/CORS: **先看 `docs/cors-unified-guide.md`**（统一手册）；深入看 `docs/nginx-cors-deep-dive.md`（原理与模板）、`docs/cors-chain-locate.md`（链式定位）；配套 `docs/nginx-cors-snippet.conf`（配置模板）、`docs/cors-preflight-check.sh`（预检自检）、`docs/cors-chain-probe.sh`（逐跳探针）
- 日志管理: 查看 `docs/` 目录中的 `nginx-log.md` 及 `nginx-logs/` 目录
- 配置文件: 查看 `config/` 目录
- 工具资源: 查看 `tools/` 目录
