#!/usr/bin/env bash
# 用 bubblewrap 启动一个"只读 rootfs + 无解释器 + 无网"的工具沙箱。
#
# 设计要点（见 docs/03-command-whitelist-sandbox.md）：
#   - rootfs 只读，只放白名单二进制与共享库
#   - 不放 shell / python 等解释器（否则等同任意代码执行）
#   - --unshare-user 免 root；--unshare-net 默认断网
#   - --new-session 阻断 TIOCSTI 越界执行（CVE-2017-5226）
#   - --die-with-parent 父进程退出即回收
#
# 用法: bwrap-sandbox.sh <cmd> [args...]
#   例: bwrap-sandbox.sh kubectl get pods -n example-namespace
#
# 依赖: bubblewrap (bwrap), 一个只读的工具 rootfs（见 sandbox-rootfs-layout.md）
set -euo pipefail

ROOTFS="${SANDBOX_ROOTFS:-/opt/sandbox/rootfs}"
WORKDIR="${SANDBOX_WORKDIR:-/work}"

if [[ ! -d "$ROOTFS" ]]; then
  echo "错误: 找不到 rootfs $ROOTFS（用 SANDBOX_ROOTFS 指定）" >&2
  exit 1
fi

if [[ $# -eq 0 ]]; then
  echo "用法: $0 <cmd> [args...]" >&2
  exit 2
fi

exec bwrap \
  --ro-bind "$ROOTFS" / \
  --tmpfs /tmp \
  --tmpfs "$WORKDIR" \
  --proc /proc \
  --dev /dev \
  --unshare-user \
  --unshare-pid \
  --unshare-ipc \
  --unshare-uts \
  --unshare-net \
  --new-session \
  --die-with-parent \
  --chdir "$WORKDIR" \
  --setenv PATH /usr/bin:/usr/sbin \
  --setenv HOME "$WORKDIR" \
  --setenv TMPDIR /tmp \
  -- "$@"
