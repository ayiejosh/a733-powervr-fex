#!/bin/bash
# Single-screen CRD capture: rootful Xwayland :99 + GPU KMS mirror.
# Runs as root. Xwayland is owned by radxa; its KWin toplevel is minimized so
# the Wayland scanout does not contain the mirrored capture screen.
BRIDGE=/home/radxa/wayland-x11-bridge
LOG=/tmp/crd-capture-x99.log
DISP=":99"
RUNTIME=/run/user/1000
echo "capture -> Xwayland $DISP $(date +%T)" >>"$LOG"
systemctl stop crd-mirror-x0 2>/dev/null
# Runs a command as the session user inside the Wayland session environment.
as_user() {
  sudo -u radxa env XDG_RUNTIME_DIR="$RUNTIME" WAYLAND_DISPLAY=wayland-0 \
    DBUS_SESSION_BUS_ADDRESS="unix:path=$RUNTIME/bus" "$@"
}
# Waits for KWin and the Wayland socket to be ready.
wait_kwin() {
  local i
  for i in $(seq 1 60); do
    pgrep -x kwin_wayland >/dev/null 2>&1 && [ -S "$RUNTIME/wayland-0" ] && return 0
    sleep 1
  done
  echo "capture: kwin/wayland not ready after 60s" >>"$LOG"
  return 1
}
# Minimizes the Xwayland toplevel via KWin scripting so the mirror is not recursive.
minimize_xwayland() {
  local i
  for i in 1 2 3; do
    as_user qdbus6 org.kde.KWin /Scripting loadScript \
      /usr/local/share/a733/kwin-minimize-xwayland.js >/dev/null 2>&1 || true
    as_user qdbus6 org.kde.KWin /Scripting start >/dev/null 2>&1 || true
    sleep 1
  done
}
# Kills the Xwayland and mirror children on exit.
cleanup() {
  kill "$MIRROR" "$XW" 2>/dev/null
  wait 2>/dev/null
  exit 0
}
trap cleanup TERM INT
trap 'kill "$XW" "$MIRROR" 2>/dev/null' EXIT
wait_kwin || exit 1
# Clears a stale X11 socket left by a crashed Xwayland.
pgrep -f '^Xwayland :99 ' >/dev/null 2>&1 || rm -f /tmp/.X11-unix/X99
# Rootful Xwayland runs as root with software glamor: the X11 screen is plain
# memory, so CRD/X11 capture is fast, and root XShm matches the root drm-capture.
env XDG_RUNTIME_DIR="$RUNTIME" WAYLAND_DISPLAY=wayland-0 \
  DBUS_SESSION_BUS_ADDRESS="unix:path=$RUNTIME/bus" XWAYLAND_EXTRA_ARGS="-glamor off" \
  /usr/local/bin/xwayland-screen "$DISP" native-fullscreen >>"$LOG" 2>&1 &
XW=$!
# Waits until the X11 display answers.
for i in $(seq 1 100); do
  DISPLAY="$DISP" xdpyinfo >/dev/null 2>&1 && break
  kill -0 "$XW" 2>/dev/null || { echo "capture: Xwayland $DISP exited early" >>"$LOG"; exit 1; }
  sleep 0.2
done
DISPLAY="$DISP" xdpyinfo >/dev/null 2>&1 || { echo "capture: $DISP unavailable" >>"$LOG"; exit 1; }
sleep 2
minimize_xwayland
# Supervises the GPU mirror while Xwayland is alive.
while kill -0 "$XW" 2>/dev/null; do
  DISPLAY="$DISP" CAPTURE_ALWAYS=1 \
    LD_LIBRARY_PATH=/opt/mesa-native/lib/aarch64-linux-gnu \
    LIBGL_DRIVERS_PATH=/opt/mesa-native/lib/aarch64-linux-gnu/dri \
    VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/zz-powervr-open.json \
    PVR_I_WANT_A_BROKEN_VULKAN_DRIVER=1 \
    /usr/local/bin/drm-capture "$DISP" 0 >>"$LOG" 2>&1 &
  MIRROR=$!
  wait "$MIRROR"
  rc=$?
  echo "capture: drm-capture exited rc=$rc" >>"$LOG"
  kill -0 "$XW" 2>/dev/null || break
  sleep 2
done
echo "capture: Xwayland exited; service will restart" >>"$LOG"
exit 1
