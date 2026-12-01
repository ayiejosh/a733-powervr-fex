#!/bin/bash
# Supervises the direct :0 CRD host; after 3 short failures starts the bridge fallback.
STATE=/run/crd-x0-fails
HOST=/home/radxa/wayland-x11-bridge/scripts/crd-fex-direct-x0.sh
n=$(cat "$STATE" 2>/dev/null || echo 0)
start=$(date +%s)
runuser -u radxa -- /bin/bash "$HOST"
rc=$?
dur=$(( $(date +%s) - start ))
if [ "$rc" -ne 0 ] && [ "$dur" -lt 30 ]; then n=$((n + 1)); else n=0; fi
echo "$n" > "$STATE"
if [ "$n" -ge 3 ]; then
  logger -t crd-x0 "direct host failed ${n}x, starting bridge fallback"
  systemctl start crd-fallback-x7.service
  exit 0
fi
exit "$rc"
