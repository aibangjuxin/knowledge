# 06 · 最佳实践清单

## 1. 十条原则

1. **chroot 不是安全边界**，只当"文件视图切换"用；安全边界靠 namespace + capability +
   seccomp/Landlock + 网络与凭证策略的组合。
2. **没有解释器**：沙箱里放一个 shell/python 就等于给了任意代码执行。
3. **默认拒绝**：文件、syscall、网络、凭证一律先全禁，再按需开洞。
4. **最小能力**：capability drop ALL；非 root 运行；no_new_privs 恒开。
5. **凭证不进沙箱**：能代理就代理；必须进就用短期、只读、任务后吊销。
6. **网络默认无网**：出网走代理并做白名单与审计；显式封 metadata。
7. **一切皆审计**：argv、退出码、出口请求都要留痕，且能用任务 ID 串起来。
8. **可复现**：rootfs 用镜像 digest 固定，任务结束即销毁，不留状态。
9. **可验证**：上线前跑一遍逃逸测试用例（见 04 文档 J 节），并纳入 CI 回归。
10. **失败要安全**：沙箱起不来/策略不支持时**拒绝执行**，不要降级成"裸跑"。

## 2. 分层检查清单

### 2.1 入口
- [ ] 用户不能获得交互式 shell
- [ ] 命令通过 argv 数组传入，不拼接进 shell 字符串
- [ ] 工具与子命令两级白名单（如 kubectl 仅 get/logs/describe）
- [ ] 参数中的路径做规范化校验，拒绝 `..` 与越界绝对路径
- [ ] 任务有超时上限，有并发上限

### 2.2 进程隔离
- [ ] mount namespace + pivot_root（不是裸 chroot）
- [ ] PID / IPC / UTS / Network namespace 独立
- [ ] user namespace 内运行（非 root 场景）
- [ ] 宿主机侧清理：任务结束销毁沙箱、回收端口与卷

### 2.3 文件系统
- [ ] rootfs 只读，只含白名单二进制与库
- [ ] 工作目录与 /tmp 为独立 tmpfs 且有 size 上限
- [ ] 不挂：宿主 HOME、`/var/run/docker.sock`、SSH agent socket、
      kube serviceaccount token、宿主 `/proc`、`/sys`、setuid 二进制、解释器
- [ ] 以只读方式挂载必要的配置（CA 包、只读 kubeconfig）

### 2.4 内核行为
- [ ] `PR_SET_NO_NEW_PRIVS` 恒开
- [ ] capability drop ALL，按需加回单个
- [ ] seccomp：默认 KILL 未列出 syscall；禁 mount/pivot_root/ptrace/
      bpf/perf_event_open/setns/unshare/init_module/kexec_load/
      open_by_handle_at/io_uring_setup 等
- [ ] Landlock（可选，Linux 5.13+）：路径级限制作为第二道防线
- [ ] 禁写 `/proc/sys`；不暴露宿主 `/proc`

### 2.5 资源
- [ ] cgroup v2：`memory.max`、`pids.max`、`cpu.max`
- [ ] rlimit：地址空间、CPU 时间、文件数、进程数
- [ ] `--shm-size` 限制；ephemeral-storage 配额
- [ ] 日志输出限速，防止磁盘打满

### 2.6 网络
- [ ] 沙箱默认无出网能力（net ns 只有 lo）
- [ ] 出口代理：域名/方法/路径白名单 + 审计 + 限速
- [ ] 显式封 `169.254.169.254` 与 RFC1918 内网段
- [ ] 禁 raw socket / 非 TCP-UDP 协议（如需 ICMP 另行评估）

### 2.7 凭证
- [ ] 沙箱内无长期凭证
- [ ] 短期 token 有 TTL，任务结束吊销
- [ ] kubeconfig 禁止 exec 认证插件；限定 namespace 与资源名
- [ ] git 不挂 SSH agent，禁用 credential helper
- [ ] 环境变量白名单，杜绝把密钥放进 env

### 2.8 审计
- [ ] 记录：任务 ID、用户、工具、完整 argv、退出码、耗时、出口请求
- [ ] 日志脱敏（不记录 token 本身）
- [ ] 告警：访问 metadata、大量 fork、异常出网、权限错误激增

### 2.9 运维
- [ ] 沙箱镜像与策略有版本、可回滚
- [ ] 内核/发行版基线明确（见 `4）
- [ ] 定期（至少季度）重跑逃逸测试
- [ ] 沙箱组件自身尽量小、免 setuid（bwrap 思路）或单独审计（nsjail setuid 版）

## 3. 反模式

| 反模式 | 为什么坏 | 改成 |
|:---|:---|:---|
| 裸 `chroot` + 保留 root | `chroot("..")` 可逃逸 | pivot_root + drop capability |
| 沙箱里放 bash/python | 等于没有沙箱 | 只放白名单二进制 |
| 挂 docker.sock / SSH agent | 直接等价于宿主 root / 私钥 | 绝不挂 |
| 用 `sh -c "cmd args"` 传参 | 注入、glob、IFS 玩法 | argv 数组 |
| 靠 `PATH` 做"命令白名单" | PATH 里换个文件就绕过 | 只读 rootfs + 绝对路径 |
| 交互式 shell 暴露给用户 | 任意命令执行 | 结构化任务 API |
| 用 `ulimit` 当全部资源限制 | 挡不住 CPU 打满与磁盘写满 | 叠加 cgroup v2 |
| 沙箱默认允许出网 | curl/wget = 数据外泄通道 | 默认无网 + 代理白名单 |
| 沙箱失败时"放行" | 策略失效即裸跑 | fail-closed |
| 长期 AK/SK 放环境变量 | 一旦泄漏不可控 | 短期凭证 / 代理代持 |

## 4. 内核与发行版基线

| 能力 | 最低要求 | 缺失时的降级 |
|:---|:---|:---|
| namespaces / cgroup v2 | 3.8+ / 4.5+（统一层级需 4.5+，推荐 5.x） | 用 rlimit 兜资源 |
| seccomp filter | 3.5+（filter 模式 3.5+） | 必选项，不支持则不能开沙箱 |
| `PR_SET_NO_NEW_PRIVS` | 3.5+ | 必选前提 |
| user namespace | 3.8+；发行版还需 `kernel.unprivileged_userns_clone=1` | 退化为 root+setuid 工具 |
| Landlock | 5.13+（ABI 1）；网络规则 6.7+（TCP v4）/ UDP v10 | 可选增强层 |
| MDWE（`PR_SET_MDWE`） | 6.3+ | 可选增强层 |
| io_uring 限制 | 需要显式禁 `io_uring_setup` | 旧内核无此风险 |

发行版注意：RHEL 系与部分发行版默认关闭非特权 user namespace；容器基础镜像里
`/proc/sys/kernel/unprivileged_userns_clone` 可能是 0，需显式检查。

## 5. 验证方法

1. **逃逸回归**：把 04 文档 J 节的用例做成脚本，随沙箱镜像与策略变更一起跑。
2. **策略单测**：对每个允许的工具/子命令，写"应成功"与"应被拒"两类用例。
3. **性能回归**：沙箱启动耗时（bwrap 通常 <50ms；容器拉镜像可达秒级 → 考虑预热镜像）。
4. **混沌**：故意删掉某个 capability 或规则，确认是 fail-closed 而不是放行。

## 6. 落地路线（建议 4 阶段）

| 阶段 | 目标 | 交付 |
|:---|:---|:---|
| P0 | 有结构化执行入口 | 控制面 + 白名单任务 API + 全量审计 |
| P1 | 有真实隔离 | bwrap/nsjail 沙箱 + 只读 rootfs + no_new_privs + drop caps + seccomp |
| P2 | 边界完整 | 网络默认无网 + 出口代理 + 凭证短期化 + 资源配额（cgroup v2） |
| P3 | 可运营 | 逃逸测试进 CI + 告警 + 策略版本化 + 定期复盘 |

> 每阶段都保持 fail-closed：P0 阶段还没有真隔离时，宁可只允许"生成变更单"，
> 由人工在带审计的环境执行。
