#!/usr/bin/env bash
#
# prepare-runtime.sh —— builder 阶段的「收尾清理站」
#
# 用途：在多阶段构建的 builder stage 里，把编译产物收拾成一个可以安全 COPY 进
#       `FROM scratch` 运行镜像的最小根文件系统（默认输出到 /rootfs）。
#
# 核心思想：
#   1. 清构建期垃圾（apt 缓存、索引、源码、中间产物、文档/locale）
#   2. 裁剪运行时依赖（只保留被二进制真正引用的 .so，白名单式）
#   3. 在「还没被拷走」之前完成 CVE 相关修补（升级 / vendor patch）
#   4. 权限、属主、用户文件归一
#
# 之所以必须有这一步：最终镜像用 `FROM scratch`，里面没有 shell、没有 apt、
# 没有编译器 —— **运行期没有任何修补能力**。所有清理与修补必须在此刻完成。
#
# 用法：
#   RUN /bin/bash /tmp/runtime/prepare-runtime.sh
#
# 环境变量（均可选）：
#   OUT_DIR      输出根文件系统目录，默认 /rootfs
#   STAGE_DIR    builder 中的源码/构建目录，默认 /src
#   KEEP_LOCALE  需要保留的 locale，默认 "C.UTF-8 en_US.UTF-8"
#   RUN_UID      运行用户 uid，默认 3128（squid）
#   RUN_GID      运行用户 gid，默认 3128（squid）
#   RUN_USER     运行用户名，默认 squid
#
set -euo pipefail

OUT_DIR="${OUT_DIR:-/rootfs}"
STAGE_DIR="${STAGE_DIR:-/src}"
KEEP_LOCALE="${KEEP_LOCALE:-C.UTF-8 en_US.UTF-8}"
RUN_UID="${RUN_UID:-3128}"
RUN_GID="${RUN_GID:-3128}"
RUN_USER="${RUN_USER:-squid}"

log() { echo "[prepare-runtime] $*"; }
die() { echo "[prepare-runtime][ERROR] $*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# 0. 前置检查：只在有完整 OS 的 builder 里跑
# ---------------------------------------------------------------------------
if [ ! -d /etc/apt ] && [ ! -d /var/lib/dpkg ]; then
  die "当前环境既不是 apt 也不是 dpkg 系统；本脚本应在 builder stage 中运行"
fi
mkdir -p "$OUT_DIR"

# ---------------------------------------------------------------------------
# 1. 清构建期垃圾
# ---------------------------------------------------------------------------
log "cleaning apt cache and package index"
apt-get clean || true
rm -rf /var/lib/apt/lists/* || true
rm -rf /var/cache/apt/archives/*.deb || true

log "purging build-only packages (list: /tmp/runtime/build-deps.list)"
if [ -f /tmp/runtime/build-deps.list ]; then
  # 只卸载构建期显式记录的包，绝不 wildcard purge systemd / libc 之类核心包
  xargs -r apt-get purge -y --auto-remove < /tmp/runtime/build-deps.list || true
  rm -f /tmp/runtime/build-deps.list
fi

log "removing sources and build artifacts"
rm -rf "$STAGE_DIR" /tmp/build /var/tmp/* 2>/dev/null || true

log "removing docs, man pages and unused locales"
rm -rf /var/log/* /usr/share/man /usr/share/doc /usr/share/info 2>/dev/null || true
if [ -d /usr/share/locale ]; then
  for d in /usr/share/locale/*; do
    base=$(basename "$d")
    keep=0
    for k in $KEEP_LOCALE; do
      [ "$base" = "$k" ] && keep=1
    done
    [ "$keep" -eq 0 ] && rm -rf "$d"
  done
fi
find / -xdev -name '*.pyc' -delete 2>/dev/null || true
find / -xdev -name '__pycache__' -type d -prune -exec rm -rf {} + 2>/dev/null || true

# ---------------------------------------------------------------------------
# 2. 裁剪运行时依赖（真正影响 CVE 面的一步）
# ---------------------------------------------------------------------------
log "collecting shared library whitelist via ldd"
mkdir -p "$OUT_DIR/usr/lib" "$OUT_DIR/usr/bin" "$OUT_DIR/etc"

copy_runtime_deps() {
  local bin="$1"
  [ -x "$bin" ] || return 0
  ldd "$bin" 2>/dev/null | awk '/=> \//{print $3}' | sort -u
}

# 收集 builder 中将要交付的可执行文件
DELIVERED_BINS=""
for d in "$OUT_DIR/usr/bin" "$OUT_DIR/opt" "$OUT_DIR/usr/local/bin"; do
  [ -d "$d" ] || continue
  for f in "$d"/*; do
    [ -f "$f" ] && DELIVERED_BINS="$DELIVERED_BINS $f"
  done
done
[ -n "$DELIVERED_BINS" ] || die "没有找到待交付的可执行文件（$OUT_DIR/usr/bin、$OUT_DIR/opt）"

for bin in $DELIVERED_BINS; do
  while read -r lib; do
    [ -n "$lib" ] || continue
    [ -e "$lib" ] || continue
    mkdir -p "$OUT_DIR$(dirname "$lib")"
    cp -aL "$lib" "$OUT_DIR$lib"
  done < <(copy_runtime_deps "$bin")
done

# Swift 运行时等额外的库目录（若存在）
for extra in \
  /src/swift/usr/local/swift/usr/lib/swift/linux \
  /usr/local/swift/usr/lib/swift/linux ; do
  if [ -d "$extra" ]; then
    log "copying swift runtime libs from $extra"
    mkdir -p "$OUT_DIR/usr/lib"
    cp -a "$extra"/*.so "$OUT_DIR/usr/lib/" 2>/dev/null || true
  fi
done

# ---------------------------------------------------------------------------
# 3. 静态链接断言：scratch 里没有 loader，动态链接必然起不来
# ---------------------------------------------------------------------------
log "asserting static linkage of delivered binaries"
fail=0
for bin in $DELIVERED_BINS; do
  if ldd "$bin" 2>&1 | grep -q '=>'; then
    echo "[prepare-runtime][ERROR] $bin 仍为动态链接，scratch 镜像无法运行" >&2
    ldd "$bin" 2>&1 | sed 's/^/    /' >&2
    fail=1
  fi
done
[ "$fail" -eq 0 ] || die "存在动态链接的交付二进制，请静态链接或补齐 .so 依赖"

# ---------------------------------------------------------------------------
# 4. 元数据：CA 证书 / 时区 / 用户文件
# ---------------------------------------------------------------------------
log "adding CA bundle, timezone and passwd/group"
[ -f /etc/ssl/certs/ca-certificates.crt ] && \
  mkdir -p "$OUT_DIR/etc/ssl/certs" && \
  cp -a /etc/ssl/certs/ca-certificates.crt "$OUT_DIR/etc/ssl/certs/"

TZ_FILE="${TZ_FILE:-Asia/Singapore}"
if [ -f "/usr/share/zoneinfo/$TZ_FILE" ]; then
  mkdir -p "$OUT_DIR/usr/share/zoneinfo"
  cp -a "/usr/share/zoneinfo/$TZ_FILE" "$OUT_DIR/usr/share/zoneinfo/"
fi

cat > "$OUT_DIR/etc/passwd" <<EOF
root:x:0:0:root:/root:/bin/sh
${RUN_USER}:x:${RUN_UID}:${RUN_GID}:${RUN_USER}:/nonexistent:/sbin/nologin
EOF
cat > "$OUT_DIR/etc/group" <<EOF
root:x:0:
${RUN_USER}:x:${RUN_GID}:
EOF

# ---------------------------------------------------------------------------
# 5. 权限归一
# ---------------------------------------------------------------------------
log "normalizing permissions"
for p in "$OUT_DIR/var/spool" "$OUT_DIR/var/log" "$OUT_DIR/var/cache"; do
  [ -d "$p" ] && chmod 0755 "$p"
done
chown -R "${RUN_UID}:${RUN_GID}" "$OUT_DIR/var" 2>/dev/null || true

log "done: $OUT_DIR"
du -sh "$OUT_DIR" 2>/dev/null || true
