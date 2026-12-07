#!/usr/bin/env bash
# Restore a backup set into isolated temporary resources and prove that the
# database, files, and API come back. Never touches the live stack.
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
require_tools aws docker flock jq tar gzip sha256sum stat find
load_backup_env
take_lock
ensure_dirs

SET_DIR=""
WORK_DIR=""
NETWORK=""
VOLUME=""
DB_CONTAINER=""
API_CONTAINER=""

usage() {
    cat <<EOF
Usage: ${0##*/} [--set <backup-set-directory>]

Restores into temporary containers and a temporary network. The default set is
the one named in ${SUCCESS_MARKER}.
EOF
}

cleanup() {
    local status=$?
    set +e
    [ -n "$API_CONTAINER" ] && docker rm -f "$API_CONTAINER" >/dev/null 2>&1
    [ -n "$DB_CONTAINER" ] && docker rm -f "$DB_CONTAINER" >/dev/null 2>&1
    [ -n "$NETWORK" ] && docker network rm "$NETWORK" >/dev/null 2>&1
    [ -n "$VOLUME" ] && docker volume rm "$VOLUME" >/dev/null 2>&1
    [ -n "$WORK_DIR" ] && rm -rf -- "$WORK_DIR"
    exit "$status"
}

on_error() {
    local status=$?
    set +e
    trap - ERR
    recovery_failed "restore-test" "isolated restore test failed"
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

if [ -z "$SET_DIR" ] && [ -f "$SUCCESS_MARKER" ]; then
    grep -E '^set=' "$SUCCESS_MARKER" | head -n 1 | cut -d= -f2- | while read -r value; do
        [ -n "$value" ] && SET_DIR="$value"
    done
fi
[ -n "$SET_DIR" ] || die "--set is required (no successful set is recorded)"
[ -d "$SET_DIR" ] || die "backup set does not exist: ${SET_DIR}"
SET_DIR="$(cd "$SET_DIR" && pwd)"
case "$SET_DIR" in
    "${BACKUP_ROOT}"/*) : ;;
    *) die "backup set must live under ${BACKUP_ROOT}" ;;
esac

verify_checksums "$SET_DIR"
WORK_DIR="$(mktemp -d "${STATE_DIR}/restore.XXXXXX")"

user="$(env_value POSTGRES_USER)"
password="$(env_value POSTGRES_PASSWORD)"
database="$(env_value POSTGRES_DB)"
[ -n "$user" ] && [ -n "$password" ] && [ -n "$database" ] \
    || die "POSTGRES_USER/POSTGRES_PASSWORD/POSTGRES_DB are missing from ${ENV_FILE}"

images="$(compose config --images 2>/dev/null || true)"
db_image="$(awk '/^postgres/ { print; exit }' <<<"$images")"
[ -n "$db_image" ] || die "could not determine the PostgreSQL image from the compose file"

NETWORK="restore-test-net-$$"
VOLUME="restore-test-db-$$"
DB_CONTAINER="restore-test-db-$$"
API_CONTAINER="restore-test-api-$$"

log "creating isolated resources"
docker volume create "$VOLUME" >/dev/null
docker network create "$NETWORK" >/dev/null

docker run -d \
    --name "$DB_CONTAINER" \
    --network "$NETWORK" \
    -e "POSTGRES_USER=${user}" \
    -e "POSTGRES_PASSWORD=${password}" \
    -e "POSTGRES_DB=${database}" \
    -v "${VOLUME}:/var/lib/postgresql/data" \
    "$db_image" >/dev/null

log "waiting for the isolated database"
deadline=$((SECONDS + 120))
until docker exec "$DB_CONTAINER" pg_isready -U "$user" -d "$database" >/dev/null 2>&1; do
    if [ "$SECONDS" -ge "$deadline" ]; then
        docker logs "$DB_CONTAINER" >&2 || true
        die "isolated database did not become ready"
    fi
    sleep 2
done

log "restoring the dump"
gunzip -c "${SET_DIR}/database.sql.gz" \
    | docker exec -i "$DB_CONTAINER" psql -U "$user" -d "$database" -v ON_ERROR_STOP=1 >/dev/null

log "verifying row counts"
while IFS='=' read -r table expected; do
    [ -n "$table" ] || continue
    [[ "$table" =~ ^[a-z_]+$ ]] || die "unsafe table name in counts: ${table}"
    actual="$(docker exec "$DB_CONTAINER" psql -U "$user" -d "$database" -At -c "select count(*) from ${table}")"
    if [ "$actual" != "$expected" ]; then
        die "row count mismatch for ${table}: restored ${actual}, expected ${expected}"
    fi
done <"${SET_DIR}/database-counts.txt"

log "restoring and verifying files"
mkdir -p "${WORK_DIR}/files"
tar -xzf "${SET_DIR}/files.tar.gz" -C "${WORK_DIR}/files"
(
    cd "${WORK_DIR}/files"
    sha256sum -c --quiet "${SET_DIR}/files.sha256"
)
find "${WORK_DIR}/files" -type f -printf '%P\n' | sort >"${WORK_DIR}/restored-paths.txt"
diff -u "${SET_DIR}/archive-paths.txt" "${WORK_DIR}/restored-paths.txt"

api_image="$(current_release_image api_image)"
[ -n "$api_image" ] || die "no api_image is recorded in ${DEPLOY_STATE}"
if ! docker image inspect "$api_image" >/dev/null 2>&1; then
    registry="${api_image%%/*}"
    aws ecr get-login-password --region "$BACKUP_REGION" \
        | docker login --username AWS --password-stdin "$registry" >/dev/null
    docker pull "$api_image" >/dev/null
fi

log "starting the API against the restored database"
database_url="$(env_value DATABASE_URL)"
[ -n "$database_url" ] || die "DATABASE_URL is missing from ${ENV_FILE}"
restore_url="$(printf '%s' "$database_url" | sed "s|@db:|@${DB_CONTAINER}:|")"
docker run -d \
    --name "$API_CONTAINER" \
    --network "$NETWORK" \
    -e "DATABASE_URL=${restore_url}" \
    -e "PORT=8000" \
    "$api_image" >/dev/null

deadline=$((SECONDS + 90))
until docker exec "$API_CONTAINER" node -e \
    "fetch('http://127.0.0.1:8000/readyz').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))" \
    >/dev/null 2>&1; do
    if [ "$SECONDS" -ge "$deadline" ]; then
        docker logs "$API_CONTAINER" >&2 || true
        die "restored API did not become ready"
    fi
    sleep 2
done

metric "BackupCaptureFailed" 0
printf 'restore-test: passed for %s\n' "$SET_DIR"
