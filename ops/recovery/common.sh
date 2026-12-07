#!/usr/bin/env bash
# Shared helpers for the optional recovery module.
#
# Installed at /usr/local/lib/<slug>/recovery-common.sh and sourced by the
# capture, off-site, monitor, and restore-test scripts. <PROJECT_SLUG> is
# rendered by infra/bootstrap-host.sh.
set -Eeuo pipefail
umask 077

readonly PROJECT_SLUG="<PROJECT_SLUG>"
readonly HOST_ROOT="/opt/${PROJECT_SLUG}"
readonly COMPOSE_FILE="${HOST_ROOT}/compose.staging.yaml"
readonly ENV_FILE="${HOST_ROOT}/.env.staging"
readonly BACKUP_ENV="/etc/${PROJECT_SLUG}/backup.env"
readonly STATE_DIR="/var/lib/${PROJECT_SLUG}-backup"
readonly BACKUP_ROOT="/var/backups/${PROJECT_SLUG}"
readonly FILES_DIR="/var/lib/${PROJECT_SLUG}/files"
readonly DEPLOY_STATE="/var/lib/${PROJECT_SLUG}-deploy/current-release.env"
# shellcheck disable=SC2034 # used by the scripts that source this library
readonly SUCCESS_MARKER="${STATE_DIR}/last-success"
readonly FAILURE_MARKER="${STATE_DIR}/last-failure"
# shellcheck disable=SC2034 # used by monitor.sh
readonly STALE_ALERT_MARKER="${STATE_DIR}/last-stale-alert"
readonly LOCK_FILE="${STATE_DIR}/recovery.lock"

BACKUP_BUCKET=""
BACKUP_KMS_KEY_ARN=""
BACKUP_SNS_TOPIC_ARN=""
BACKUP_PREFIX=""
BACKUP_METRIC_NAMESPACE=""
BACKUP_REGION=""
BACKUP_RETAIN_SETS="${BACKUP_RETAIN_SETS:-4}"

log() {
    printf '[%s-recovery] %s\n' "$PROJECT_SLUG" "$*" >&2
}

die() {
    log "ERROR: $*"
    exit 1
}

require_root() {
    [ "$(id -u)" -eq 0 ] || die "run as root"
}

require_tools() {
    local tool
    for tool in "$@"; do
        command -v "$tool" >/dev/null 2>&1 || die "required command not found: ${tool}"
    done
}

load_backup_env() {
    [ -f "$BACKUP_ENV" ] || die "missing ${BACKUP_ENV}; copy the values from the recovery stack outputs"
    # shellcheck disable=SC1090
    . "$BACKUP_ENV"
    : "${BACKUP_BUCKET:?BACKUP_BUCKET is required}"
    : "${BACKUP_KMS_KEY_ARN:?BACKUP_KMS_KEY_ARN is required}"
    : "${BACKUP_SNS_TOPIC_ARN:?BACKUP_SNS_TOPIC_ARN is required}"
    : "${BACKUP_PREFIX:?BACKUP_PREFIX is required}"
    : "${BACKUP_METRIC_NAMESPACE:?BACKUP_METRIC_NAMESPACE is required}"
    : "${BACKUP_REGION:?BACKUP_REGION is required}"
    BACKUP_RETAIN_SETS="${BACKUP_RETAIN_SETS:-4}"
    if [[ ! "$BACKUP_PREFIX" =~ /$ ]]; then
        die "BACKUP_PREFIX must end with a slash"
    fi
}

take_lock() {
    mkdir -p "$STATE_DIR"
    exec 9>"$LOCK_FILE"
    flock -n 9 || die "another recovery operation is already running"
}

ensure_dirs() {
    install -d -m 0700 -o root -g root "$STATE_DIR" "$BACKUP_ROOT" "$FILES_DIR"
}

compose() {
    docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" "$@"
}

env_value() {
    local key=$1
    grep -E "^${key}=" "$ENV_FILE" 2>/dev/null | head -n 1 | cut -d= -f2- || true
}

metric() {
    local name=$1 value=$2
    aws cloudwatch put-metric-data \
        --region "$BACKUP_REGION" \
        --namespace "$BACKUP_METRIC_NAMESPACE" \
        --metric-name "$name" \
        --value "$value" \
        --dimensions "Project=${PROJECT_SLUG}" >/dev/null 2>&1 || true
}

notify() {
    local subject=$1 message=$2
    aws sns publish \
        --region "$BACKUP_REGION" \
        --topic-arn "$BACKUP_SNS_TOPIC_ARN" \
        --subject "${subject:0:100}" \
        --message "$message" >/dev/null 2>&1 || true
}

recovery_failed() {
    local operation=$1 reason=$2
    mkdir -p "$STATE_DIR"
    {
        printf 'operation=%s\n' "$operation"
        printf 'failed_at=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        printf 'reason=%s\n' "$reason"
    } >"$FAILURE_MARKER"
    metric "BackupCaptureFailed" 1
    notify "${PROJECT_SLUG} ${operation} failed" "$(cat "$FAILURE_MARKER")"
}

container_state() {
    docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$1" 2>/dev/null || true
}

wait_for_state() {
    local service=$1 wanted=$2 timeout=$3
    local deadline=$((SECONDS + timeout))
    local id state
    while [ "$SECONDS" -lt "$deadline" ]; do
        id="$(compose ps -q "$service" 2>/dev/null | head -n 1)"
        if [ -n "$id" ]; then
            state="$(container_state "$id")"
            if [ "$state" = "$wanted" ]; then
                return 0
            fi
        fi
        sleep 2
    done
    log "${service} did not reach ${wanted} within ${timeout}s"
    return 1
}

wait_for_application() {
    wait_for_state db healthy 120
    wait_for_state api healthy 180
    wait_for_state worker running 120
    wait_for_state scheduler running 120
    wait_for_state web healthy 120
}

restart_application() {
    log "restarting the application services"
    if ! compose start api worker scheduler web >/dev/null 2>&1; then
        compose up -d --force-recreate --no-deps api worker scheduler web >/dev/null 2>&1 || return 1
    fi
    wait_for_application
}

current_release_image() {
    local key=$1
    if [ -f "$DEPLOY_STATE" ]; then
        grep -E "^${key}=" "$DEPLOY_STATE" | head -n 1 | cut -d= -f2- || true
    fi
}

write_checksums() {
    local directory=$1
    shift
    (
        cd "$directory"
        sha256sum "$@" >SHA256SUMS
    )
}

verify_checksums() {
    local directory=$1
    [ -f "${directory}/SHA256SUMS" ] || die "missing SHA256SUMS in ${directory}"
    (
        cd "$directory"
        sha256sum -c --quiet SHA256SUMS
    ) || die "checksum verification failed in ${directory}"
}
