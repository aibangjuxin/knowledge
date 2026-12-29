# 沙箱 rootfs 布局参考

> 目标：**只读**、最小、无解释器、无宿主敏感路径。
> 制作方式二选一：
> 1. 从最小发行版镜像导出（debootstrap / alpine minirootfs）后裁剪；
> 2. 用 OCI 镜像导出 rootfs（skopeo copy + umoci unpack），再裁剪。

## 1. 目录结构

```
/usr/bin/            # 白名单二进制（kubectl / helm / terraform / gcloud / git / curl）
/usr/lib/            # 对应共享库
/usr/lib64 -> usr/lib   # 符号链接（RHEL 系必需）
/etc/ssl/certs/      # 只放 CA 包（出网代理需要时）
/etc/passwd          # 仅一行：sandbox:x:1000:1000::/:/sbin/nologin
/etc/group
/tmp/                # tmpfs（不落盘）
/work/               # tmpfs 或 emptyDir，工作目录
/proc /dev /sys      # 由沙箱运行时生成，不要从镜像带出
```

## 2. 放入（白名单）

| 路径 | 理由 |
|:---|:---|
| /usr/bin/kubectl | 只读操作工具 |
| /usr/bin/helm | 只读操作工具（cache 指向 tmpfs） |
| /usr/bin/git | 拉取配置（需配 core.hooksPath=/dev/null 等） |
| /usr/bin/curl | 受控出网（建议整体不装，改走代理） |
| /usr/lib/** | 动态库（用 ldd 逐个收集） |

## 3. 移除（黑名单）

* **所有解释器**：/bin/sh、/bin/bash、/usr/bin/python*、/usr/bin/perl*、
  /usr/bin/node*、/usr/bin/ruby、/usr/bin/awk、/usr/bin/find（find 可被用于探测文件树）。
* **所有 setuid / setgid 二进制**（chown、passwd、su、sudo、newgrp…）。
* /etc/sudoers、/etc/shadow、/etc/gshadow、/etc/passwd-（备份文件）。
* /usr/lib/ld.so.preload、/etc/ld.so.preload（preload 注入面）。
* /usr/bin/sudo、/usr/bin/su、/usr/bin/passwd、/usr/bin/chfn、/usr/bin/chsh。
* /usr/bin/mount、/usr/bin/umount、/usr/bin/nsenter、/usr/bin/unshare、
  /usr/bin/strace、/usr/bin/gdb、/usr/bin/perf、/usr/bin/bpftool。
* /var/run/docker.sock、/run/containerd/containerd.sock。
* /root、/home/*、/etc/ssh、~/.aws、~/.kube、~/.docker。
* 宿主的 /proc、/sys（由沙箱运行时重新挂载）。

## 4. 自检命令（制作 rootfs 后跑一遍）

```bash
# 解释器是否清干净
ls /usr/bin | grep -E '^(sh|bash|python|perl|node|ruby|awk|find|env|nice|tar|unzip)$'

# setuid 是否清干净
find / -xdev -perm /6000 -type f

# 敏感文件是否残留
ls -la /etc/shadow* /etc/sudoers /etc/ssh /root 2>&1 | head

# 依赖是否齐全（用 ldd 收集，别漏 libssl/libcrypto）
ldd /usr/bin/kubectl | grep 'not found'
```

> 通过标准：前三条命令**无输出**，最后一条**无输出**（无 missing library）。
