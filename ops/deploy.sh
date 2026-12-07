#!/usr/bin/env bash
# Host deployment script installed as /usr/local/sbin/<slug>-deploy.
#
# Root only. Pulls exact image digests, verifies the OCI revision label, runs
# migrations once, recreates the stack, proves the running build identity, and
# writes the release record. CI never synchronizes this file; installing a new
# version is a reviewed host update.
#
# <PROJECT_SLUG>, <DISPLAY_NAME>, <PARAMETER_PREFIX>, <REGION>,
# <SERVICE_NAMES>, and <REPOSITORY_LIST> are rendered by
# infra/bootstrap-host.sh at install time.
set -Eeuo pipefail
umask 077

readonly PROJECT_SLUG="<PROJECT_SLUG>"
readonly PARAMETER_PREFIX="<PARAMETER_PREFIX>"
readonly AWS_REGION="<REGION>"

# The allowlist is rendered into the script. An unknown service or repository
# cannot be passed even if the SSM document is mistakenly widened.
readonly ALLOWED_SERVICES="<SERVICE_NAMES>"
readonly ALLOWED_REPOSITORIES="<REPOSITORY_LIST>"

readonly HOST_ROOT="/opt/${PROJECT_SLUG}"
readonly ENV_FILE="${HOST_ROOT}/.env.staging"
readonly COMPOSE_FILE="${HOST_ROOT}/compose.staging.yaml"
readonly RECORD_FILE="${HOST_ROOT}/release.json"
readonly STATE_DIR="/var/lib/${PROJECT_SLUG}-deploy"
readonly STATE_FILE="${STATE_DIR}/current-release.env"
readonly LOCK_FILE="${STATE_DIR}/deploy.lock"
readonly FAILURE_FILE="${STATE_DIR}/last-failure.txt"
readonly LOG_PREFIX="[${PROJECT_SLUG}-deploy]"

readonly RELEASE_SHA_PATTERN='^([0-9a-f]{40}|[0-9a-f]{64})$'
readonly DIGEST_PATTERN='^sha256:[0-9a-f]{64}$'

PHASE="preflight"
LOGIN_DONE=0
TMP_DIR=""
ENV_CANDIDATE=""
ENV_BACKUP=""

log() {
    printf '%s %s\n' "$LOG_PREFIX" "$*" >&2
}

die() {
    log "ERROR: $*"
    if [ "$PHASE" = "post_migration" ]; then
        mark_failure
    fi
    exit 1
}

cleanup() {
    if [ "$LOGIN_DONE" -eq 1 ] && [ -n "${REGISTRY:-}" ]; then
        docker logout "$REGISTRY" >/dev/null 2>&1 || true
    fi
    if [ -n "${TMP_DIR:-}" ] && [ -d "${TMP_DIR}" ]; then
        rm -rf -- "$TMP_DIR"
    fi
    if [ -n "${ENV_CANDIDATE:-}" ]; then
        rm -f -- "$ENV_CANDIDATE"
    fi
}

mark_failure() {
    {
        printf 'failed_at=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        printf 'phase=%s\n' "$PHASE"
        printf 'release_sha=%s\n' "${release_sha:-unknown}"
        printf 'note=%s\n' "Services may be stopped or partially updated. Inspect docker compose ps and logs."
    } >"$FAILURE_FILE" 2>/dev/null || true
}

on_error() {
    local status=$?
    set +e
    trap - ERR
    log "FAILED (exit ${status}) during phase: ${PHASE}"
    if [ "$PHASE" = "pre_migration" ]; then
        log "deployment failed before the migration completed; restoring the previous release"
        if [ -f "$ENV_BACKUP" ]; then
            install -m 0600 -o root -g root "$ENV_BACKUP" "$ENV_FILE"
            compose up -d --force-recreate --no-deps api worker scheduler web || true
            log "previous environment restored; inspect the service logs for the original error"
        fi
    elif [ "$PHASE" = "post_migration" ]; then
        log "deployment failed after the migration; not rolling images back automatically"
        log "migrations are forward-only. Inspect ${FAILURE_FILE} and docs/rollback.md."
        mark_failure
    else
        log "deployment failed before any service was stopped; nothing was changed"
    fi
    exit "$status"
}

trap cleanup EXIT
trap on_error ERR

usage() {
    cat <<EOF
Usage: ${0##*/} --release-sha <40- or 64-character hex> \\
         --image api=<registry>/<repository>@sha256:<64 hex> \\
         --image web=<registry>/<repository>@sha256:<64 hex> \\
         [--scan-status passed|not-recorded]

Root only. The service set and repository names are compiled into this script
at install time. See docs/deployment.md and docs/rollback.md.
EOF
}

require_root() {
    [ "$(id -u)" -eq 0 ] || die "this script must run as root"
}

require_tools() {
    local tool
    for tool in aws docker flock curl jq awk mktemp stat install find; do
        command -v "$tool" >/dev/null 2>&1 || die "required command not found: ${tool}"
    done
}

compose() {
    docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" "$@"
}

read_state() {
    recorded_release="unknown"
    recorded_api_image=""
    recorded_web_image=""
    recorded_previous="unknown"
    if [ -f "$STATE_FILE" ]; then
        local key value
        while IFS='=' read -r key value; do
            case "$key" in
                release_sha) recorded_release="$value" ;;
                api_image) recorded_api_image="$value" ;;
                web_image) recorded_web_image="$value" ;;
                previous_release_sha) recorded_previous="$value" ;;
            esac
        done <"$STATE_FILE"
    fi
}

container_id() {
    compose ps -q "$1" 2>/dev/null | head -n 1
}

container_state() {
    docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$1" 2>/dev/null || true
}

wait_for_state() {
    local service=$1 wanted=$2 timeout=$3
    local deadline=$((SECONDS + timeout))
    local id state
    while [ "$SECONDS" -lt "$deadline" ]; do
        id="$(container_id "$service")"
        if [ -n "$id" ]; then
            state="$(container_state "$id")"
            if [ "$state" = "$wanted" ]; then
                log "${service} is ${wanted}"
                return 0
            fi
        fi
        sleep 2
    done
    log "${service} did not reach state ${wanted} within ${timeout}s"
    compose ps >&2 || true
    compose logs --tail=80 "$service" >&2 || true
    return 1
}

api_node() {
    compose exec -T api node -e "$1"
}

fetch_api_version() {
    local body
    body="$(api_node "fetch('http://127.0.0.1:8000/api/version').then(r=>r.json()).then(j=>process.stdout.write(JSON.stringify(j))).catch(()=>process.exit(1))")" || return 1
    version_sha="$(jq -r '.build_sha // empty' <<<"$body")"
    version_time="$(jq -r '.build_time // empty' <<<"$body")"
}

fetch_web_identity() {
    local config_response index_body
    config_response="$(curl --fail --silent --show-error --dump-header - "http://127.0.0.1:8080/config.js")" || return 1
    if ! grep -qiE '^cache-control:.*no-store' <<<"$config_response"; then
        log "web /config.js is not served with Cache-Control: no-store"
        return 1
    fi
    web_build_sha="$(sed -n 's/.*"buildSha":"\([0-9a-f]\{40,64\}\)".*/\1/p' <<<"$config_response" | head -n 1)"
    index_body="$(curl --fail --silent --show-error "http://127.0.0.1:8080/")" || return 1
    web_meta_sha="$(sed -n 's/.*name="app-build" content="\([0-9a-f]\{40,64\}\)".*/\1/p' <<<"$index_body" | head -n 1)"
}

verify_identity() {
    fetch_api_version || die "could not read /api/version"
    fetch_web_identity || die "could not read web build identity"
    [ "$version_sha" = "$release_sha" ] || die "API reports build ${version_sha:-<missing>}, expected ${release_sha}"
    [ "$web_build_sha" = "$release_sha" ] || die "web config reports build ${web_build_sha:-<missing>}, expected ${release_sha}"
    [ "$web_meta_sha" = "$release_sha" ] || die "web meta reports build ${web_meta_sha:-<missing>}, expected ${release_sha}"
}

smoke_test() {
    local status
    status="$(curl --silent --show-error --output /dev/null --write-out '%{http_code}' "http://127.0.0.1:8080/")" || true
    [ "$status" = "200" ] || die "web / returned HTTP ${status:-none}, expected 200"

    api_node "fetch('http://127.0.0.1:8000/healthz').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))" \
        || die "API /healthz failed"

    fetch_api_version || die "API /api/version failed"
    [ "$version_sha" = "$release_sha" ] || die "API identity mismatch in smoke test"
    [ -n "$version_time" ] || die "API did not report a build time"

    fetch_web_identity || die "web identity checks failed"
    [ "$web_build_sha" = "$release_sha" ] || die "web runtime config identity mismatch"
    [ "$web_meta_sha" = "$release_sha" ] || die "web meta identity mismatch"

    log "smoke tests passed"
}

write_state() {
    local action=$1 migration=$2
    local tmp="${STATE_FILE}.tmp"
    {
        printf 'release_sha=%s\n' "$release_sha"
        printf 'api_image=%s\n' "${REQUESTED[api]}"
        printf 'web_image=%s\n' "${REQUESTED[web]}"
        printf 'api_digest=%s\n' "${DIGEST[api]}"
        printf 'web_digest=%s\n' "${DIGEST[web]}"
        printf 'previous_release_sha=%s\n' "$previous_release"
        printf 'scan_status=%s\n' "$scan_status"
        printf 'action=%s\n' "$action"
        printf 'migration_step_completed=%s\n' "$migration"
    } >"$tmp"
    install -m 0600 -o root -g root "$tmp" "$STATE_FILE"
    rm -f -- "$tmp"
}

write_record() {
    local action=$1 migration=$2
    local tmp="${RECORD_FILE}.tmp"
    jq -n \
        --arg release_sha "$release_sha" \
        --arg api_digest "${DIGEST[api]}" \
        --arg web_digest "${DIGEST[web]}" \
        --arg version_sha "$version_sha" \
        --arg version_time "$version_time" \
        --arg web_build_sha "$web_build_sha" \
        --arg web_meta_sha "$web_meta_sha" \
        --arg scan_status "$scan_status" \
        --arg previous_release_sha "$previous_release" \
        --arg action "$action" \
        --argjson migration_step_completed "$migration" \
        --arg recorded_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        '{
          schema: 1,
          release_sha: $release_sha,
          images: { api: $api_digest, web: $web_digest },
          version: { sha: $version_sha, build_time: $version_time },
          web: { build_sha: $web_build_sha, meta_sha: $web_meta_sha },
          scan_status: $scan_status,
          previous_release_sha: $previous_release_sha,
          action: $action,
          migration_step_completed: $migration_step_completed,
          recorded_at: $recorded_at
        }' >"$tmp"
    install -m 0644 -o root -g root "$tmp" "$RECORD_FILE"
    rm -f -- "$tmp"
}

update_last_deployed() {
    local attempt
    for attempt in 1 2 3; do
        if aws ssm put-parameter \
            --region "$AWS_REGION" \
            --name "${PARAMETER_PREFIX}/staging/last-deployed-sha" \
            --type String \
            --value "$release_sha" \
            --overwrite >/dev/null; then
            return 0
        fi
        log "could not update the last-deployed parameter (attempt ${attempt}/3)"
        sleep 2
    done
    return 1
}

render_env() {
    local src=$1 dst=$2 api_ref=$3 web_ref=$4
    awk -v api="$api_ref" -v web="$web_ref" '
        BEGIN { seen_api = 0; seen_web = 0 }
        /^API_IMAGE=/ { print "API_IMAGE=" api; seen_api = 1; next }
        /^WEB_IMAGE=/ { print "WEB_IMAGE=" web; seen_web = 1; next }
        { print }
        END {
            if (!seen_api) { print "API_IMAGE=" api }
            if (!seen_web) { print "WEB_IMAGE=" web }
        }
    ' "$src" >"$dst"
    chmod 0600 "$dst"
}

print_evidence() {
    local action=$1 migration=$2
    printf 'release_sha=%s\n' "$release_sha"
    printf 'action=%s\n' "$action"
    printf 'version_sha=%s\n' "$version_sha"
    printf 'version_build_time=%s\n' "$version_time"
    printf 'web_build_sha=%s\n' "$web_build_sha"
    printf 'web_meta_sha=%s\n' "$web_meta_sha"
    printf 'scan_status=%s\n' "$scan_status"
    printf 'migration_step_completed=%s\n' "$migration"
}

# -- argument parsing ------------------------------------------------------
release_sha=""
scan_status="not-recorded"
declare -A REQUESTED=()

while [ "$#" -gt 0 ]; do
    case "$1" in
        --release-sha)
            [ -n "${2:-}" ] || die "--release-sha requires a value"
            release_sha="$2"
            shift 2
            ;;
        --image)
            [ -n "${2:-}" ] || die "--image requires service=reference"
            if [[ "$2" != *=* ]]; then
                die "--image must be service=reference"
            fi
            service="${2%%=*}"
            reference="${2#*=}"
            if [ -n "${REQUESTED[$service]:-}" ]; then
                die "service ${service} was specified more than once"
            fi
            REQUESTED["$service"]="$reference"
            shift 2
            ;;
        --scan-status)
            scan_status="${2:-}"
            shift 2
            ;;
        --help|-h)
            usage
            exit 0
            ;;
        *)
            die "unknown argument: $1"
            ;;
    esac
done

require_root
require_tools

[[ "$PROJECT_SLUG" =~ ^[a-z][a-z0-9]*$ ]] || die "project slug is not rendered; reinstall the script with infra/bootstrap-host.sh"
[[ "$AWS_REGION" =~ ^[a-z]{2}(-[a-z]+)+-[0-9]+$ ]] || die "region is not rendered; reinstall the script with infra/bootstrap-host.sh"
[[ "$release_sha" =~ $RELEASE_SHA_PATTERN ]] || die "--release-sha must be a 40- or 64-character lowercase hex commit SHA"
case "$scan_status" in
    passed|not-recorded) : ;;
    *) die "--scan-status must be passed or not-recorded" ;;
esac

read -r -a REQUIRED_SERVICES <<<"$ALLOWED_SERVICES"
read -r -a REPOSITORY_PAIRS <<<"$ALLOWED_REPOSITORIES"
declare -A REPOSITORY_FOR=()
for pair in "${REPOSITORY_PAIRS[@]}"; do
    REPOSITORY_FOR["${pair%%=*}"]="${pair#*=}"
done

for service in "${REQUIRED_SERVICES[@]}"; do
    [ -n "${REQUESTED[$service]:-}" ] || die "missing --image for service ${service}"
    [ -n "${REPOSITORY_FOR[$service]:-}" ] || die "no repository is configured for service ${service}"
done
if [ "${#REQUESTED[@]}" -ne "${#REQUIRED_SERVICES[@]}" ]; then
    die "an unknown service was supplied; allowed services: ${ALLOWED_SERVICES}"
fi

[ -f "$ENV_FILE" ] || die "environment file does not exist: ${ENV_FILE}"
[ -f "$COMPOSE_FILE" ] || die "compose file does not exist: ${COMPOSE_FILE}"
[ "$(stat -c '%u' "$ENV_FILE")" = "0" ] || die "environment file must be owned by root"
[ "$(stat -c '%a' "$ENV_FILE")" = "600" ] || die "environment file must have mode 0600"

account_id="$(aws sts get-caller-identity --query Account --output text 2>/dev/null)" \
    || die "could not resolve the AWS account from STS"
[[ "$account_id" =~ ^[0-9]{12}$ ]] || die "STS returned a malformed account ID"
readonly REGISTRY="${account_id}.dkr.ecr.${AWS_REGION}.amazonaws.com"

declare -A DIGEST=()
for service in "${REQUIRED_SERVICES[@]}"; do
    reference="${REQUESTED[$service]}"
    repository="${REPOSITORY_FOR[$service]}"
    expected_prefix="${REGISTRY}/${repository}"
    if [[ "$reference" != "${expected_prefix}@"* ]]; then
        die "image for ${service} must come from ${expected_prefix}@sha256:..."
    fi
    digest="${reference##*@}"
    [[ "$digest" =~ $DIGEST_PATTERN ]] || die "image for ${service} has a malformed digest"
    DIGEST["$service"]="$digest"
done

compose config --quiet >/dev/null || die "compose configuration is invalid before the maintenance window"

mkdir -p "$STATE_DIR"
exec 9>"$LOCK_FILE"
flock -n 9 || die "another deployment is already running"

TMP_DIR="$(mktemp -d "${STATE_DIR}/tmp.XXXXXX")"
ENV_BACKUP="${STATE_DIR}/.env.staging.previous"
ENV_CANDIDATE="${STATE_DIR}/.env.staging.candidate"

read_state

log "ensuring the database is running"
compose up -d db
wait_for_state db healthy 120

action="recreate"
migration_completed="false"
previous_release="$recorded_release"

noop=false
if [ "$recorded_release" = "$release_sha" ] \
    && [ "$recorded_api_image" = "${REQUESTED[api]}" ] \
    && [ "$recorded_web_image" = "${REQUESTED[web]}" ]; then
    noop=true
    for service in "${REQUIRED_SERVICES[@]}"; do
        id="$(container_id "$service")"
        if [ -z "$id" ]; then
            noop=false
            break
        fi
        running_image="$(docker inspect --format '{{.Config.Image}}' "$id" 2>/dev/null || true)"
        if [ "$running_image" != "${REQUESTED[$service]}" ]; then
            noop=false
            break
        fi
    done
fi

if [ "$noop" = true ]; then
    log "requested release is already recorded and running; running idempotent checks"
    action="noop"
    previous_release="$recorded_previous"
    wait_for_state db healthy 60
    wait_for_state api healthy 120
    wait_for_state worker running 120
    wait_for_state scheduler running 120
    wait_for_state web healthy 120
    smoke_test
    verify_identity
    write_state "$action" "$migration_completed"
    write_record "$action" "$migration_completed"
    update_last_deployed || die "could not update the last-deployed parameter"
    print_evidence "$action" "$migration_completed"
    exit 0
fi

# -- pull and verify before stopping anything -----------------------------
log "logging in to ${REGISTRY}"
aws ecr get-login-password --region "$AWS_REGION" \
    | docker login --username AWS --password-stdin "$REGISTRY" >/dev/null
LOGIN_DONE=1

for service in "${REQUIRED_SERVICES[@]}"; do
    log "pulling ${service} ${DIGEST[$service]}"
    docker pull "${REQUESTED[$service]}" >/dev/null
    revision="$(docker inspect --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' "${REQUESTED[$service]}" 2>/dev/null || true)"
    if [ "$revision" != "$release_sha" ]; then
        die "image for ${service} declares revision ${revision:-<missing>}, expected ${release_sha}"
    fi
done

# -- prepare and validate the candidate environment ----------------------
install -m 0600 -o root -g root "$ENV_FILE" "$ENV_BACKUP"
render_env "$ENV_FILE" "$ENV_CANDIDATE" "${REQUESTED[api]}" "${REQUESTED[web]}"
docker compose --env-file "$ENV_CANDIDATE" -f "$COMPOSE_FILE" config --quiet >/dev/null \
    || die "candidate compose configuration is invalid; nothing was stopped"

# -- maintenance window ---------------------------------------------------
PHASE="pre_migration"
log "stopping web"
compose stop --timeout 60 web
log "stopping worker and scheduler"
compose stop --timeout 120 worker scheduler
log "stopping api"
compose stop --timeout 120 api

install -m 0600 -o root -g root "$ENV_CANDIDATE" "$ENV_FILE"

log "running migrations exactly once"
compose run --rm -T --no-deps migrate
migration_completed="true"
PHASE="post_migration"

log "starting api, worker, scheduler, and web"
compose up -d --force-recreate --no-deps api worker scheduler web

wait_for_state db healthy 120
wait_for_state api healthy 180
wait_for_state worker running 120
wait_for_state scheduler running 120
wait_for_state web healthy 120

# -- prove what is running ------------------------------------------------
smoke_test
verify_identity

# -- record ---------------------------------------------------------------
write_state "$action" "$migration_completed"
write_record "$action" "$migration_completed"
update_last_deployed || die "the release is healthy but the last-deployed parameter could not be updated"

log "release ${release_sha} deployed"
print_evidence "$action" "$migration_completed"
