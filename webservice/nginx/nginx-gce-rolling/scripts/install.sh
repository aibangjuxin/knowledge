#!/usr/bin/env bash
# ============================================================
# Install the dynamic agent into a GCE image.
#
#   sudo bash scripts/install.sh
#
# It only installs files and creates directories; it does NOT touch the
# running nginx.  The migration of /etc/pki/tls and /etc/nginx/conf.d/teams
# into symlinks is done by the agent itself with --adopt-runtime-paths
# (see docs/04-operations.md).
# ============================================================
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"

PREFIX=/opt/nginx-dynamic
AGENT_DIR="$PREFIX/agent"
STATE_DIR=/var/lib/nginx-dynamic

echo "==> installing agent into $AGENT_DIR"
install -d -m 0755 "$AGENT_DIR"
install -d -m 0755 "$PREFIX"
install -m 0644 "$ROOT"/agent/*.py "$AGENT_DIR/"
install -m 0644 "$ROOT"/agent/requirements.txt "$AGENT_DIR/"
install -m 0755 "$ROOT"/scripts/bootstrap.sh "$PREFIX/bootstrap.sh"

echo "==> creating the release store"
install -d -m 0755 "$STATE_DIR"
install -d -m 0755 "$STATE_DIR/releases"
install -d -m 0755 "$STATE_DIR/state"
install -d -m 0755 "$STATE_DIR/logs"

echo "==> creating the runtime directories"
install -d -m 0755 /etc/nginx/conf.d
install -d -m 0755 /etc/nginx/conf.d/teams
install -d -m 0755 /etc/pki/tls
install -d -m 0755 /etc/pki/tls/certs
install -d -m 0755 /etc/pki/tls/private
chmod 0700 /etc/pki/tls/private

if [ -d "$ROOT/nginx" ]; then
    echo "==> installing the nginx configuration (review before overwriting)"
    if [ ! -f /etc/nginx/nginx.conf ] || [ -n "${FORCE_NGINX_CONF:-}" ]; then
        install -m 0644 "$ROOT/nginx/nginx.conf" /etc/nginx/nginx.conf
        install -m 0644 "$ROOT/nginx/snippets/ssl-common.conf" /etc/nginx/snippets/ssl-common.conf
        install -m 0644 "$ROOT/nginx/conf.d/00-base.conf" /etc/nginx/conf.d/00-base.conf
    else
        echo "    /etc/nginx/nginx.conf already exists -- skipped (set FORCE_NGINX_CONF=1)"
    fi
fi

if command -v systemctl >/dev/null 2>&1; then
    echo "==> installing the systemd unit"
    install -m 0644 "$ROOT/scripts/nginx-dynamic-agent.service" /etc/systemd/system/
    systemctl daemon-reload
    echo "    enable it with: systemctl enable --now nginx-dynamic-agent"
else
    echo "==> no systemd found -- use scripts/crontab.example instead"
fi

cat <<'EOF'

Next steps
----------
1. Grant the service account the permissions (docs/05-alternatives.md):
     roles/storage.objectViewer              on the bucket
     roles/cloudkms.cryptoKeyEscrowDecrypter on the KMS key

2. Smoke test the agent without touching nginx:
     python3 /opt/nginx-dynamic/agent/nginx_dynamic_agent.py \
       --bucket=gs://<bucket> --once --dry-run --verbose

3. Migrate the runtime directories (one time):
     python3 /opt/nginx-dynamic/agent/nginx_dynamic_agent.py \
       --bucket=gs://<bucket> --once --adopt-runtime-paths

4. Start the reconciler:
     systemctl enable --now nginx-dynamic-agent
EOF
