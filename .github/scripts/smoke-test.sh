#!/usr/bin/env bash
# Smoke-test one built image using its platform.config.yaml contract.
#
# Environment:
#   SERVICE_JSON   path to the JSON emitted by `platform_config.py resolve`
#   IMAGE_REF      image reference to run (local tag or registry digest)
#   BUILD_SHA      expected 40- or 64-hex build SHA
#   SMOKE_ENV_FILE optional JSON object of container environment variables
#
# Exits non-zero and dumps container logs on failure. Always removes the
# container.
set -Eeuo pipefail
umask 077

: "${SERVICE_JSON:?SERVICE_JSON is required}"
: "${IMAGE_REF:?IMAGE_REF is required}"
: "${BUILD_SHA:?BUILD_SHA is required}"

for tool in docker jq curl; do
    command -v "$tool" >/dev/null 2>&1 || {
        printf 'smoke-test: %s is required\n' "$tool" >&2
        exit 1
    }
done

service="$(jq -r '.name' "$SERVICE_JSON")"
port="$(jq -r '.smoke.port' "$SERVICE_JSON")"
path="$(jq -r '.smoke.path' "$SERVICE_JSON")"
expect="$(jq -r '.smoke.expect' "$SERVICE_JSON")"
version_path="$(jq -r '.version.path // empty' "$SERVICE_JSON")"
version_sha_field="$(jq -r '.version.sha_field // "build_sha"' "$SERVICE_JSON")"
config_path="$(jq -r '.runtime_config.path // empty' "$SERVICE_JSON")"
config_sha_field="$(jq -r '.runtime_config.sha_field // "buildSha"' "$SERVICE_JSON")"
meta_name="$(jq -r '.runtime_config.meta_name // empty' "$SERVICE_JSON")"

container="gatehouse-smoke-${service}-${GITHUB_RUN_ID:-local}-$$"

cleanup() {
    docker rm -f "$container" >/dev/null 2>&1 || true
}
trap cleanup EXIT

docker_args=(--detach --name "$container" --publish "127.0.0.1::${port}")

if [ -n "${SMOKE_ENV_FILE:-}" ] && [ -f "${SMOKE_ENV_FILE}" ]; then
    while IFS= read -r pair; do
        # Accept CRLF output (jq on Windows) as well as LF.
        pair="${pair%$'\r'}"
        [ -n "$pair" ] && docker_args+=(--env "$pair")
    done < <(jq -r 'to_entries[] | "\(.key)=\(.value)"' "$SMOKE_ENV_FILE")
fi

if [[ "$IMAGE_REF" == *"@"* ]]; then
    printf 'smoke-test: pulling %s\n' "$IMAGE_REF"
    docker pull "$IMAGE_REF" >/dev/null
fi

printf 'smoke-test: starting %s from %s\n' "$service" "$IMAGE_REF"
docker run "${docker_args[@]}" "$IMAGE_REF" >/dev/null

published=""
publish_deadline=$((SECONDS + 10))
while [ -z "$published" ] && [ "$SECONDS" -lt "$publish_deadline" ]; do
    published="$(docker port "$container" "${port}/tcp" 2>/dev/null | head -n 1 || true)"
    if [ -z "$published" ]; then
        # Docker on some hosts registers the mapping slightly after `run`.
        sleep 1
    fi
done
if [ -z "$published" ]; then
    printf 'smoke-test: container did not publish port %s\n' "$port" >&2
    docker logs "$container" >&2 || true
    exit 1
fi
host_port="${published##*:}"
base_url="http://127.0.0.1:${host_port}"
url="${base_url}${path}"

deadline=$((SECONDS + 20))
status=""
while [ "$SECONDS" -lt "$deadline" ]; do
    status="$(curl --silent --show-error --output /dev/null --write-out '%{http_code}' "$url" || true)"
    if [ "$status" = "$expect" ]; then
        break
    fi
    running="$(docker inspect --format '{{.State.Running}}' "$container" 2>/dev/null || true)"
    if [ "$running" != "true" ]; then
        break
    fi
    sleep 1
done

if [ "$status" != "$expect" ]; then
    printf 'smoke-test: %s returned HTTP %s, expected %s\n' "$url" "$status" "$expect" >&2
    docker logs "$container" >&2 || true
    exit 1
fi

if [ -n "$version_path" ]; then
    version_body="$(curl --fail --silent --show-error "${base_url}${version_path}")"
    actual_sha="$(jq -r --arg field "$version_sha_field" '.[$field] // empty' <<<"$version_body")"
    if [ "$actual_sha" != "$BUILD_SHA" ]; then
        printf 'smoke-test: %s reported %s=%s, expected %s\n' \
            "$version_path" "$version_sha_field" "${actual_sha:-<missing>}" "$BUILD_SHA" >&2
        docker logs "$container" >&2 || true
        exit 1
    fi
fi

if [ -n "$config_path" ]; then
    config_response="$(curl --fail --silent --show-error --dump-header - "${base_url}${config_path}")"
    if ! grep -qiE '^cache-control:.*no-store' <<<"$config_response"; then
        printf 'smoke-test: %s is not served with Cache-Control: no-store\n' "$config_path" >&2
        exit 1
    fi
    config_body="$(sed -E '1,/^\r?$/d' <<<"$config_response")"
    if ! grep -Fq "\"${config_sha_field}\":\"${BUILD_SHA}\"" <<<"$config_body"; then
        printf 'smoke-test: %s does not contain %s=%s\n' \
            "$config_path" "$config_sha_field" "$BUILD_SHA" >&2
        exit 1
    fi
    if [ -n "$meta_name" ]; then
        html_body="$(curl --fail --silent --show-error "${base_url}/")"
        if ! grep -Fq "name=\"${meta_name}\" content=\"${BUILD_SHA}\"" <<<"$html_body"; then
            printf 'smoke-test: / does not contain meta[%s]=%s\n' "$meta_name" "$BUILD_SHA" >&2
            exit 1
        fi
    fi
fi

printf 'smoke-test: ok service=%s status=%s build_sha=%s\n' "$service" "$status" "$BUILD_SHA"
