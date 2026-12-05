#!/usr/bin/env bash
# Decrypt flat certificate objects from gs://<bucket>/cert/ into a local
# directory. This script deliberately does not run nginx -t or reload nginx.

set -Eeuo pipefail
umask 077

SCRIPT_NAME="$(basename "$0")"
readonly SCRIPT_NAME

BUCKET_URI=""
CERT_PREFIX="cert/"
KMS_KEY=""
OUTPUT_DIR="/etc/pki/tls/certs"
STATE_DIR="/var/lib/nginx-cert-decrypt"
GCLOUD_BIN="gcloud"
DRY_RUN=0
FORCE=0

WORK_DIR=""
DRY_RUN_FILES=()
PAIRS_SEEN=0
PAIRS_UPDATED=0
PAIRS_SKIPPED=0
PAIRS_FAILED=0
KMS_CALLS=0

usage() {
	cat <<'EOF'
Usage:
  decrypt-bucket-certs.sh \
    --bucket gs://BUCKET \
    --kms-key projects/P/locations/L/keyRings/R/cryptoKeys/K \
    [options]

Required:
  --bucket URI          Bucket URI, for example gs://example-bucket
  --kms-key NAME        Cloud KMS CryptoKey resource name

Options:
  --prefix PREFIX       Flat object prefix (default: cert/)
  --output-dir DIR      Plaintext destination (default: /etc/pki/tls/certs)
  --state-dir DIR       Generation/hash state (default: /var/lib/nginx-cert-decrypt)
  --gcloud-bin PATH     gcloud executable (default: gcloud)
  --force               Decrypt every complete pair again
  --dry-run             Show work without downloading, decrypting, or writing
  -h, --help            Show this help

Expected objects directly below the prefix:
  <NAME>.cer.en
  <NAME>.key.en

The script does not run nginx -t, reload nginx, or remove local certificates
that no longer exist in the bucket.
EOF
}

log() {
	printf '%s %s: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$SCRIPT_NAME" "$*"
}

warn() {
	log "WARN $*" >&2
}

die() {
	log "ERROR $*" >&2
	exit 2
}

on_error() {
	local line="$1"
	local command="$2"
	local status="$3"
	log "ERROR unexpected failure at line ${line}: ${command} (exit ${status})" >&2
}
trap 'on_error "$LINENO" "$BASH_COMMAND" "$?"' ERR

cleanup() {
	if [[ -n "$WORK_DIR" && -d "$WORK_DIR" ]]; then
		rm -rf -- "$WORK_DIR"
	fi
	if [[ "${#DRY_RUN_FILES[@]}" -gt 0 ]]; then
		rm -f -- "${DRY_RUN_FILES[@]}"
	fi
}
trap cleanup EXIT

require_value() {
	local option="$1"
	local value="${2:-}"
	[[ -n "$value" ]] || die "$option requires a value"
}

parse_args() {
	while [[ $# -gt 0 ]]; do
		case "$1" in
		--bucket)
			require_value "$1" "${2:-}"
			BUCKET_URI="$2"
			shift 2
			;;
		--bucket=*)
			BUCKET_URI="${1#*=}"
			shift
			;;
		--prefix)
			require_value "$1" "${2:-}"
			CERT_PREFIX="$2"
			shift 2
			;;
		--prefix=*)
			CERT_PREFIX="${1#*=}"
			shift
			;;
		--kms-key)
			require_value "$1" "${2:-}"
			KMS_KEY="$2"
			shift 2
			;;
		--kms-key=*)
			KMS_KEY="${1#*=}"
			shift
			;;
		--output-dir)
			require_value "$1" "${2:-}"
			OUTPUT_DIR="$2"
			shift 2
			;;
		--output-dir=*)
			OUTPUT_DIR="${1#*=}"
			shift
			;;
		--state-dir)
			require_value "$1" "${2:-}"
			STATE_DIR="$2"
			shift 2
			;;
		--state-dir=*)
			STATE_DIR="${1#*=}"
			shift
			;;
		--gcloud-bin)
			require_value "$1" "${2:-}"
			GCLOUD_BIN="$2"
			shift 2
			;;
		--gcloud-bin=*)
			GCLOUD_BIN="${1#*=}"
			shift
			;;
		--force)
			FORCE=1
			shift
			;;
		--dry-run)
			DRY_RUN=1
			shift
			;;
		-h | --help)
			usage
			exit 0
			;;
		*)
			die "unknown argument: $1"
			;;
		esac
	done
}

sha256_file() {
	local file="$1"
	if command -v sha256sum >/dev/null 2>&1; then
		sha256sum "$file" | awk '{print $1}'
	elif command -v shasum >/dev/null 2>&1; then
		shasum -a 256 "$file" | awk '{print $1}'
	else
		die "sha256sum or shasum is required"
	fi
}

sha256_stdin() {
	if command -v sha256sum >/dev/null 2>&1; then
		sha256sum | awk '{print $1}'
	elif command -v shasum >/dev/null 2>&1; then
		shasum -a 256 | awk '{print $1}'
	else
		die "sha256sum or shasum is required"
	fi
}

validate_config() {
	[[ -n "$BUCKET_URI" ]] || die "--bucket is required"
	[[ -n "$KMS_KEY" ]] || die "--kms-key is required"
	[[ "$BUCKET_URI" =~ ^gs://[a-z0-9][a-z0-9._-]{1,61}[a-z0-9]$ ]] ||
		die "--bucket must be a bucket URI such as gs://example-bucket"
	[[ "$KMS_KEY" =~ ^projects/[^/]+/locations/[^/]+/keyRings/[^/]+/cryptoKeys/[^/]+$ ]] ||
		die "--kms-key must name a CryptoKey, not a CryptoKeyVersion"
	[[ "$CERT_PREFIX" != /* ]] || die "--prefix must be relative to the bucket"
	[[ "$CERT_PREFIX" != *[[:space:]]* ]] || die "--prefix must not contain whitespace"
	[[ "$CERT_PREFIX" == */ ]] || CERT_PREFIX="${CERT_PREFIX}/"
	[[ "$OUTPUT_DIR" == /* ]] || die "--output-dir must be absolute"
	[[ "$STATE_DIR" == /* ]] || die "--state-dir must be absolute"
	[[ "$OUTPUT_DIR" != "$STATE_DIR" ]] || die "--output-dir and --state-dir must differ"

	command -v "$GCLOUD_BIN" >/dev/null 2>&1 || die "gcloud executable not found: $GCLOUD_BIN"
	command -v jq >/dev/null 2>&1 || die "jq is required"
	if [[ "$DRY_RUN" -eq 0 ]]; then
		command -v openssl >/dev/null 2>&1 || die "openssl is required"
		command -v flock >/dev/null 2>&1 || die "flock is required"
		command -v install >/dev/null 2>&1 || die "install is required"
	fi
}

parse_kms_key() {
	local remainder
	remainder="${KMS_KEY#projects/}"
	KMS_PROJECT="${remainder%%/*}"
	remainder="${remainder#*/locations/}"
	KMS_LOCATION="${remainder%%/*}"
	remainder="${remainder#*/keyRings/}"
	KMS_KEYRING="${remainder%%/*}"
	remainder="${remainder#*/cryptoKeys/}"
	KMS_KEY_NAME="$remainder"

	[[ -n "$KMS_PROJECT" && -n "$KMS_LOCATION" && -n "$KMS_KEYRING" && -n "$KMS_KEY_NAME" ]] ||
		die "cannot parse --kms-key: $KMS_KEY"
}

write_state() {
	local file="$1"
	local value="$2"
	local tmp="${file}.tmp.$$"

	if ! printf '%s\n' "$value" >"$tmp"; then
		return 1
	fi
	if ! chmod 0600 "$tmp"; then
		rm -f -- "$tmp"
		return 1
	fi
	if ! mv -f -- "$tmp" "$file"; then
		rm -f -- "$tmp"
		return 1
	fi
}

state_matches() {
	local generation="$1"
	local generation_file="$2"
	local sha_file="$3"
	local output_file="$4"
	local recorded_generation=""
	local recorded_sha=""
	local current_sha=""

	[[ "$FORCE" -eq 0 ]] || return 1
	[[ -f "$generation_file" && -f "$sha_file" ]] || return 1
	[[ -f "$output_file" && ! -L "$output_file" ]] || return 1

	IFS= read -r recorded_generation <"$generation_file" || true
	IFS= read -r recorded_sha <"$sha_file" || true
	[[ "$recorded_generation" == "$generation" ]] || return 1

	if ! current_sha="$(sha256_file "$output_file")"; then
		return 1
	fi
	[[ "$recorded_sha" == "$current_sha" ]]
}

download_ciphertext() {
	local object="$1"
	local generation="$2"
	local destination="$3"
	local source_uri="${BUCKET_URI}/${object}#${generation}"

	if ! "$GCLOUD_BIN" storage cp --quiet "$source_uri" "$destination"; then
		warn "download failed: $source_uri"
		return 1
	fi
	[[ -s "$destination" ]] || {
		warn "downloaded ciphertext is empty: $source_uri"
		return 1
	}
}

decrypt_ciphertext() {
	local ciphertext="$1"
	local plaintext="$2"
	local object="$3"

	if ! "$GCLOUD_BIN" kms decrypt \
		--ciphertext-file="$ciphertext" \
		--plaintext-file="$plaintext" \
		--key="$KMS_KEY_NAME" \
		--keyring="$KMS_KEYRING" \
		--location="$KMS_LOCATION" \
		--project="$KMS_PROJECT" \
		--quiet; then
		warn "KMS decrypt failed: $object"
		return 1
	fi
	KMS_CALLS=$((KMS_CALLS + 1))
	[[ -s "$plaintext" ]] || {
		warn "decrypted plaintext is empty: $object"
		return 1
	}
}

public_key_hash() {
	local kind="$1"
	local file="$2"

	case "$kind" in
	certificate)
		openssl x509 -in "$file" -noout -pubkey 2>/dev/null |
			openssl pkey -pubin -outform DER 2>/dev/null |
			sha256_stdin
		;;
	private-key)
		openssl pkey -in "$file" -passin pass: -pubout -outform DER 2>/dev/null |
			sha256_stdin
		;;
	*)
		return 1
		;;
	esac
}

verify_pair() {
	local certificate="$1"
	local private_key="$2"
	local certificate_hash=""
	local private_key_hash=""

	if ! certificate_hash="$(public_key_hash certificate "$certificate")"; then
		warn "certificate is not a parseable PEM X.509 certificate: $certificate"
		return 1
	fi
	if ! private_key_hash="$(public_key_hash private-key "$private_key")"; then
		warn "private key is not a parseable unencrypted PEM key: $private_key"
		return 1
	fi
	if [[ "$certificate_hash" != "$private_key_hash" ]]; then
		warn "certificate and private key do not match"
		return 1
	fi
}

publish_pair() {
	local staged_certificate="$1"
	local staged_private_key="$2"
	local output_certificate="$3"
	local output_private_key="$4"
	local backup_certificate="$5"
	local certificate_tmp="${output_certificate}.tmp.$$"
	local private_key_tmp="${output_private_key}.tmp.$$"

	if ! install -m 0644 "$staged_certificate" "$certificate_tmp"; then
		warn "cannot stage certificate: $output_certificate"
		return 1
	fi
	if ! install -m 0600 "$staged_private_key" "$private_key_tmp"; then
		rm -f -- "$certificate_tmp" "$private_key_tmp"
		warn "cannot stage private key: $output_private_key"
		return 1
	fi

	if [[ -f "$output_certificate" && ! -L "$output_certificate" ]]; then
		if ! cp -p "$output_certificate" "$backup_certificate"; then
			rm -f -- "$certificate_tmp" "$private_key_tmp"
			warn "cannot back up the previous certificate: $output_certificate"
			return 1
		fi
	fi

	if ! mv -f -- "$certificate_tmp" "$output_certificate"; then
		rm -f -- "$private_key_tmp"
		warn "certificate publish failed: $output_certificate"
		return 1
	fi
	if ! mv -f -- "$private_key_tmp" "$output_private_key"; then
		if [[ -f "$backup_certificate" ]]; then
			if ! mv -f -- "$backup_certificate" "$output_certificate"; then
				warn "certificate rollback failed: $output_certificate"
			fi
		else
			rm -f -- "$output_certificate"
		fi
		warn "private key publish failed; restored the previous certificate"
		return 1
	fi
}

process_pair() {
	local name="$1"
	local certificate_object="${CERT_PREFIX}${name}.cer.en"
	local private_key_object="${CERT_PREFIX}${name}.key.en"
	local certificate_generation="${CERT_GEN[$name]}"
	local private_key_generation="${KEY_GEN[$name]}"
	local output_certificate="${OUTPUT_DIR}/${name}.cer"
	local output_private_key="${OUTPUT_DIR}/${name}.key"
	local certificate_generation_file="${STATE_DIR}/${name}.cer.generation"
	local private_key_generation_file="${STATE_DIR}/${name}.key.generation"
	local certificate_sha_file="${STATE_DIR}/${name}.cer.sha256"
	local private_key_sha_file="${STATE_DIR}/${name}.key.sha256"
	local staged_certificate="${WORK_DIR}/${name}.cer"
	local staged_private_key="${WORK_DIR}/${name}.key"
	local backup_certificate="${WORK_DIR}/${name}.cer.previous"
	local certificate_current=0
	local private_key_current=0
	local certificate_sha=""
	local private_key_sha=""

	if state_matches \
		"$certificate_generation" \
		"$certificate_generation_file" \
		"$certificate_sha_file" \
		"$output_certificate"; then
		certificate_current=1
	fi
	if state_matches \
		"$private_key_generation" \
		"$private_key_generation_file" \
		"$private_key_sha_file" \
		"$output_private_key"; then
		private_key_current=1
	fi

	if [[ "$certificate_current" -eq 1 && "$private_key_current" -eq 1 ]]; then
		PAIRS_SKIPPED=$((PAIRS_SKIPPED + 1))
		log "skip $name (generation and local hashes are current)"
		return 0
	fi

	if [[ "$DRY_RUN" -eq 1 ]]; then
		PAIRS_UPDATED=$((PAIRS_UPDATED + 1))
		log "would update $name (cert generation $certificate_generation, key generation $private_key_generation)"
		return 0
	fi

	if [[ "$certificate_current" -eq 1 ]]; then
		if ! cp -p "$output_certificate" "$staged_certificate"; then
			warn "cannot stage the current certificate for $name"
			return 1
		fi
	else
		if ! download_ciphertext \
			"$certificate_object" "$certificate_generation" "${staged_certificate}.en"; then
			return 1
		fi
		if ! decrypt_ciphertext \
			"${staged_certificate}.en" "$staged_certificate" "$certificate_object"; then
			return 1
		fi
	fi

	if [[ "$private_key_current" -eq 1 ]]; then
		if ! cp -p "$output_private_key" "$staged_private_key"; then
			warn "cannot stage the current private key for $name"
			return 1
		fi
	else
		if ! download_ciphertext \
			"$private_key_object" "$private_key_generation" "${staged_private_key}.en"; then
			return 1
		fi
		if ! decrypt_ciphertext \
			"${staged_private_key}.en" "$staged_private_key" "$private_key_object"; then
			return 1
		fi
	fi

	if ! verify_pair "$staged_certificate" "$staged_private_key"; then
		warn "kept the previous local pair for $name"
		return 1
	fi

	if ! certificate_sha="$(sha256_file "$staged_certificate")"; then
		warn "cannot hash the staged certificate for $name"
		return 1
	fi
	if ! private_key_sha="$(sha256_file "$staged_private_key")"; then
		warn "cannot hash the staged private key for $name"
		return 1
	fi

	if ! publish_pair \
		"$staged_certificate" \
		"$staged_private_key" \
		"$output_certificate" \
		"$output_private_key" \
		"$backup_certificate"; then
		return 1
	fi

	if ! write_state "$certificate_generation_file" "$certificate_generation" ||
		! write_state "$private_key_generation_file" "$private_key_generation" ||
		! write_state "$certificate_sha_file" "$certificate_sha" ||
		! write_state "$private_key_sha_file" "$private_key_sha"; then
		warn "published $name but could not persist all state; the next run will retry"
		return 1
	fi

	PAIRS_UPDATED=$((PAIRS_UPDATED + 1))
	log "updated $name"
}

load_object_metadata() {
	local listing_file="$1"
	local metadata_file="$2"
	local object_name=""
	local generation=""
	local relative_name=""
	local ignored_nested=0

	: >"$metadata_file"
	if [[ ! -s "$listing_file" ]]; then
		return 0
	fi

	if ! jq -e 'type == "array"' "$listing_file" >/dev/null 2>&1; then
		die "gcloud storage ls --json did not return a JSON array"
	fi

	while IFS=$'\t' read -r object_name generation; do
		[[ -n "$object_name" && -n "$generation" ]] || continue
		[[ "$generation" =~ ^[0-9]+$ ]] || {
			warn "ignored object with invalid generation: $object_name"
			continue
		}

		object_name="${object_name#${BUCKET_URI}/}"
		object_name="${object_name#gs://}"
		case "$object_name" in
		"${CERT_PREFIX}"*) relative_name="${object_name#"${CERT_PREFIX}"}" ;;
		*) continue ;;
		esac

		if [[ "$relative_name" == */* ]]; then
			ignored_nested=$((ignored_nested + 1))
			continue
		fi
		case "$relative_name" in
		*.cer.en | *.key.en) ;;
		*) continue ;;
		esac
		printf '%s\t%s\n' "$relative_name" "$generation" >>"$metadata_file"
	done < <(
		jq -r '
            .[]
            | select(.name != null and .generation != null)
            | [.name, (.generation | tostring)]
            | @tsv
        ' "$listing_file"
	)

	if [[ "$ignored_nested" -gt 0 ]]; then
		warn "ignored $ignored_nested encrypted object(s) below nested directories; only $CERT_PREFIX is in scope"
	fi
}

main() {
	local listing_file=""
	local metadata_file=""
	local object_name=""
	local generation=""
	local name=""
	local invalid_objects=0

	parse_args "$@"
	validate_config
	parse_kms_key

	if [[ "$DRY_RUN" -eq 0 ]]; then
		install -d -m 0700 "$STATE_DIR"
		install -d -m 0755 "$OUTPUT_DIR"
		exec 9>"${STATE_DIR}/decrypt.lock"
		if ! flock -n 9; then
			die "another decryption run holds ${STATE_DIR}/decrypt.lock"
		fi
		WORK_DIR="$(mktemp -d "${OUTPUT_DIR}/.cert-decrypt.XXXXXXXX")"
		chmod 0700 "$WORK_DIR"
	else
		listing_file="$(mktemp)"
		metadata_file="$(mktemp)"
		DRY_RUN_FILES=("$listing_file" "$metadata_file")
	fi

	if [[ "$DRY_RUN" -eq 0 ]]; then
		listing_file="${WORK_DIR}/objects.json"
		metadata_file="${WORK_DIR}/objects.tsv"
	fi

	log "listing ${BUCKET_URI}/${CERT_PREFIX}"
	if ! "$GCLOUD_BIN" storage ls --json "${BUCKET_URI}/${CERT_PREFIX}" >"$listing_file"; then
		die "cannot list ${BUCKET_URI}/${CERT_PREFIX}"
	fi
	load_object_metadata "$listing_file" "$metadata_file"

	declare -A CERT_GEN=()
	declare -A KEY_GEN=()

	while IFS=$'\t' read -r object_name generation; do
		[[ -n "$object_name" ]] || continue
		case "$object_name" in
		*.cer.en)
			name="${object_name%.cer.en}"
			if [[ ! "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
				warn "unsafe certificate object name: $object_name"
				invalid_objects=$((invalid_objects + 1))
				continue
			fi
			CERT_GEN["$name"]="$generation"
			;;
		*.key.en)
			name="${object_name%.key.en}"
			if [[ ! "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
				warn "unsafe private key object name: $object_name"
				invalid_objects=$((invalid_objects + 1))
				continue
			fi
			KEY_GEN["$name"]="$generation"
			;;
		esac
	done <"$metadata_file"

	while IFS= read -r name; do
		[[ -n "$name" ]] || continue
		PAIRS_SEEN=$((PAIRS_SEEN + 1))
		if [[ -z "${KEY_GEN[$name]+present}" ]]; then
			PAIRS_FAILED=$((PAIRS_FAILED + 1))
			warn "missing private key object for $name"
			continue
		fi
		if process_pair "$name"; then
			:
		else
			PAIRS_FAILED=$((PAIRS_FAILED + 1))
			warn "failed $name; other certificate pairs will continue"
		fi
	done < <(printf '%s\n' "${!CERT_GEN[@]}" | sort)

	while IFS= read -r name; do
		[[ -n "$name" ]] || continue
		if [[ -z "${CERT_GEN[$name]+present}" ]]; then
			PAIRS_FAILED=$((PAIRS_FAILED + 1))
			warn "missing certificate object for $name"
		fi
	done < <(printf '%s\n' "${!KEY_GEN[@]}" | sort)

	if [[ "$invalid_objects" -gt 0 ]]; then
		PAIRS_FAILED=$((PAIRS_FAILED + invalid_objects))
	fi

	if [[ "$PAIRS_SEEN" -eq 0 && "$invalid_objects" -eq 0 ]]; then
		warn "no certificate objects found directly below ${BUCKET_URI}/${CERT_PREFIX}"
	fi

	log "summary pairs_seen=$PAIRS_SEEN updated=$PAIRS_UPDATED skipped=$PAIRS_SKIPPED failed=$PAIRS_FAILED kms_calls=$KMS_CALLS dry_run=$DRY_RUN"

	if [[ "$PAIRS_FAILED" -gt 0 ]]; then
		exit 1
	fi
}

main "$@"
