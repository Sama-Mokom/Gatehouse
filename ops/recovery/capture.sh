#!/usr/bin/env bash
# Capture a coherent local backup set: database, private files, counts, paths,
# metadata, and checksums. Stops the application for the duration and restarts
# it even when the capture fails.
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
require_tools aws docker flock jq tar gzip sha256sum stat find awk
load_backup_env
take_lock
ensure_dirs

STOPPED=0
TMP_DIR=""
FINAL_DIR=""
RUN_OFFSITE="false"

usage() {
    cat <<EOF
Usage: ${0##*/} [--offsite]

Captures one backup set under ${BACKUP_ROOT}. Requires ${BACKUP_ENV} and a
running staging stack. Run as root.

  --offsite   after a successful capture, upload and verify it off-host
              (the systemd timer uses this mode)
EOF
}

cleanup() {
    local status=$?
    if [ "$STOPPED" -eq 1 ]; then
        restart_application
    fi
    if [ -n "$TMP_DIR" ] && [ -d "$TMP_DIR" ]; then
        rm -rf -- "$TMP_DIR"
    fi
    exit "$status"
}

on_error() {
    local status=$?
    set +e
    trap - ERR
    recovery_failed "capture" "capture failed; see journal for details"
    exit "$status"
}

trap cleanup EXIT
trap on_error ERR

while [ "$#" -gt 0 ]; do
    case "$1" in
        --offsite) RUN_OFFSITE="true"; shift ;;
        --help|-h) usage; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
done

preflight() {
    local available_kb
    available_kb="$(df -Pk "$BACKUP_ROOT" | awk 'NR == 2 { print $4 }')"
    [ -n "$available_kb" ] || die "could not determine free disk space"
    [ "$available_kb" -ge 1048576 ] || die "less than 1 GiB free under ${BACKUP_ROOT}"

    local service state
    for service in db api web worker scheduler; do
        id="$(compose ps -q "$service" 2>/dev/null | head -n 1)"
        [ -n "$id" ] || die "service ${service} is not running"
        state="$(container_state "$id")"
        case "$service" in
            db|api|web) [ "$state" = "healthy" ] || die "${service} is not healthy (state: ${state})" ;;
            *) [ "$state" = "running" ] || die "${service} is not running (state: ${state})" ;;
        esac
    done
}

capture_database() {
    local directory=$1
    local user db
    user="$(env_value POSTGRES_USER)"
    db="$(env_value POSTGRES_DB)"
    [ -n "$user" ] && [ -n "$db" ] || die "POSTGRES_USER/POSTGRES_DB are missing from ${ENV_FILE}"

    log "dumping the database"
    compose exec -T db pg_dump \
        -U "$user" \
        -d "$db" \
        --no-owner \
        --no-privileges \
        --clean \
        --if-exists >"${directory}/database.sql"
    gzip -9 "${directory}/database.sql"

    {
        compose exec -T db psql -U "$user" -d "$db" -At -c "select 'notes=' || count(*) from notes"
        compose exec -T db psql -U "$user" -d "$db" -At -c "select 'jobs=' || count(*) from jobs"
    } >"${directory}/database-counts.txt"

    # The demo has no database-referenced user files; this query stays empty
    # and the path comparison below is therefore trivially satisfied. A fork
    # with attachments changes this query to its own table.
    compose exec -T db psql -U "$user" -d "$db" -At -c \
        "select path from note_files order by path" >"${directory}/db-paths.txt" 2>/dev/null || true
    sort -o "${directory}/db-paths.txt" "${directory}/db-paths.txt"
}

capture_files() {
    local directory=$1
    log "archiving the private file directory"
    tar \
        --sort=name \
        --mtime='@0' \
        --owner=0 \
        --group=0 \
        --numeric-owner \
        -czf "${directory}/files.tar.gz" \
        -C "$FILES_DIR" .

    if [ -n "$(find "$FILES_DIR" -type f -print -quit)" ]; then
        (
            cd "$FILES_DIR"
            find . -type f -print0 | sort -z | xargs -0 sha256sum | sed 's|  \./|  |' | sort
        ) >"${directory}/files.sha256"
    else
        : >"${directory}/files.sha256"
    fi

    tar -tzf "${directory}/files.tar.gz" \
        | sed 's|^\./||' \
        | grep -v '^$' \
        | grep -v '/$' \
        | sort >"${directory}/archive-paths.txt"
}

compare_paths() {
    local directory=$1
    if ! diff -u "${directory}/db-paths.txt" "${directory}/archive-paths.txt" >"${directory}/path-diff.txt"; then
        cat "${directory}/path-diff.txt" >&2
        die "database file paths do not match the archive paths"
    fi
    rm -f "${directory}/path-diff.txt"
}

write_metadata() {
    local directory=$1
    {
        printf 'project=%s\n' "$PROJECT_SLUG"
        printf 'created_at=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        printf 'hostname=%s\n' "$(hostname)"
        printf 'release_sha=%s\n' "$(grep -E '^release_sha=' "$DEPLOY_STATE" 2>/dev/null | cut -d= -f2- || printf 'unknown')"
        printf 'database_counts:\n'
        sed 's/^/  /' "${directory}/database-counts.txt"
        printf 'file_count=%s\n' "$(wc -l <"${directory}/files.sha256" | tr -d ' ')"
        printf 'release_images:\n'
        if [ -f "${directory}/release-images.txt" ]; then
            sed 's/^/  /' "${directory}/release-images.txt"
        else
            printf '  unknown\n'
        fi
        printf 'postgres_version:\n'
        compose exec -T db postgres --version 2>/dev/null | sed 's/^/  /' || true
    } >"${directory}/metadata.txt"
}

preflight
STOPPED=1
log "stopping web"
compose stop --timeout 60 web
log "stopping worker and scheduler"
compose stop --timeout 120 worker scheduler
log "stopping api"
compose stop --timeout 120 api

TMP_DIR="$(mktemp -d "${BACKUP_ROOT}/tmp.XXXXXX")"
chmod 0700 "$TMP_DIR"

capture_database "$TMP_DIR"
capture_files "$TMP_DIR"
# files.sha256 is the canonical path list for the archive.
cut -d' ' -f3- "${TMP_DIR}/files.sha256" | sed 's|^\./||' | sort >"${TMP_DIR}/filesystem-paths.txt"
compare_paths "$TMP_DIR"

: >"${TMP_DIR}/release-images.txt"
if [ -f "$DEPLOY_STATE" ]; then
    grep -E '^(release_sha|api_image|web_image)=' "$DEPLOY_STATE" >"${TMP_DIR}/release-images.txt" || true
fi

write_metadata "$TMP_DIR"
write_checksums "$TMP_DIR" \
    database.sql.gz database-counts.txt files.tar.gz files.sha256 \
    db-paths.txt archive-paths.txt release-images.txt metadata.txt
verify_checksums "$TMP_DIR"

STOPPED=0
if ! restart_application; then
    STOPPED=1
    die "the application did not restart after capture"
fi

chown -R root:root "$TMP_DIR"
find "$TMP_DIR" -type d -exec chmod 0700 {} +
find "$TMP_DIR" -type f -exec chmod 0600 {} +

FINAL_DIR="${BACKUP_ROOT}/$(date -u +%Y%m%dT%H%M%SZ)-$$"
mv "$TMP_DIR" "$FINAL_DIR"
TMP_DIR=""

{
    printf 'set=%s\n' "$FINAL_DIR"
    printf 'completed_at=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf 'verified_offsite=false\n'
} >"$SUCCESS_MARKER"
chmod 0600 "$SUCCESS_MARKER"

metric "BackupCaptureFailed" 0
printf 'capture: wrote %s\n' "$FINAL_DIR"

if [ "$RUN_OFFSITE" = "true" ]; then
    if [ -x "${SCRIPT_DIR}/<PROJECT_SLUG>-backup-offsite" ]; then
        offsite="${SCRIPT_DIR}/<PROJECT_SLUG>-backup-offsite"
    elif [ -x "${SCRIPT_DIR}/offsite.sh" ]; then
        offsite="${SCRIPT_DIR}/offsite.sh"
    else
        die "cannot find the off-site script next to ${0##*/}"
    fi
    # Release the advisory lock before handing off; the off-site script takes
    # the same lock for its own operation.
    flock -u 9
    "$offsite" --set "$FINAL_DIR"
fi
