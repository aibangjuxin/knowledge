#!/usr/bin/env bash
# smoke.sh —— 候选镜像冒烟：能起来、核心命令能跑、非 root。
# 用法：tests/smoke/smoke.sh <image-ref>
set -euo pipefail

IMAGE_REF="${1:?用法: smoke.sh <image-ref>}"

# 二进制可执行（distroless 无 shell，直接跑入口程序的 --help）。
docker run --rm "$IMAGE_REF" --help >/dev/null

# 非 root 检查（L5 violation 的第一道防线），UID 以镜像配置为准。
user="$(docker image inspect -f '{{.Config.User}}' "$IMAGE_REF")"
[[ "$user" == nonroot* || "$user" == 65532* ]] \
  || { echo "ERROR: 镜像 User=$user，生产必须 nonroot" >&2; exit 1; }

# TODO（实例化时替换）：本组件的核心命令与期望输出。
# 例：docker run --rm "$IMAGE_REF" version | grep -q "$UPSTREAM_VERSION"
echo "smoke OK: $IMAGE_REF (user=$user)"
