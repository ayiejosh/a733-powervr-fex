#!/bin/bash
# Experimental single X11 capture screen: rootful Xwayland + GPU KMS mirror.
# X11-only readers (x11grab, CRD host, ...) use the Xwayland display; no Xvfb.
# Usage: xwayland-capture-screen [DISPLAY] [MODE] [GEOM]
set -euo pipefail
DISP="${1:-:8}"
MODE="${2:-fullscreen}"
GEOM="${3:-}"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
export WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}"
export DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-unix:path/$XDG_RUNTIME_DIR/bus}"
NUM="${DISP#:}"
XW_SCRIPT=/usr/local/bin/xwayland-screen
MIRROR_START=/usr/local/bin/kms-x11-mirror-start
MIN_JS=/usr/local/share/a733/kwin-minimize-xwayland.js
if [ ! -e "/tmp/.X11-unix/X$NUM" ]; then
  nohup "$XW_SCRIPT" "$DISP" "$MODE" $GEOM >"/tmp/xwayland-capture$NUM.log" 2>&1 &
  for i in $(seq 1 50); do
    DISPLAY="$DISP" xdpyinfo >/dev/null 2>&1 && break
    sleep 0.2
  done
fi
DISPLAY="$DISP" xdpyinfo >/dev/null 2>&1 || { echo "$DISP unavailable" >&2; exit 1; }
# Give KWin a moment to map the Xwayland toplevel before loading the minimizer.
sleep 2
if [ -x "$XW_SCRIPT" ] && [ -f "$MIN_JS" ]; then
  qdbus6 org.kde.KWin /Scripting loadScript "$MIN_JS" >/dev/null 2>&1 || true
  qdbus6 org.kde.KWin /Scripting start >/dev/null 2>&1 || true
fi
nohup sudo "$MIRROR_START" "$DISP" >/tmp/kms-mirror-capture.log 2>&1 &
echo "capture screen ready: DISPLAY=$DISP"
