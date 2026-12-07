#!/usr/bin/env bash
# Upload one local capture set to the private bucket, verify encryption,
# versioning, and checksums off-host, and only then mark it verified. Prunes
# local sets that carry a verified marker.
set -Eeuo pipefail
umask 077

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "${SCRIPT_DIR}/common.sh" ]; then
    # shellcheck source=common.sh
    . "${SCRIPT_DIR}/common.sh"
else
    # shellcheck disable=SC1091
    . "${SCRIPT_DIR}/<PROJECT_SLUG>-recovery-common.sh"
fi

require_root
require_tools aws docker flock jq sha256sum stat find
load_backup_env
take_lock
ensure_dirs

SET_DIR=""
DOWNLOAD_DIR=""

usage() {
    cat <<EOF
Usage: ${0##*/} --set <backup-set-directory>

Uploads and verifies exactly that set. Use the path printed by capture.
EOF
}

cleanup() {
    local status=$?
    if [ -n "$DOWNLOAD_DIR" ] && [ -d "$DOWNLOAD_DIR" ]; then
        rm -rf -- "$DOWNLOAD_DIR"
    fi
    exit "$status"
}

on_error() {
    local status=$?
    set +e
    trap - ERR
    recovery_failed "offsite" "off-site verification failed"
    exit "$status"
}

trap cleanup EXIT
trap on_error ERR

while [ "$#" -gt 0 ]; do
    case "$1" in
        --set) SET_DIR="${2:-}"; shift 2 ;;
        --help|-h) usage; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
done

[ -n "$SET_DIR" ] || die "--set is required"
[ -d "$SET_DIR" ] || die "backup set does not exist: ${SET_DIR}"
SET_DIR="$(cd "$SET_DIR" && pwd)"
case "$SET_DIR" in
    "${BACKUP_ROOT}"/*) : ;;
    *) die "backup set must live under ${BACKUP_ROOT}" ;;
esac

verify_checksums "$SET_DIR"

set_name="$(basename "$SET_DIR")"
remote_prefix="s3://${BACKUP_BUCKET}/${BACKUP_PREFIX}${set_name}"

log "uploading ${SET_DIR} to ${remote_prefix}"
shopt -s nullglob
artifacts=("${SET_DIR}"/*)
[ "${#artifacts[@]}" -gt 0 ] || die "backup set is empty"
for artifact in "${artifacts[@]}"; do
    key="${BACKUP_PREFIX}${set_name}/$(basename "$artifact")"
    aws s3 cp "$artifact" "s3://${BACKUP_BUCKET}/${key}" \
        --sse aws:kms \
        --sse-kms-key-id "$BACKUP_KMS_KEY_ARN" \
        --only-show-errors
    head="$(aws s3api head-object --bucket "$BACKUP_BUCKET" --key "$key")"
    if ! jq -e '.ServerSideEncryption == "aws:kms" and (.VersionId // "") != ""' <<<"$head" >/dev/null; then
        die "object ${key} is not SSE-KMS encrypted with a version ID"
    fi
    reported_key="$(jq -r '.SSEKMSKeyId // ""' <<<"$head")"
    expected_id="${BACKUP_KMS_KEY_ARN##*/}"
    if [[ "$reported_key" != "$BACKUP_KMS_KEY_ARN" && "$reported_key" != *"$expected_id"* ]]; then
        die "object ${key} was encrypted with an unexpected KMS key"
    fi
done

DOWNLOAD_DIR="$(mktemp -d)"
log "downloading the set back for verification"
aws s3 cp "${remote_prefix}/" "$DOWNLOAD_DIR" --recursive --only-show-errors
verify_checksums "$DOWNLOAD_DIR"

verified_file="${SET_DIR}/OFFSITE_VERIFIED"
{
    printf 'verified_at=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf 'remote=s3://%s/%s%s/\n' "$BACKUP_BUCKET" "$BACKUP_PREFIX" "$set_name"
} >"$verified_file"
chmod 0600 "$verified_file"
aws s3 cp "$verified_file" "s3://${BACKUP_BUCKET}/${BACKUP_PREFIX}${set_name}/OFFSITE_VERIFIED" \
    --sse aws:kms \
    --sse-kms-key-id "$BACKUP_KMS_KEY_ARN" \
    --only-show-errors >/dev/null

{
    printf 'set=%s\n' "$SET_DIR"
    printf 'completed_at=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf 'verified_offsite=true\n'
    printf 'remote=s3://%s/%s%s/\n' "$BACKUP_BUCKET" "$BACKUP_PREFIX" "$set_name"
} >"$SUCCESS_MARKER"
chmod 0600 "$SUCCESS_MARKER"

# Prune local sets older than the retention count, and only when they were
# verified off-host. Keep the most recent N directories.
mapfile -t sets < <(find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -name '20*' | sort)
if [ "${#sets[@]}" -gt "$BACKUP_RETAIN_SETS" ]; then
    remove_count=$((${#sets[@]} - BACKUP_RETAIN_SETS))
    for ((i = 0; i < remove_count; i++)); do
        candidate="${sets[$i]}"
        if [ -f "${candidate}/OFFSITE_VERIFIED" ]; then
            log "pruning verified local set ${candidate}"
            rm -rf -- "$candidate"
        else
            log "not pruning unverified local set ${candidate}"
        fi
    done
fi

metric "BackupCaptureFailed" 0
printf 'offsite: verified %s\n' "$SET_DIR"
