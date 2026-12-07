#!/usr/bin/env bash
# Publish the off-site backup freshness heartbeat and alert once when it is
# stale. Runs every 15 minutes from a systemd timer; the CloudWatch
# missing-data alarm is the backstop if this host is gone entirely.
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
require_tools aws stat date
load_backup_env
ensure_dirs

exec 9>"$LOCK_FILE"
if ! flock -n 9; then
    log "another recovery operation is running; skipping this heartbeat"
    exit 0
fi

now="$(date +%s)"
age=999999
if [ -f "$SUCCESS_MARKER" ]; then
    completed="$(stat -c %Y "$SUCCESS_MARKER")"
    age=$((now - completed))
fi

threshold=$((12 * 3600 + 1800)) # 12.5 hours
if [ "$age" -le "$threshold" ]; then
    metric "OffsiteBackupFresh" 1
    rm -f "$STALE_ALERT_MARKER"
    printf 'monitor: fresh (age=%ss)\n' "$age"
    exit 0
fi

metric "OffsiteBackupFresh" 0
printf 'monitor: stale (age=%ss)\n' "$age"

alert_due=true
if [ -f "$STALE_ALERT_MARKER" ]; then
    last_alert="$(stat -c %Y "$STALE_ALERT_MARKER")"
    if [ $((now - last_alert)) -lt 43200 ]; then
        alert_due=false
    fi
fi
if [ "$alert_due" = true ]; then
    notify "${PROJECT_SLUG} off-site backup is stale" \
        "The newest verified off-site backup is ${age} seconds old. Inspect the capture and off-site timers on the host."
    touch "$STALE_ALERT_MARKER"
    chmod 0600 "$STALE_ALERT_MARKER"
    printf 'monitor: sent one stale alert\n'
else
    printf 'monitor: alert already sent within the last 12 hours\n'
fi
