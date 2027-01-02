# Rust 适合做什么开发 —— 场景适配与选型说明

**Date:** 2027-01-02
**Status:** 说明文档。基于本仓库已有的 Rust 资产（工具链、Vault POC、diffbandit、migrate-to-rust skill）+ 公开生态调研整理。
**关联:** [README.md](README.md)（工具链现状）· [vault-rust-init-container-poc.md](../../safe/secret-manage/vault-rust-init-container-poc.md)（主线 POC）· [rust-secret-ecosystem.md](../../safe/secret-manage/rust-secret-ecosystem.md)（crate 清单）· [diffbandit.md](../dev-tools/diffbandit.md)（终端工具实证）

---

## 一句话结论

Rust 在本仓库**不是业务应用语言**，它的用武之地集中在三类东西上：

1. **面向终端的开发者工具**（TUI / CLI）—— 单二进制、跨平台、冷启动快；
2. **部署进 K8s 的小型基础设施组件**（init container / sidecar / agent）—— 静态二进制、镜像小、RSS 小；
3. **把遗留 C / C++ / Fortran / Java 里「安全敏感或算力密集」的那一小块**移植成安全内存代码。

其余的活（Java 业务应用、Python 数据与脚本、Node 前端、Go 服务）**不需要动**。
把 Rust 当"更安全的通用语言"去重写业务系统，通常是负收益。

---

## 一、判据：出现哪几个信号才该考虑 Rust

四个信号同时出现时，Rust 才是明显正解：

| 信号 | 为什么指向 Rust |
|:---|:---|
| **处理不可信输入 / 密钥 / 凭据** | 无 GC + 可精确擦除（`secrecy` + `zeroize`），内存安全 bug 是这类系统的头号风险 |
| **要分发成一个「跑起来就行」的产物** | 单静态二进制 → `scratch`/`distroless` 镜像、Homebrew tap、CLI 工具、wasm |
| **资源预算紧**（每 pod 都起、内存 limit 低、冷启动敏感） | 无 GC pause，RSS 小，冷启动毫秒级 |
| **会被长期维护 / 要过安全审计** | 借用检查 + 类型系统在编译期挡掉一整类漏洞；`#![forbid(unsafe_code)]` 可作为交付门禁 |

**反向信号**（出现就别用 Rust）：

- 团队里没人写过 Rust → 学习曲线的成本 > 收益（异步 + 生命周期是真门槛）；
- 业务逻辑要频繁改需求、迭代快 → Java/Python/Go 的迭代速度更快；
- 生态里已经有官方维护的成熟方案（Vault Agent、ESO、gcloud SDK）→ 直接用，别自研；
- 只是"想显得更安全" → 语言安全 ≠ 方案安全，安全点在权限模型、审计、轮换、泄露面。

---

## 二、适合 Rust 的开发场景

### 场景 A：终端开发者工具（TUI / CLI）⭐ 已被本仓库验证

**实证**：[diffbandit.md](../dev-tools/diffbandit.md) —— IntelliJ 风格的终端 Diff / Git 工作台。
原生 **Rust TUI** 负责渲染与 Git/jj/hg 操作，Neovim 插件通过 **FFI 复用同一套 Rust 核心**（`MIN_ABI_VERSION=2`、`ABI_VERSION=4`，不匹配自动退回纯 Lua 实现）。

Rust 在这里的收益点是可以逐条对上的：

| 收益 | 具体表现（来自 diffbandit 实际实现） |
|:---|:---|
| 单二进制 | Homebrew 分发 3.6MB，`/opt/homebrew/bin/diffbandit` 直接跑 |
| 渲染性能 | Kitty Graphics Protocol 下抗锯齿贝塞尔连线；不支持时回退 Unicode 单元格模式（`--renderer auto\|kitty\|cells`） |
| 算法重活 | 双向 Myers LCS + 空白无关对齐 + 代码块移动检测（纯 Rust 移植自 IntelliJ 引擎） |
| 结构化 diff | `Cargo.lock`/`package-lock.json`/`go.sum`/TOML/YAML/CSV 规范化对比 |
| 一份核心多处复用 | TUI 二进制 + FFI 动态库（`libdiffbandit_ffi.dylib`）给 Lua/Neovim 用 |

**同类可做的项目**（本仓库语境）：Git 可视化工具、终端 diff/merge、批量 YAML/K8s 清单检查器、日志分析器、
CLI 形式的内部平台工具（替代脚本堆）。**注意**：纯文本处理型脚本，Python 依然更省事；
只有需要"跨平台二进制 + 交互式渲染 + 复杂算法"时才值得上 Rust。

### 场景 B：K8s init container / sidecar / agent ⭐ 主线

**实证**：[vault-rust-init-container-poc.md](../../safe/secret-manage/vault-rust-init-container-poc.md)。
用 Rust 写一个 init container 接 Vault，把 secret 渲染进共享 volume，应用容器零改动读取。

形态对比（三种注入模式）：

| 形态 | 工作方式 | 优点 | 缺点 |
|:---|:---|:---|:---|
| **init container**（建议先做） | 启动前拉 secret 写进共享 volume，跑完退出 | 应用零改动；顺序天然保证；secret 不进环境变量 | 启动时快照，不支持运行期轮转 |
| **sidecar** | 常驻，拉 secret + 监听变更写文件 | 支持运行期轮转 | 多一个常驻容器，吃资源 |
| 应用内 SDK | 应用自己调 API | 延迟最低、最灵活 | 每个应用都要改代码、都要引依赖，权限扩散 |

Rust 在这里的收益是**可量化的**：

- 单静态二进制 → `readOnlyRootFilesystem: true` + `drop ALL` + `runAsNonRoot` 全部可行（根文件系统不需要写任何东西）；
- 资源 limit 可以压得很低（`requests: 10m/32Mi`、`limits: 64Mi`）—— **这是相对 Go 的实际收益点**（无 GC、冷启动快、RSS 小）；
- 镜像可以做到 `scratch` / `distroless`；
- secret 缓冲区可精确擦除（`secrecy::SecretString` + `zeroize`），token 随进程销毁而消失。

**关键判断**：官方 **Vault Agent（Go）** 往往就是正确答案。Rust 版本的核心论点不是"替代 Agent"，
而是**多 provider 抽象**（Vault + GCP Secret Manager + 未来的 AWS/Azure 一个 trait 搞定，K8s 侧只换配置不换镜像）。
**先跑通 Go Agent 基线，再决定是否自研。**

### 场景 C：多云 secret 统一客户端

同一场景的通用化版本：一个 Rust 二进制 / 一个 `SecretProvider` trait 抽象多个云厂商。

现成可复用的 crate（版本取自 2026-11-25 调研，需重新核对）：

| crate / 项目 | 版本 | 性质 | 用途 |
|:---|:---|:---|:---|
| `secret-vault` | 3.3.0 | 社区 | **统一抽象**：GCP + AWS + Azure Key Vault + HashiCorp Vault + K8s + 环境变量 |
| `vault-client-rs` | 0.8.0 | 社区（作者是 HashiCorp 工程师，2026-08 仍更新） | Vault 客户端，**支持 Kubernetes auth** |
| `hashicorp_vault` | 2.1.1 | 社区 | ⚠️ 2022-11 停更、**不支持 K8s auth** → 已排除 |
| `aws-sdk-secretsmanager` | 1.129.0 | **AWS 官方** | AWS Secrets Manager |
| `google-secretmanager1` | 7.0.0+ | 代码生成，非官方重点维护 | GCP Secret Manager |
| `azure_security_keyvault_secrets` | 1.1.0-beta.2 | Microsoft 封装（beta） | Azure Key Vault |
| `secrecy` | 0.10.3 | 社区 | secret 包装类型，drop 时擦除 |
| `minijinja` | 3.1.0 | 社区 | 模板渲染（替代 Vault Agent 的 Go template） |

现成成品（可以**直接用**而不是从零写）：[fnox](https://github.com/jdx/fnox)（MIT，2420★）、
[novops](https://github.com/PierreBeucher/novops)（LGPL-3.0，471★）、
[aws-workload-credentials-provider](https://github.com/aws/aws-workload-credentials-provider)（**AWS 官方 Rust agent**，709★，agent 模式最值得抄的参考实现）。

> 边界要记住：Rust 只写**客户端 / agent / 加密库 / CLI**。
> Vault 服务端是 Go，GCP Secret Manager 是托管服务——**Rust 不改变 secret 的存储模型、加密算法或权限模型**。

### 场景 D：安全 / 加密 / 扫描类小工具

| 方向 | 现成 crate / 工具 | 说明 |
|:---|:---|:---|
| 加密 | `age` 0.12.1（CLI `age`/`rage`） | 现代加密库，SOPS 的默认后端 |
| 系统钥匙串 | `keyring` 4.2.0 | macOS Keychain / Linux Secret Service / Windows Credential Manager |
| secret 扫描 | `secretscan` 0.2.5 | Aho-Corasick + 正则 + 熵值，高性能 |
| 阻止密钥入库 | `ripsecrets` 0.1.11 | CLI 形态，pre-commit 钩子可用 |
| 内存擦除 | `sanitization` 2.2.0 | 依赖无关的 `no_std` 擦除 |

### 场景 E：高性能数值内核 / 数据导向 / SIMD

**实证**：[migrate-to-rust skill](../../skills/.agents/skills/migrate-to-rust/SKILL.md) 定义的 **4 段性能阶梯**：

1. `legacy_baseline` —— 原实现（1.0×）
2. `safe_rust` —— 惯用安全移植，热循环零堆分配
3. `soa_simd` —— Struct-of-Arrays 内存布局 + 预分配 arena + 自动向量化
4. `pgo_lto` —— LLVM PGO（`-Cprofile-generate` → `llvm-profdata merge` → `-Cprofile-use` + `lto = "fat"`）

**适用对象**：科学计算 / 仿真、编解码、图像与音视频处理、密码学原语、已有 Fortran/C++ 内核。
**前提**：这类场景 Rust 的收益最实在（同等算法下常常持平或更快，且没有内存安全漏洞），
但**工程成本最高**——需要 A/B 差分一致性验证、确定性 PRNG、数值 epsilon 对齐，不能"拍脑袋重写"。

### 场景 F：遗留代码的 memory-safety 迁移

**实证**：同一个 migrate-to-rust skill 的三阶段流程：

| 阶段 | 做什么 | 产出 |
|:---|:---|:---|
| Stage 0 | 取仓库、扫基线（LOC/注释密度/裸指针隐患）、确认构建与运行命令、跑基准 | `migration_telemetry.json`（`discovery` 桶）+ 基线数据 |
| Stage 1 | 深审、记机会与**潜在遗留 bug**、出 6 段式架构蓝图 | 蓝图（`blueprint` 桶） |
| Stage 2 | `#![forbid(unsafe_code)]` workspace → 领域类型与 SoA/SIMD 内核 → 验证熔炉（最多 5 轮自愈）→ A/B 差分 parity（N 个确定性种子、epsilon 容差）→ PGO | 可对比的 before/after 数据 |

**什么时候真的值得做**：安全审计明确要求、目标语言有 CVE 治理压力、或这段代码是性能热点。
**不值得**：只是"想统一语言"。

### 场景 G：网络 / 协议客户端与中间件（通用工程判断）

> 本仓库暂无直接资产，属于 Rust 生态的通用优势：`tokio`（异步运行时）、`reqwest`/`hyper`（HTTP）、
> `tower`（中间件栈）、`serde`（序列化）组合出的高并发网络服务，内存占用与尾延迟通常优于同等功能的 JVM/Node 实现。
> 但**团队熟悉度 > 语言优劣**——Go 在这个位置依然很稳。

---

## 三、不适合 / 不必用 Rust 的场景

| 你的目标 | 用 Rust？ | 更好的选择与理由 |
|:---|:---|:---|
| Java 应用里读 GCP Secret Manager | ❌ | 现成 SDK + CSI Driver 已够用（见 `gcp/security/secret-manager/`）；Rust 只增加构建复杂度 |
| 用自建 Vault，但**不打算自研** | ❌ | 直接用官方 Vault Agent（Go）+ template，零 Rust 代码 |
| 给 GCP Secret Manager 做自动轮换 | ❌ | 权限 + CI/CD 问题，不是语言问题 |
| 写跨云 secret CLI | ✅ 值得考虑 | 先看 `fnox`/`novops`/`secret-vault` 是否能直接复用 |
| 写 K8s secret 注入 sidecar | ✅ 值得考虑 | 对比 Go 的取舍点：镜像体积 / 内存 / 冷启动 |
| 给 Vault 写客户端 | ⚠️ 可以，但用社区 crate | 优先 `vault-client-rs`（K8s auth），外面包一层自己的 trait 锁 breaking change |
| 业务后台（CRUD + 报表 + 多方对接） | ❌ | Java/Spring（仓库已有大量 Java 资产）或 Go；迭代速度与人力成本更划算 |
| 数据分析 / 脚本 / 一次性运维脚本 | ❌ | Python；写 Rust 脚本是自找麻烦 |
| 前端 | ❌ | TypeScript / React；Rust 只在极端性能场景做 WASM 胶水 |
| 只是想"用 Rust 显得更安全" | ❌ | 语言安全 ≠ 方案安全 |

---

## 四、落到本机：从"能跑"到"能交付"

当前状态（见 [README.md](README.md)，2026-11-25 实测）：stable-aarch64-apple-darwin，
`rustc 1.95.0` / `rustup 1.29.0` / `cargo 1.95.0`，**只有本机 target**，**clippy / rustfmt / rust-analyzer 未装**。

### 阶段 0：补齐工具链（开工前一次性做完）

```bash
rustup component add clippy rustfmt rust-analyzer
rustup target add x86_64-unknown-linux-gnu        # Linux amd64 容器
rustup target add aarch64-unknown-linux-gnu       # Linux arm64 容器
cargo install --locked cargo-audit                # RustSec 漏洞扫描
cargo install --locked cargo-deny                 # 许可证 / 来源策略
```

> 想产出**完全静态**的 Linux 二进制，还要配 `musl` target 或 `cross`/`zig` 工具链——
> 这一步等真要出镜像时再评估。

### 阶段 1：起项目

```bash
cargo new --bin secret-init && cd secret-init
cargo add vault-client-rs tokio secrecy zeroize minijinja tracing thiserror
cargo build --release
```

### 阶段 2：质量门禁（进 CI）

```bash
cargo fmt --check
cargo clippy --all-targets -- -D warnings
cargo test --all-targets && cargo test --doc
cargo audit
cargo deny check
```

### 阶段 3：构建与交付

- **交叉编译产物不可复现**：macOS 编出来的 Linux 二进制 ≠ CI 编出来的
  → **统一在 CI 用官方 `rust:1.95` 镜像构建**；
- `Cargo.lock` **必须入库**，保证可复现与可审计；
- 镜像用 `scratch`/`distroless`，二进制 `strip` 后再 COPY；
- 供应链三件套：`Cargo.lock` 入库 + `cargo audit`(RustSec) + `cargo deny`(许可证策略)——
  crates.io 是单一 registry，这是 Rust 生态必须自己补的一课。

---

## 五、最小项目骨架建议

```text
develop/rust/<project>/
├── Cargo.toml            # workspace 根（多 crate 时）
├── Cargo.lock            # 必须入库
├── rust-toolchain.toml   # 锁 toolchain，保证本地与 CI 一致
├── src/
│   ├── main.rs           # #![forbid(unsafe_code)]
│   └── lib.rs            # #![forbid(unsafe_code)]
├── tests/                # 集成测试
└── .github/workflows/    # fmt / clippy / test / audit / 交叉编译
```

**工程约定**（从 migrate-to-rust skill 的七条工程标准抽出来的通用部分）：

- crate 根写 `#![forbid(unsafe_code)]`——编译器直接拒绝 `unsafe` 块、裸指针解引用、未检查下标；
- 单文件 **≤ 400 LOC**（硬上限 600），超了就拆；
- 公共 API 全部写 `//!` / `///` rustdoc，含 `# Errors` 与**可运行的 doc-test**；
- 测试目标：分支覆盖率 **≥ 95%**，含单元 / 集成 / doc / property-based（`proptest`）；
- 失败自愈**最多 5 轮**，超出就把剩余缺口如实记下来，不要无限循环；
- 数值相关代码要做 **A/B 差分 parity**（多组确定性种子 + 明确 epsilon）。

---

## 六、仓库内的 Rust 资产清单

| 资产 | 路径 | 性质 |
|:---|:---|:---|
| 工具链现状与命令速查 | [develop/rust/README.md](README.md) | 已装：stable-aarch64 |
| 工具链定位与决策表 | [safe/secret-manage/rust-toolchain-and-secret-manager.md](../../safe/secret-manage/rust-toolchain-and-secret-manager.md) | 探索稿 |
| Vault + Rust init container POC | [safe/secret-manage/vault-rust-init-container-poc.md](../../safe/secret-manage/vault-rust-init-container-poc.md) | 设计稿（M0–M4 里程碑） |
| Rust secret 生态 crate 清单 | [safe/secret-manage/rust-secret-ecosystem.md](../../safe/secret-manage/rust-secret-ecosystem.md) | 调研（2026-11-25） |
| Rust TUI 实证项目 | [develop/dev-tools/diffbandit.md](../dev-tools/diffbandit.md) | 已安装可用 |
| 遗留代码迁移 skill | [skills/.agents/skills/migrate-to-rust/SKILL.md](../../skills/.agents/skills/migrate-to-rust/SKILL.md) | 三阶段 + PGO + telemetry |

---

## 参考

- Rust Book / std docs：https://doc.rust-lang.org/book/
- crates.io：https://crates.io/　·　RustSec 漏洞库：https://rustsec.org/
- The Rust Performance Book（PGO / 优化）：https://nnethercote.github.io/perf-book/
- 本仓库：
  - [develop/rust/README.md](README.md)
  - [safe/secret-manage/](../../safe/secret-manage/)
  - [develop/dev-tools/diffbandit.md](../dev-tools/diffbandit.md)
  - [skills/.agents/skills/migrate-to-rust/SKILL.md](../../skills/.agents/skills/migrate-to-rust/SKILL.md)
