#!/bin/bash
# Keeps CRD :0 hosts healthy: cookie sync, X-death fallback, and recovery back to direct.
AUTH=$(ls /run/sddm/xauth_* 2>/dev/null | head -1)
STATE=/run/crd-x0-auth.md5
DOWN=/run/crd-x0-xdown
RECOVER=/run/crd-x0-recover
log() { logger -t crd-x0-watchdog "$*"; }
[ -z "$AUTH" ] && { log "no SDDM auth file"; exit 0; }
NEW=$(md5sum "$AUTH" | awk '{print $1}')
CUR=$(md5sum /home/radxa/.Xauthority 2>/dev/null | awk '{print $1}')
OLD=$(cat "$STATE" 2>/dev/null)
if [ "$NEW" != "$CUR" ] || [ "$NEW" != "$OLD" ]; then
  install -m 600 -o radxa -g radxa "$AUTH" /home/radxa/.Xauthority
  echo "$NEW" > "$STATE"
  log "X auth changed; cookie synced and hosts restarted"
  systemctl try-restart crd-mirror-x0 crd-mirror-x0-acct2
fi
if ! timeout 5 env DISPLAY=${CRD_WD_DISPLAY:-:0} XAUTHORITY=/home/radxa/.Xauthority xdpyinfo >/dev/null 2>&1; then
  n=$(( $(cat "$DOWN" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$DOWN"
  if [ "$n" -ge 2 ]; then
    MARK=/run/crd-x0-dm-restart
    now=$(date +%s); last=$(cat "$MARK" 2>/dev/null || echo 0)
    if [ $((now - last)) -gt 300 ]; then
      log ":0 unreachable twice; restarting display-manager"
      echo "$now" > "$MARK"
      timeout 60 systemctl restart display-manager
    fi
  fi
  if [ "$n" -ge 4 ] && ! systemctl is-active --quiet crd-fallback-x7; then
    log ":0 unreachable 4x; starting bridge fallback"
    systemctl start crd-fallback-x7
  fi
  exit 0
fi
if systemctl is-active --quiet crd-fallback-x7; then
  n=$(( $(cat "$RECOVER" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$RECOVER"
  if [ "$n" -ge 2 ]; then
    log ":0 recovered; stopping fallback and restarting direct hosts"
    systemctl stop crd-fallback-x7
    systemctl reset-failed crd-mirror-x0 crd-mirror-x0-acct2 2>/dev/null
    systemctl start crd-mirror-x0 crd-mirror-x0-acct2
    rm -f "$DOWN" "$RECOVER"
  fi
else
  rm -f "$DOWN" "$RECOVER"
fi
