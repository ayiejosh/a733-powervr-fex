#!/bin/bash
# Fallback CRD path: Xvfb :7 + KMS capture, hardware render first, software second.
BRIDGE=/home/radxa/wayland-x11-bridge
LOG=/tmp/crd-fallback.log
echo "fallback -> Xvfb :7 $(date +%T)" >>"$LOG"
systemctl stop crd-mirror-x0 2>/dev/null
wait_kwin() {
  local i
  for i in $(seq 1 60); do
    pgrep -x kwin_wayland >/dev/null 2>&1 && return 0
    sleep 1
  done
  echo "fallback: kwin_wayland not ready after 60s" >>"$LOG"
}
start_capture() {
  local soft="$1"
  CAPTURE_SOFTWARE="$soft" /usr/local/sbin/drm-capture-x7.sh >>"$LOG" 2>&1 &
  CAP=$!
  for i in $(seq 1 25); do
    if kill -0 "$CAP" 2>/dev/null &&
       [ -f "$BRIDGE/run/xauth7" ] &&
       DISPLAY=:7 XAUTHORITY="$BRIDGE/run/xauth7" xdpyinfo >/dev/null 2>&1; then
      return 0
    fi
    sleep 2
  done
  return 1
}
wait_kwin
if ! start_capture 0; then
  echo "fallback: hardware capture failed, retrying software" >>"$LOG"
  kill "$CAP" 2>/dev/null; sleep 3
  start_capture 1 || { echo "fallback: :7 unavailable" >>"$LOG"; exit 1; }
fi
trap 'kill $CAP 2>/dev/null' EXIT
exec /bin/bash "$BRIDGE/scripts/crd-fex-mirror-x7.sh"
