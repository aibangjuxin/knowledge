#!/usr/bin/env bash
# ============================================================
# Cold start bootstrap.
#
# Order of business:
#   1. wait until the instance has network access
#   2. create the release store and the runtime symlink skeleton
#   3. pull the current release from the bucket and decrypt it
#      (this replaces the old "decrypt the certificates baked into the
#       image during a rolling update" step)
#   4. fall back to the baseline release baked into the image when the
#      bucket is unreachable -- the instance must still be able to serve
#   5. start nginx
#
# Environment:
#   NGX_BUCKET             gs:// bucket that holds the release (required)
#   NGX_KMS_KEY            default KMS key (legacy mode / fallback)
#   NGX_STATE_DIR          release store (default /var/lib/nginx-dynamic)
#   NGX_BASELINE_DIR       baked baseline release
#                          (default /opt/nginx-dynamic/baseline)
#   NGX_AGENT              path to the agent entry point
#   NGX_START_NGINX        set to 0 to skip starting nginx
# ============================================================
set -uo pipefail

AGENT=${NGX_AGENT:-/opt/nginx-dynamic/agent/nginx_dynamic_agent.py}
BUCKET=${NGX_BUCKET:-}
STATE_DIR=${NGX_STATE_DIR:-/var/lib/nginx-dynamic}
BASELINE_DIR=${NGX_BASELINE_DIR:-/opt/nginx-dynamic/baseline}
KMS_KEY=${NGX_KMS_KEY:-}
START_NGINX=${NGX_START_NGINX:-1}

log() { printf '%s bootstrap: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"; }

# ---------------------------------------------------------------- 1. network
wait_for_network() {
    local attempts=${NETWORK_ATTEMPTS:-30}
    local i=0
    while [ "$i" -lt "$attempts" ]; do
        if curl -s -m 3 -H 'Metadata-Flavor: Google' \
                http://metadata.google.internal/computeMetadata/v1/ >/dev/null 2>&1; then
            return 0
        fi
        i=$((i + 1))
        sleep 2
    done
    return 1
}

# ------------------------------------------------------------ 2. directories
mkdir -p "$STATE_DIR"/releases "$STATE_DIR"/state "$STATE_DIR"/logs
mkdir -p /etc/nginx/conf.d /etc/pki/tls

# ------------------------------------------------- 3. pull the live release
fetch_release() {
    if [ -z "$BUCKET" ]; then
        log "NGX_BUCKET is not set -- skipping the bucket fetch"
        return 1
    fi
    if [ ! -f "$AGENT" ]; then
        log "agent not found at $AGENT"
        return 1
    fi

    local args=(--bucket="$BUCKET" --state-dir="$STATE_DIR" --once --skip-reload)
    if [ -n "$KMS_KEY" ]; then
        args+=(--default-kms-key="$KMS_KEY")
    fi

    log "fetching the current release from $BUCKET"
    if python3 "$AGENT" "${args[@]}"; then
        log "release ready"
        return 0
    fi
    log "the bucket fetch failed"
    return 1
}

# ------------------------------------------------------- 4. baseline fallback
use_baseline() {
    if [ ! -d "$BASELINE_DIR" ]; then
        log "no baseline release at $BASELINE_DIR -- nginx may fail to start"
        return 1
    fi
    local target="$STATE_DIR/releases/baseline-from-image"
    if [ ! -d "$target" ]; then
        cp -a "$BASELINE_DIR" "$target"
        chmod 0700 "$target/private" 2>/dev/null || true
    fi
    ln -sfn "releases/baseline-from-image" "$STATE_DIR/current.tmp"
    mv -Tf "$STATE_DIR/current.tmp" "$STATE_DIR/current"
    log "using the baseline release baked into the image"
    return 0
}

# ------------------------------------------------------------------- 5. main
if wait_for_network; then
    log "network is available"
else
    log "no metadata service yet -- continuing anyway"
fi

if fetch_release; then
    :
else
    use_baseline || true
fi

# make sure the runtime paths exist and point at the release store
for pair in \
    "/etc/nginx/conf.d/teams:$STATE_DIR/current/conf/teams" \
    "/etc/pki/tls/certs:$STATE_DIR/current/certs" \
    "/etc/pki/tls/private:$STATE_DIR/current/private"
do
    path="${pair%%:*}"
    target="${pair#*:}"
    if [ ! -e "$path" ]; then
        mkdir -p "$(dirname "$path")"
        ln -s "$target" "$path"
    fi
done

if [ "$START_NGINX" = "1" ]; then
    log "starting nginx"
    if command -v systemctl >/dev/null 2>&1; then
        systemctl start nginx || log "systemctl start nginx failed"
    else
        nginx || log "nginx failed to start"
    fi
fi

log "done"
exit 0
