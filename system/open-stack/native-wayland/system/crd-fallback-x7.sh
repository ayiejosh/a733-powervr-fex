#!/bin/bash
# Fallback CRD path: Xvfb :7 + KMS capture, hardware render first, software second.
BRIDGE=/home/radxa/wayland-x11-bridge
LOG=/tmp/crd-fallback.log
echo "fallback -> Xvfb :7 $(date +%T)" >>"$LOG"
systemctl stop crd-mirror-x0 2>/dev/null
start_capture() {
  local soft="$1"
  CAPTURE_SOFTWARE="$soft" /usr/local/sbin/drm-capture-x7.sh >>"$LOG" 2>&1 &
  CAP=$!
  for i in $(seq 1 25); do
    [ -f "$BRIDGE/run/xauth7" ] && DISPLAY=:7 XAUTHORITY="$BRIDGE/run/xauth7" xdpyinfo >/dev/null 2>&1 && return 0
    sleep 2
  done
  return 1
}
if ! start_capture 0; then
  echo "fallback: hardware capture failed, retrying software" >>"$LOG"
  kill "$CAP" 2>/dev/null; sleep 3
  start_capture 1 || { echo "fallback: :7 unavailable" >>"$LOG"; exit 1; }
fi
trap 'kill $CAP 2>/dev/null' EXIT
exec /bin/bash "$BRIDGE/scripts/crd-fex-mirror-x7.sh"
