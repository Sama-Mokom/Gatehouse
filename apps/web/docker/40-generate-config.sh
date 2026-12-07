#!/bin/sh
# Generate the public browser configuration at container start.
#
# Only public, non-secret values are allowed here. Invalid input fails the
# container instead of writing a half-valid config.js, so a bad deployment is
# visible rather than silently wrong.
set -eu
umask 007

html_root="${HTML_ROOT:-/usr/share/nginx/html}"
config_dir="${CONFIG_DIR:-/tmp/gatehouse-config}"
build_sha="${APP_BUILD_SHA:-}"
api_url="${APP_API_URL:-/api}"
public_flag="${APP_PUBLIC_FLAG:-false}"

fail() {
    printf 'generate-config: %s\n' "$1" >&2
    exit 1
}

if [ "${#build_sha}" -ne 40 ] && [ "${#build_sha}" -ne 64 ]; then
    fail 'APP_BUILD_SHA must be a 40- or 64-character lowercase hexadecimal commit SHA'
fi
case "$build_sha" in
    *[!0123456789abcdef]*) fail 'APP_BUILD_SHA must be lowercase hexadecimal' ;;
esac

case "$api_url" in
    /*|http://*|https://*) : ;;
    *) fail 'APP_API_URL must be an absolute path or an http(s) URL' ;;
esac
printf '%s' "$api_url" | grep -Eq '^[A-Za-z0-9._~:/?#@!$&()*+,;=%-]+$' \
    || fail 'APP_API_URL contains characters that are not allowed'

case "$public_flag" in
    true|false) : ;;
    *) fail 'APP_PUBLIC_FLAG must be true or false' ;;
esac

[ -d "$html_root" ] || fail "document root does not exist: $html_root"
mkdir -p "$config_dir"

tmp="$(mktemp "$config_dir/.config.js.XXXXXX")"
trap 'rm -f "$tmp"' EXIT

printf 'window.__APP_CONFIG__ = {"apiUrl":"%s","buildSha":"%s","publicFlag":%s};\n' \
    "$api_url" "$build_sha" "$public_flag" > "$tmp"
chmod 0644 "$tmp"
mv "$tmp" "$config_dir/config.js"
trap - EXIT

printf 'generate-config: wrote %s/config.js (apiUrl=%s buildSha=%s publicFlag=%s)\n' \
    "$config_dir" "$api_url" "$build_sha" "$public_flag"
