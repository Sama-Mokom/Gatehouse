#!/usr/bin/env bash
# Hash a stable set of application files inside a built image.
#
# Two independent cold builds of the same commit must produce the same output.
# Only application files are hashed: base-image packages and node_modules are
# intentionally excluded (they are pinned by digest and lockfile instead).
set -Eeuo pipefail
umask 077

: "${IMAGE_REF:?IMAGE_REF is required}"
: "${SERVICE:?SERVICE is required}"
: "${LABEL:?LABEL is required}"

case "$LABEL" in
    *[!A-Za-z0-9._-]*) printf 'file-hashes: invalid label %s\n' "$LABEL" >&2; exit 1 ;;
esac

case "$SERVICE" in
    api)
        hash_paths="/app/package-lock.json /app/dist /app/drizzle"
        ;;
    web)
        hash_paths="/usr/share/nginx/html /etc/nginx/nginx.conf /entrypoint.sh /docker-entrypoint.d/40-generate-config.sh"
        ;;
    *)
        printf 'file-hashes: no hash path list for service %s\n' "$SERVICE" >&2
        exit 1
        ;;
esac

if [[ "$IMAGE_REF" == *"@"* ]]; then
    docker pull "$IMAGE_REF" >/dev/null
fi

output_file="file-hashes-${LABEL}-${SERVICE}.txt"

script="set -eu
for path in ${hash_paths}; do
  if [ -d \"\$path\" ]; then
    find \"\$path\" -type f
  else
    printf '%s\\n' \"\$path\"
  fi
done | sort | xargs sha256sum | sort"

{
    printf '# service=%s\n' "$SERVICE"
    printf '# label=%s\n' "$LABEL"
    docker run --rm --entrypoint sh "$IMAGE_REF" -c "$script"
} >"$output_file"

printf 'file-hashes: wrote %s\n' "$output_file"
cat "$output_file"
