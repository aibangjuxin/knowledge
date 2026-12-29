# 参考资料

> 抓取时间：2026-12。以下均为**一手来源**（官方文档 / 官方仓库 / 官方手册）。
> 引用时建议同时核对上游最新版本。

## 内核文档（docs.kernel.org）

| 主题 | 链接 |
|:---|:---|
| Landlock：非特权访问控制 | <https://docs.kernel.org/userspace-api/landlock.html> |
| Seccomp BPF | <https://docs.kernel.org/userspace-api/seccomp_filter.html> |
| No New Privileges 标志 | <https://docs.kernel.org/userspace-api/no_new_privs.html> |
| cgroup v2 | <https://docs.kernel.org/admin-guide/cgroup-v2.html> |
| LSM（SELinux/AppArmor） | <https://docs.kernel.org/security/lsm.html> |
| 命名空间 | <https://docs.kernel.org/admin-guide/namespace.html> |

> 说明：本文中 Landlock 的 rights 列表、ABI 版本（REFER=ABI2、TRUNCATE=ABI3、
> IOCTL_DEV=ABI5、TCP 网络规则=ABI4、UDP=ABI10、capability/namespace 规则=ABI12）
> 与 "Landlock empowers any process, including unprivileged ones, to securely
> restrict themselves." 均引自 Landlock 文档。
> seccomp 的 "Prior to use, the task must call prctl(PR_SET_NO_NEW_PRIVS, 1) or have
> CAP_SYS_ADMIN." 引自 Seccomp BPF 文档。

## 沙箱工具

| 工具 | 说明 | 链接 |
|:---|:---|:---|
| bubblewrap | 非特权、setuid-free 的沙箱构造器；Flatpak 底层 | <https://github.com/containers/bubblewrap> |
| nsjail | Google 出品，namespaces + rlimit + seccomp(Kafel) + cgroup | <https://github.com/google/nsjail> |
| firejail | 桌面应用沙箱（setuid 方案） | <https://github.com/netblue30/firejail> |
| gVisor | 用户态内核，容器沙箱 | <https://github.com/google/gvisor> |
| Firecracker | 微型 VM；jailer 分离 jailer 与 guest | <https://github.com/firecracker-microvm/firecracker> |
| Kata Containers | 容器接口 + VM 隔离 | <https://github.com/kata-containers/kata-containers> |

> 本文引用的 bubblewrap 要点（均出自其 README）：
> "bubblewrap is not a complete, ready-made sandbox with a specific security policy."、
> "the level of protection between the sandboxed processes and the host system is
> entirely determined by the arguments passed to bubblewrap."、
> "Everything mounted into the sandbox can potentially be used to escalate privileges."、
> "bubblewrap uses PR_SET_NO_NEW_PRIVS to turn off setuid binaries"、
> --new-session 与 CVE-2017-5226 的关系。
>
> 本文引用的 nsjail 要点：官方 README 中的 "Minimal Environment Execution" 示例
> （-Mo -R /lib/x86_64-linux-gnu -R /lib64 -R /usr/bin/find -R /dev/urandom），
> 以及 seccomp 策略写法 ALLOW { ... } DEFAULT KILL。

## Kubernetes

| 主题 | 链接 |
|:---|:---|
| Pod Security Standards（含 Restricted profile） | <https://kubernetes.io/docs/concepts/security/pod-security-standards/> |
| 用户命名空间 | <https://kubernetes.io/docs/concepts/workloads/pods/user-namespaces/> |
| seccomp 配置 | <https://kubernetes.io/docs/concepts/security/seccomp/> |
| RBAC | <https://kubernetes.io/docs/reference/access-authn-authz/rbac/> |
| NetworkPolicy | <https://kubernetes.io/docs/concepts/services-networking/network-policies/> |
| ResourceQuota | <https://kubernetes.io/docs/concepts/policy/resource-quotas/> |
| RuntimeClass（gVisor 等） | <https://kubernetes.io/docs/concepts/containers/runtime-class/> |

## Shell 与工具

| 主题 | 链接 |
|:---|:---|
| GNU Bash 手册（含 Restricted Shell） | <https://www.gnu.org/software/bash/manual/bash.html> |
| kubectl 文档 | <https://kubernetes.io/docs/reference/kubectl/> |
| Helm 文档 | <https://helm.sh/docs/> |
| Terraform 文档 | <https://developer.hashicorp.com/terraform/docs> |
| git 文档 | <https://git-scm.com/docs> |

## 抓取失败 / 未采用的来源

以下站点在本次抓取中返回 404 或被镜像拦截，内容未直接引用，相关结论均来自
上述一手来源或由作者依据内核语义推导：

* man7.org 的 chroot(2) / pivot_root(2) / seccomp(2) 等手册页（404）。
* github.com/man-pages/man-pages 镜像不可达（404）。
* firejail README、gVisor architecture_guide.md、bubblewrap 的 man/bwrap.1（404）。
* api.github.com 的仓库元信息接口（404）。

> 补充：chroot(2) 的经典结论（需要 CAP_SYS_CHROOT、可用 chroot("..") 上跳、
> 不构成安全边界）也见于 Wikipedia: chroot 的 Limitations 小节，
> bubblewrap README 在讨论 setuid 时直接引用了该小节。
