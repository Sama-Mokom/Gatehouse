#!/bin/sh
# Minimal entrypoint: generate public runtime configuration, then run Nginx in
# the foreground as the unprivileged `nginx` user.
set -eu

/docker-entrypoint.d/40-generate-config.sh

exec /usr/sbin/nginx -g 'daemon off;'
