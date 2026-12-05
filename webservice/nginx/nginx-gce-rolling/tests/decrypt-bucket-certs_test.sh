#!/usr/bin/env bash
# Local smoke test for scripts/decrypt-bucket-certs.sh.
# It uses real OpenSSL key pairs and a fake gcloud command; no GCP access is
# required.

set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT/scripts/decrypt-bucket-certs.sh"
TMP_ROOT="$(mktemp -d)"
trap 'rm -rf -- "$TMP_ROOT"' EXIT

FAKE_GCLOUD="$TMP_ROOT/fake-gcloud"
FAKE_BIN="$TMP_ROOT/bin"
OBJECT_ROOT="$TMP_ROOT/objects"
LISTING_JSON="$TMP_ROOT/listing.json"
GCLOUD_LOG="$TMP_ROOT/gcloud.log"
OUTPUT_DIR="$TMP_ROOT/output"
STATE_DIR="$TMP_ROOT/state"
KMS_KEY="projects/example-project/locations/global/keyRings/example-ring/cryptoKeys/example-key"

mkdir -p "$FAKE_BIN" "$OBJECT_ROOT/cert" "$OUTPUT_DIR" "$STATE_DIR"
: >"$GCLOUD_LOG"

cat >"$FAKE_BIN/flock" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod 0755 "$FAKE_BIN/flock"
export PATH="$FAKE_BIN:$PATH"

cat >"$FAKE_GCLOUD" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

printf '%s\n' "$*" >> "$FAKE_GCLOUD_LOG"

if [[ "${1:-}" == "storage" && "${2:-}" == "ls" ]]; then
    cat "$FAKE_LISTING_JSON"
    exit 0
fi

if [[ "${1:-}" == "storage" && "${2:-}" == "cp" ]]; then
    source_uri="${@: -2:1}"
    destination="${@: -1}"
    object_and_generation="${source_uri#gs://example-bucket/}"
    cp "$FAKE_OBJECT_ROOT/$object_and_generation" "$destination"
    exit 0
fi

if [[ "${1:-}" == "kms" && "${2:-}" == "decrypt" ]]; then
    ciphertext=""
    plaintext=""
    for argument in "$@"; do
        case "$argument" in
            --ciphertext-file=*) ciphertext="${argument#*=}" ;;
            --plaintext-file=*) plaintext="${argument#*=}" ;;
        esac
    done
    [[ -n "$ciphertext" && -n "$plaintext" ]] || exit 3
    cp "$ciphertext" "$plaintext"
    exit 0
fi

echo "unsupported fake gcloud invocation: $*" >&2
exit 4
EOF
chmod 0755 "$FAKE_GCLOUD"

make_pair() {
	local name="$1"
	local certificate="$2"
	local private_key="$3"
	openssl req -x509 -newkey rsa:2048 -nodes \
		-keyout "$private_key" \
		-out "$certificate" \
		-days 30 \
		-subj "/CN=${name}" \
		>/dev/null 2>&1
}

write_listing() {
	jq -Rn '
        [inputs
        | split("\t")
        | select(length == 2)
        | {name: ("cert/" + .[0]), generation: .[1]}]
    ' "$TMP_ROOT/listing.tsv" >"$LISTING_JSON"
}

file_mode() {
	if stat -c '%a' "$1" >/dev/null 2>&1; then
		stat -c '%a' "$1"
	else
		stat -f '%Lp' "$1"
	fi
}

assert_equal() {
	local expected="$1"
	local actual="$2"
	local message="$3"
	if [[ "$expected" != "$actual" ]]; then
		printf 'FAIL: %s (expected=%s actual=%s)\n' "$message" "$expected" "$actual" >&2
		exit 1
	fi
	printf 'PASS: %s\n' "$message"
}

run_script() {
	FAKE_GCLOUD_LOG="$GCLOUD_LOG" \
		FAKE_LISTING_JSON="$LISTING_JSON" \
		FAKE_OBJECT_ROOT="$OBJECT_ROOT" \
		bash "$SCRIPT" \
		--bucket gs://example-bucket \
		--kms-key "$KMS_KEY" \
		--gcloud-bin "$FAKE_GCLOUD" \
		--output-dir "$OUTPUT_DIR" \
		--state-dir "$STATE_DIR" \
		"$@"
}

make_pair app1.example.com "$TMP_ROOT/app1.cer" "$TMP_ROOT/app1.key"
make_pair app2.example.com "$TMP_ROOT/app2.cer" "$TMP_ROOT/app2.key"

cp "$TMP_ROOT/app1.cer" "$OBJECT_ROOT/cert/app1.example.com.cer.en#1"
cp "$TMP_ROOT/app1.key" "$OBJECT_ROOT/cert/app1.example.com.key.en#1"
cp "$TMP_ROOT/app2.cer" "$OBJECT_ROOT/cert/app2.example.com.cer.en#1"
cp "$TMP_ROOT/app2.key" "$OBJECT_ROOT/cert/app2.example.com.key.en#1"
printf '%s\n' \
	$'app1.example.com.cer.en\t1' \
	$'app1.example.com.key.en\t1' \
	$'app2.example.com.cer.en\t1' \
	$'app2.example.com.key.en\t1' >"$TMP_ROOT/listing.tsv"
write_listing

first_run="$(run_script)"
printf '%s\n' "$first_run"
assert_equal "1" "$(grep -c 'summary pairs_seen=2 updated=2 skipped=0 failed=0 kms_calls=4' <<<"$first_run")" \
	"first run decrypts both pairs"
assert_equal "4" "$(grep -c '^kms decrypt ' "$GCLOUD_LOG")" \
	"first run makes four KMS calls"
assert_equal "644" "$(file_mode "$OUTPUT_DIR/app1.example.com.cer")" \
	"certificate mode is 644"
assert_equal "600" "$(file_mode "$OUTPUT_DIR/app1.example.com.key")" \
	"private key mode is 600"
cmp -s "$TMP_ROOT/app1.cer" "$OUTPUT_DIR/app1.example.com.cer"
cmp -s "$TMP_ROOT/app1.key" "$OUTPUT_DIR/app1.example.com.key"
printf 'PASS: decrypted plaintext matches the source pair\n'

second_run="$(run_script)"
printf '%s\n' "$second_run"
assert_equal "1" "$(grep -c 'summary pairs_seen=2 updated=0 skipped=2 failed=0 kms_calls=0' <<<"$second_run")" \
	"unchanged run skips both pairs"
assert_equal "4" "$(grep -c '^kms decrypt ' "$GCLOUD_LOG")" \
	"unchanged run makes no additional KMS calls"

make_pair app1.example.com "$TMP_ROOT/app1-rotated.cer" "$TMP_ROOT/app1-rotated.key"
cp "$TMP_ROOT/app1-rotated.cer" "$OBJECT_ROOT/cert/app1.example.com.cer.en#2"
cp "$TMP_ROOT/app1-rotated.key" "$OBJECT_ROOT/cert/app1.example.com.key.en#2"
printf '%s\n' \
	$'app1.example.com.cer.en\t2' \
	$'app1.example.com.key.en\t2' \
	$'app2.example.com.cer.en\t1' \
	$'app2.example.com.key.en\t1' >"$TMP_ROOT/listing.tsv"
write_listing

rotation_run="$(run_script)"
printf '%s\n' "$rotation_run"
assert_equal "1" "$(grep -c 'summary pairs_seen=2 updated=1 skipped=1 failed=0 kms_calls=2' <<<"$rotation_run")" \
	"rotation updates only the changed pair"
assert_equal "6" "$(grep -c '^kms decrypt ' "$GCLOUD_LOG")" \
	"rotation makes two additional KMS calls"
cmp -s "$TMP_ROOT/app1-rotated.cer" "$OUTPUT_DIR/app1.example.com.cer"
cmp -s "$TMP_ROOT/app1-rotated.key" "$OUTPUT_DIR/app1.example.com.key"
printf 'PASS: rotated plaintext replaces the previous pair\n'

cp "$OUTPUT_DIR/app1.example.com.cer" "$TMP_ROOT/app1.before-bad.cer"
cp "$OUTPUT_DIR/app1.example.com.key" "$TMP_ROOT/app1.before-bad.key"
cp "$TMP_ROOT/app2.cer" "$OBJECT_ROOT/cert/app1.example.com.cer.en#3"
cp "$TMP_ROOT/app1-rotated.key" "$OBJECT_ROOT/cert/app1.example.com.key.en#3"
printf '%s\n' \
	$'app1.example.com.cer.en\t3' \
	$'app1.example.com.key.en\t3' \
	$'app2.example.com.cer.en\t1' \
	$'app2.example.com.key.en\t1' >"$TMP_ROOT/listing.tsv"
write_listing

kms_calls_before_dry_run="$(grep -c '^kms decrypt ' "$GCLOUD_LOG")"
dry_run_output="$(run_script --dry-run)"
printf '%s\n' "$dry_run_output"
assert_equal "1" "$(grep -c 'summary pairs_seen=2 updated=1 skipped=1 failed=0 kms_calls=0 dry_run=1' <<<"$dry_run_output")" \
	"dry run reports the pending generation"
assert_equal "$kms_calls_before_dry_run" "$(grep -c '^kms decrypt ' "$GCLOUD_LOG")" \
	"dry run makes no KMS calls"
cmp -s "$TMP_ROOT/app1.before-bad.cer" "$OUTPUT_DIR/app1.example.com.cer"
cmp -s "$TMP_ROOT/app1.before-bad.key" "$OUTPUT_DIR/app1.example.com.key"
printf 'PASS: dry run leaves local plaintext unchanged\n'

set +e
bad_pair_run="$(run_script 2>&1)"
bad_pair_status=$?
set -e
printf '%s\n' "$bad_pair_run"
assert_equal "1" "$bad_pair_status" "mismatched pair returns exit status 1"
assert_equal "1" "$(grep -c 'certificate and private key do not match' <<<"$bad_pair_run")" \
	"mismatched pair is reported"
cmp -s "$TMP_ROOT/app1.before-bad.cer" "$OUTPUT_DIR/app1.example.com.cer"
cmp -s "$TMP_ROOT/app1.before-bad.key" "$OUTPUT_DIR/app1.example.com.key"
printf 'PASS: mismatched pair leaves the previous local pair untouched\n'

printf 'ALL TESTS PASSED\n'
