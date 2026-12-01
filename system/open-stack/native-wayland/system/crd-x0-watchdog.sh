#!/bin/bash
# Keeps the direct CRD hosts' X cookie in sync and restarts them if :0 auth changes.
AUTH=$(ls /run/sddm/xauth_* 2>/dev/null | head -1)
STATE=/run/crd-x0-auth.md5
log() { logger -t crd-x0-watchdog "$*"; }
[ -z "$AUTH" ] && { log "no SDDM auth file"; exit 0; }
NEW=$(md5sum "$AUTH" | awk '{print $1}')
OLD=$(cat "$STATE" 2>/dev/null)
if [ "$NEW" = "$OLD" ]; then exit 0; fi
install -m 600 -o radxa -g radxa "$AUTH" /home/radxa/.Xauthority
echo "$NEW" > "$STATE"
log "X auth changed; cookie synced and hosts restarted"
systemctl try-restart crd-mirror-x0 crd-mirror-x0-acct2
