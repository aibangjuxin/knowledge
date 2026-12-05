#!/usr/bin/env bash
# ============================================================
# Local end-to-end test.
#
#   bash tests/local_e2e.sh
#
# It exercises the whole pipeline without any GCP dependency:
#   * a local directory plays the role of the GCS bucket
#   * a stub "nginx" binary validates that every referenced certificate
#     exists (which is exactly what "nginx -t" would catch)
#   * the KMS back-end is replaced by the "plaintext" one
#
# Scenarios:
#   1. first apply            -> the release becomes live
#   2. idempotency            -> a second cycle does nothing
#   3. missing certificate    -> the release is rejected, old one stays
#   4. SAN mismatch           -> the release is rejected
#   5. cert/key mismatch      -> the release is rejected
#   6. certificate rotation   -> the release is applied atomically
# ============================================================
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

BUCKET="$WORK/bucket"
RUNTIME="$WORK/runtime"
STUB="$WORK/bin"
STATE="$RUNTIME/var/lib/nginx-dynamic"

PASS=0
FAIL=0

ok()  { PASS=$((PASS + 1)); printf '  \033[32m✓\033[0m %s\n' "$*"; }
bad() { FAIL=$((FAIL + 1)); printf '  \033[31m✗\033[0m %s\n' "$*"; }
check() { if [ "$1" = "0" ]; then ok "$2"; else bad "$2"; fi; }
section() { printf '\n\033[1m%s\033[0m\n' "$*"; }

mkdir -p "$BUCKET/conf" "$BUCKET/certs" "$STUB"
mkdir -p "$RUNTIME/etc/nginx/conf.d" "$RUNTIME/etc/pki/tls" "$STATE"

# --------------------------------------------------------------- stub nginx
cat > "$STUB/nginx" <<'STUBEOF'
#!/usr/bin/env bash
# Minimal nginx stub for the local end-to-end test.
#   -t        : verify that every referenced certificate / key exists
#   -s reload : succeed
set -uo pipefail
mode=""
conf=""
while [ $# -gt 0 ]; do
    case "$1" in
        -t) mode=test; shift;;
        -s) mode=signal; shift 2;;
        -c) conf="$2"; shift 2;;
        -p) shift 2;;
        *) shift;;
    esac
done
if [ "$mode" = "signal" ]; then
    echo "stub nginx: reload"
    exit 0
fi
missing=0
for f in "$NGX_STUB_TEAMS_DIR"/*.conf; do
    [ -e "$f" ] || continue
    while IFS= read -r line; do
        case "$line" in
            *ssl_certificate_key*)
                p="$(printf '%s' "$line" | awk '{print $2}' | tr -d ';')"
                b="$(basename "$p")"
                if [ ! -f "$NGX_STUB_KEYS_DIR/$b" ]; then
                    echo "nginx: [emerg] cannot load certificate $p"
                    missing=1
                fi
                ;;
            *ssl_certificate*)
                p="$(printf '%s' "$line" | awk '{print $2}' | tr -d ';')"
                b="$(basename "$p")"
                if [ ! -f "$NGX_STUB_CERTS_DIR/$b" ]; then
                    echo "nginx: [emerg] cannot load certificate $p"
                    missing=1
                fi
                ;;
        esac
    done < "$f"
done
if [ "$missing" -ne 0 ]; then
    exit 1
fi
echo "nginx: configuration file $conf test is successful"
exit 0
STUBEOF
chmod +x "$STUB/nginx"

# --------------------------------------------------------------- test assets
make_cert() {
    # make_cert <prefix> <san>
    openssl req -x509 -newkey rsa:2048 -nodes \
        -keyout "$1.key" -out "$1.cer" -days 30 \
        -subj "/CN=$2" -addext "subjectAltName=DNS:$2" >/dev/null 2>&1
}

fake_encrypt() {
    # fake_encrypt <plaintext> <ciphertext>
    printf 'LOCALPLAINTEXT\n' > "$2"
    cat "$1" >> "$2"
}

write_conf() {
    # write_conf <path> <cert-basename> <server-name>
    cat > "$1" <<CONFEOF
server {
    listen 443 ssl;
    server_name $3;

    ssl_certificate     /etc/pki/tls/certs/$2.cer;
    ssl_certificate_key /etc/pki/tls/private/$2.key;

    location / {
        proxy_pass https://backend.internal:443;
    }
}
CONFEOF
}

write_manifest() {
    # write_manifest <release-id> <cert-object> <key-object> [server-names-json]
    cat > "$BUCKET/release-manifest.json" <<MANEOF
{
  "schema_version": 1,
  "release_id": "$1",
  "created_at": "2026-06-12T10:00:00Z",
  "teams": {
    "team1": {
      "config_object": "conf/team1.fqdn.com.conf",
      $4
      "certificate": {
        "name": "team1-wildcard",
        "cert_object": "$2",
        "key_object": "$3",
        "kms_key": "projects/test/locations/global/keyRings/test/cryptoKeys/test"
      }
    }
  }
}
MANEOF
}

run_agent() {
    NGX_STUB_TEAMS_DIR="$RUNTIME/etc/nginx/conf.d/teams" \
    NGX_STUB_CERTS_DIR="$RUNTIME/etc/pki/tls/certs" \
    NGX_STUB_KEYS_DIR="$RUNTIME/etc/pki/tls/private" \
    python3 "$ROOT/agent/nginx_dynamic_agent.py" \
        --bucket "$BUCKET" \
        --bucket-backend file \
        --kms-backend plain \
        --allow-plaintext-backend \
        --default-kms-key "projects/test/locations/global/keyRings/test/cryptoKeys/test" \
        --runtime-root "$RUNTIME" \
        --nginx-bin "$STUB/nginx" \
        --nginx-conf /etc/nginx/nginx.conf \
        --once \
        --log-level info \
        "$@"
}

current_target() {
    if [ -L "$STATE/current" ]; then
        readlink "$STATE/current"
    else
        echo "<no-current>"
    fi
}

printf '\033[1mnginx dynamic agent -- local end to end test\033[0m\n'
printf 'workspace: %s\n' "$WORK"

# ============================================================ 1. first apply
section "1. first apply"

make_cert "$WORK/team1-wildcard" "*.team1.fqdn.com"
fake_encrypt "$WORK/team1-wildcard.cer" "$BUCKET/certs/team1-wildcard.cer.en"
fake_encrypt "$WORK/team1-wildcard.key" "$BUCKET/certs/team1-wildcard.key.en"
write_conf "$BUCKET/conf/team1.fqdn.com.conf" "team1-wildcard" "*.team1.fqdn.com"
write_manifest "R1" "certs/team1-wildcard.cer.en" "certs/team1-wildcard.key.en" \
    '"server_names": ["*.team1.fqdn.com"],'

OUT="$(run_agent 2>&1)"; RC=$?
printf '%s\n' "$OUT" | sed 's/^/    /'

check "$([ "$RC" -eq 0 ] && echo 0 || echo 1)" "the agent exits successfully"
check "$([ "$(current_target)" = "releases/R1" ] && echo 0 || echo 1)" \
    "current -> releases/R1"
check "$([ -f "$RUNTIME/etc/pki/tls/certs/team1-wildcard.cer" ] && echo 0 || echo 1)" \
    "the decrypted certificate is reachable through /etc/pki/tls/certs"
check "$([ -f "$RUNTIME/etc/pki/tls/private/team1-wildcard.key" ] && echo 0 || echo 1)" \
    "the decrypted private key is reachable through /etc/pki/tls/private"
check "$(cmp -s "$WORK/team1-wildcard.cer" "$RUNTIME/etc/pki/tls/certs/team1-wildcard.cer" && echo 0 || echo 1)" \
    "the certificate content matches the original"
check "$([ "$(stat -f '%Lp' "$RUNTIME/etc/pki/tls/private/team1-wildcard.key" 2>/dev/null || stat -c '%a' "$RUNTIME/etc/pki/tls/private/team1-wildcard.key")" = "600" ] && echo 0 || echo 1)" \
    "the private key is mode 0600"
check "$(grep -q '"release_id": "R1"' "$STATE/state/applied.json" && echo 0 || echo 1)" \
    "the applied state records R1"

# ========================================================== 2. idempotency
section "2. idempotency (a second cycle must do nothing)"

OUT="$(run_agent 2>&1)"; RC=$?
check "$([ "$RC" -eq 0 ] && echo 0 || echo 1)" "the agent exits successfully"
check "$(printf '%s' "$OUT" | grep -q 'release_unchanged' && echo 0 || echo 1)" \
    "the agent reports release_unchanged"
check "$(printf '%s' "$OUT" | grep -q 'release_applied' && echo 1 || echo 0)" \
    "the agent did NOT reload"

# ===================================================== 3. missing certificate
section "3. a configuration referencing a certificate that is not published"

write_conf "$BUCKET/conf/team1.fqdn.com.conf" "missing-cert" "*.team1.fqdn.com"
write_manifest "R2-broken" "certs/team1-wildcard.cer.en" "certs/team1-wildcard.key.en" \
    '"server_names": ["*.team1.fqdn.com"],'

OUT="$(run_agent 2>&1)"; RC=$?
printf '%s\n' "$OUT" | grep -E 'release_rejected|reason' | sed 's/^/    /'

check "$([ "$RC" -ne 0 ] && echo 0 || echo 1)" "the agent exits with an error"
check "$(printf '%s' "$OUT" | grep -q 'missing_certificate' && echo 0 || echo 1)" \
    "the release is rejected with reason=missing_certificate"
check "$([ "$(current_target)" = "releases/R1" ] && echo 0 || echo 1)" \
    "the live release is still R1"

# ======================================================== 4. SAN mismatch
section "4. a certificate that does not cover the server_name"

write_conf "$BUCKET/conf/team1.fqdn.com.conf" "team1-wildcard" "*.team2.fqdn.com"
write_manifest "R3-san" "certs/team1-wildcard.cer.en" "certs/team1-wildcard.key.en" \
    ''

OUT="$(run_agent 2>&1)"; RC=$?
printf '%s\n' "$OUT" | grep -E 'release_rejected' | sed 's/^/    /'

check "$([ "$RC" -ne 0 ] && echo 0 || echo 1)" "the agent exits with an error"
check "$(printf '%s' "$OUT" | grep -q 'certificate_san_mismatch' && echo 0 || echo 1)" \
    "the release is rejected with reason=certificate_san_mismatch"
check "$([ "$(current_target)" = "releases/R1" ] && echo 0 || echo 1)" \
    "the live release is still R1"

# ==================================================== 5. cert/key mismatch
section "5. a certificate that does not match the private key"

make_cert "$WORK/team2-wildcard" "*.team2.fqdn.com"
fake_encrypt "$WORK/team2-wildcard.cer" "$BUCKET/certs/team2-wildcard.cer.en"
fake_encrypt "$WORK/team2-wildcard.key" "$BUCKET/certs/team2-wildcard.key.en"
write_conf "$BUCKET/conf/team1.fqdn.com.conf" "team1-wildcard" "*.team1.fqdn.com"
write_manifest "R4-mismatch" "certs/team1-wildcard.cer.en" "certs/team2-wildcard.key.en" \
    '"server_names": ["*.team1.fqdn.com"],'

OUT="$(run_agent 2>&1)"; RC=$?
printf '%s\n' "$OUT" | grep -E 'release_rejected' | sed 's/^/    /'

check "$([ "$RC" -ne 0 ] && echo 0 || echo 1)" "the agent exits with an error"
check "$(printf '%s' "$OUT" | grep -q 'cert_key_mismatch' && echo 0 || echo 1)" \
    "the release is rejected with reason=cert_key_mismatch"
check "$([ "$(current_target)" = "releases/R1" ] && echo 0 || echo 1)" \
    "the live release is still R1"

# ================================================ 6. certificate rotation
section "6. certificate rotation (a good release is applied atomically)"

make_cert "$WORK/team1-rotated" "*.team1.fqdn.com"
fake_encrypt "$WORK/team1-rotated.cer" "$BUCKET/certs/team1-wildcard.cer.en"
fake_encrypt "$WORK/team1-rotated.key" "$BUCKET/certs/team1-wildcard.key.en"
write_conf "$BUCKET/conf/team1.fqdn.com.conf" "team1-wildcard" "*.team1.fqdn.com"
write_manifest "R5-rotated" "certs/team1-wildcard.cer.en" "certs/team1-wildcard.key.en" \
    '"server_names": ["*.team1.fqdn.com"],'

OUT="$(run_agent 2>&1)"; RC=$?
printf '%s\n' "$OUT" | grep -E 'release_applied|release_link_switched' | sed 's/^/    /'

check "$([ "$RC" -eq 0 ] && echo 0 || echo 1)" "the agent exits successfully"
check "$([ "$(current_target)" = "releases/R5-rotated" ] && echo 0 || echo 1)" \
    "current -> releases/R5-rotated"
check "$(cmp -s "$WORK/team1-rotated.cer" "$RUNTIME/etc/pki/tls/certs/team1-wildcard.cer" && echo 0 || echo 1)" \
    "the rotated certificate is live"
check "$(grep -q '"release_id": "R5-rotated"' "$STATE/state/applied.json" && echo 0 || echo 1)" \
    "the applied state records R5-rotated"

# ============================================================== 7. dry run
section "7. dry run does not change anything"

write_conf "$BUCKET/conf/team1.fqdn.com.conf" "missing-cert" "*.team1.fqdn.com"
write_manifest "R6-dryrun" "certs/team1-wildcard.cer.en" "certs/team1-wildcard.key.en" \
    '"server_names": ["*.team1.fqdn.com"],'

OUT="$(run_agent --dry-run 2>&1)"; RC=$?
check "$([ "$RC" -ne 0 ] && echo 0 || echo 1)" "the agent reports a failure"
check "$([ "$(current_target)" = "releases/R5-rotated" ] && echo 0 || echo 1)" \
    "the live release is untouched"

# ============================================================ 8. legacy mode
section "8. legacy mode (no manifest in the bucket)"

LEGACY_BUCKET="$WORK/legacy-bucket"
LEGACY_RUNTIME="$WORK/legacy-runtime"
rm -rf "$LEGACY_BUCKET" "$LEGACY_RUNTIME"
mkdir -p "$LEGACY_BUCKET/conf" "$LEGACY_RUNTIME/etc/nginx/conf.d" "$LEGACY_RUNTIME/etc/pki/tls"

# the legacy layout keeps the ciphertexts at the root of the bucket
fake_encrypt "$WORK/team1-rotated.cer" "$LEGACY_BUCKET/team1-wildcard.cer.en"
fake_encrypt "$WORK/team1-rotated.key" "$LEGACY_BUCKET/team1-wildcard.key.en"
write_conf "$LEGACY_BUCKET/conf/team1.fqdn.com.conf" "team1-wildcard" "*.team1.fqdn.com"

LEGACY_OUT="$(
    NGX_STUB_TEAMS_DIR="$LEGACY_RUNTIME/etc/nginx/conf.d/teams" \
    NGX_STUB_CERTS_DIR="$LEGACY_RUNTIME/etc/pki/tls/certs" \
    NGX_STUB_KEYS_DIR="$LEGACY_RUNTIME/etc/pki/tls/private" \
    python3 "$ROOT/agent/nginx_dynamic_agent.py" \
        --bucket "$LEGACY_BUCKET" \
        --bucket-backend file \
        --kms-backend plain \
        --allow-plaintext-backend \
        --default-kms-key "projects/test/locations/global/keyRings/test/cryptoKeys/test" \
        --runtime-root "$LEGACY_RUNTIME" \
        --nginx-bin "$STUB/nginx" \
        --nginx-conf /etc/nginx/nginx.conf \
        --once --log-level info 2>&1
)"
LEGACY_RC=$?
printf '%s\n' "$LEGACY_OUT" | grep -E 'manifest_missing_legacy_mode|release_applied' | sed 's/^/    /'

check "$([ "$LEGACY_RC" -eq 0 ] && echo 0 || echo 1)" "the agent exits successfully"
check "$(printf '%s' "$LEGACY_OUT" | grep -q 'manifest_missing_legacy_mode' && echo 0 || echo 1)" \
    "the agent falls back to legacy mode"
check "$([ -f "$LEGACY_RUNTIME/etc/pki/tls/certs/team1-wildcard.cer" ] && echo 0 || echo 1)" \
    "the certificate is decrypted and published"
check "$(cmp -s "$WORK/team1-rotated.cer" "$LEGACY_RUNTIME/etc/pki/tls/certs/team1-wildcard.cer" && echo 0 || echo 1)" \
    "the decrypted certificate matches the original"

# ================================================================== summary
printf '\n\033[1msummary\033[0m: %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
exit 0
