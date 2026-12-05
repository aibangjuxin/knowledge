#!/usr/bin/env bash
# ============================================================
# Publish a release to the GCS bucket.
#
#   bash bucket/upload-release.sh \
#       --bucket gs://clienta-env-region-nginx \
#       --conf-dir  ./conf \
#       --cert-dir  ./certs \
#       --kms-key   projects/P/locations/L/keyRings/R/cryptoKeys/K
#
# What it does:
#   1. uploads every *.conf in --conf-dir   to  gs://bucket/conf/<name>
#   2. encrypts every *.cer / *.key in --cert-dir with KMS
#      and uploads the ciphertext to          gs://bucket/certs/<name>.en
#   3. writes gs://bucket/release-manifest.json describing the release
#
# The manifest is the contract between the configuration plane and the
# certificate plane (see docs/02-decoupling-design.md).
#
# NOTE: the certificate file names must match what the nginx snippets
# reference, e.g. /etc/pki/tls/certs/team1-wildcard.cer  <->
#       certs/team1-wildcard.cer.en
# ============================================================
set -euo pipefail

BUCKET=""
CONF_DIR=""
CERT_DIR=""
KMS_KEY=""
CERT_PREFIX="certs/"
CONF_PREFIX="conf/"
MANIFEST_OBJECT="release-manifest.json"
DRY_RUN=0
RELEASE_ID=""

usage() {
    cat <<'EOF'
usage: upload-release.sh --bucket gs://BUCKET --conf-dir DIR --cert-dir DIR \
                          --kms-key KEY [--cert-prefix certs/] [--conf-prefix conf/] \
                          [--manifest-object release-manifest.json] \
                          [--release-id ID] [--dry-run]
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --bucket)          BUCKET="$2"; shift 2;;
        --conf-dir)        CONF_DIR="$2"; shift 2;;
        --cert-dir)        CERT_DIR="$2"; shift 2;;
        --kms-key)         KMS_KEY="$2"; shift 2;;
        --cert-prefix)     CERT_PREFIX="$2"; shift 2;;
        --conf-prefix)     CONF_PREFIX="$2"; shift 2;;
        --manifest-object) MANIFEST_OBJECT="$2"; shift 2;;
        --release-id)      RELEASE_ID="$2"; shift 2;;
        --dry-run)         DRY_RUN=1; shift;;
        -h|--help)         usage; exit 0;;
        *) echo "unknown argument: $1" >&2; usage; exit 2;;
    esac
done

if [ -z "$BUCKET" ] || [ -z "$CONF_DIR" ] || [ -z "$CERT_DIR" ] || [ -z "$KMS_KEY" ]; then
    usage
    exit 2
fi

if [ -z "$RELEASE_ID" ]; then
    RELEASE_ID="R$(date -u +%Y%m%dT%H%M%SZ)-$(head -c 3 /dev/urandom | od -An -tx1 | tr -d ' \n')"
fi

TMPDIR_PUB="$(mktemp -d)"
trap 'rm -rf "$TMPDIR_PUB"' EXIT

sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        shasum -a 256 "$1" | awk '{print $1}'
    fi
}

upload() {
    if [ "$DRY_RUN" = "1" ]; then
        echo "  [dry-run] would upload $1 -> $2"
        return 0
    fi
    if command -v gcloud >/dev/null 2>&1; then
        gcloud storage cp "$1" "$2" --quiet
    else
        gsutil -q cp "$1" "$2"
    fi
}

echo "==> publishing release $RELEASE_ID to $BUCKET"

# ---------------------------------------------------------------- 1. configs
CONF_ENTRIES=""

for conf in "$CONF_DIR"/*.conf; do
    [ -e "$conf" ] || continue
    name="$(basename "$conf")"
    digest="$(sha256_of "$conf")"
    upload "$conf" "$BUCKET/$CONF_PREFIX$name"
    echo "  conf  $name  (sha256 ${digest:0:12})"
    team="${name%.conf}"
    CONF_ENTRIES="$CONF_ENTRIES$team|$CONF_PREFIX$name|$digest"$''\n'
done

if [ -z "$CONF_ENTRIES" ]; then
    echo "no *.conf found in $CONF_DIR" >&2
    exit 1
fi

# --------------------------------------------------- 2. certificates (KMS)
CERT_ENTRIES=""

for cert in "$CERT_DIR"/*.cer "$CERT_DIR"/*.key; do
    [ -e "$cert" ] || continue
    name="$(basename "$cert")"
    cipher="$TMPDIR_PUB/$name.en"

    if [ "$DRY_RUN" = "1" ]; then
        echo "  [dry-run] would encrypt $name with $KMS_KEY"
        cipher="$cert"
    else
        gcloud kms encrypt \
            --plaintext-file="$cert" \
            --ciphertext-file="$cipher" \
            --key="$(echo "$KMS_KEY" | awk -F/ '{print $NF}')" \
            --keyring="$(echo "$KMS_KEY" | awk -F/ '{print $(NF-1)}')" \
            --location="$(echo "$KMS_KEY" | awk -F/ '{print $(NF-2)}')" \
            --project="$(echo "$KMS_KEY" | awk -F/ '{print $2}')" \
            --quiet
    fi

    digest="$(sha256_of "$cert")"
    upload "$cipher" "$BUCKET/$CERT_PREFIX$name.en"
    echo "  cert  $name  -> $CERT_PREFIX$name.en  (plaintext sha256 ${digest:0:12})"
    CERT_ENTRIES="$CERT_ENTRIES$name|$CERT_PREFIX$name.en|$digest"$''\n'
done

# ------------------------------------------------------- 3. the manifest
MANIFEST="$TMPDIR_PUB/$MANIFEST_OBJECT"
{
    printf '{\n'
    printf '  "schema_version": 1,\n'
    printf '  "release_id": "%s",\n' "$RELEASE_ID"
    printf '  "created_at": "%s",\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf '  "teams": {\n'
    first=1
    while IFS='|' read -r team conf_obj conf_sha; do
        [ -n "$team" ] || continue
        [ $first -eq 1 ] || printf ',\n'
        first=0
        printf '    "%s": {\n' "$team"
        printf '      "config_object": "%s",\n' "$conf_obj"
        printf '      "config_sha256": "%s",\n' "$conf_sha"

        cert_base=""; cert_obj=""; cert_sha=""
        key_base="";  key_obj="";  key_sha=""
        while IFS='|' read -r cname cobj csha; do
            [ -n "$cname" ] || continue
            case "$cname" in
                *.cer) cert_base="$cname"; cert_obj="$cobj"; cert_sha="$csha";;
                *.key) key_base="$cname";  key_obj="$cobj";  key_sha="$csha";;
            esac
        done <<< "$CERT_ENTRIES"

        printf '      "certificate": {\n'
        printf '        "name": "%s",\n' "${cert_base%.cer}"
        printf '        "cert_object": "%s",\n' "$cert_obj"
        printf '        "key_object": "%s",\n' "$key_obj"
        printf '        "cert_sha256": "%s",\n' "$cert_sha"
        printf '        "key_sha256": "%s",\n' "$key_sha"
        printf '        "kms_key": "%s"\n' "$KMS_KEY"
        printf '      }\n'
        printf '    }'
    done <<< "$CONF_ENTRIES"
    printf '\n  }\n'
    printf '}\n'
} > "$MANIFEST"

echo "==> manifest"
cat "$MANIFEST"
upload "$MANIFEST" "$BUCKET/$MANIFEST_OBJECT"

echo
echo "==> done. Instances will pick it up within the poll interval."
echo "    verify with: gcloud storage cat $BUCKET/$MANIFEST_OBJECT | jq -r .release_id"
