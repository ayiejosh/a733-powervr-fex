#!/bin/bash
# Run a rootful Xwayland X11 screen inside the current Wayland session.
# Usage: xwayland-screen [DISPLAY] [MODE] [GEOM]
#   MODE: windowed (default, decorated), borderless, fullscreen, native-fullscreen
#   GEOM: WxH (default 1024x768, or the current output for fullscreen)
set -euo pipefail
DISP="${1:-:8}"
MODE="${2:-windowed}"
GEOM="${3:-}"
NUM="${DISP#:}"
[ -e "/tmp/.X11-unix/X$NUM" ] && { echo "display $DISP already in use" >&2; exit 1; }
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
export WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}"
export DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-unix:path/$XDG_RUNTIME_DIR/bus}"
export LD_LIBRARY_PATH="/opt/mesa-native/lib/aarch64-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export LIBGL_DRIVERS_PATH="/opt/mesa-native/lib/aarch64-linux-gnu/dri"
export VK_ICD_FILENAMES="/usr/share/vulkan/icd.d/zz-powervr-open.json"
export PVR_I_WANT_A_BROKEN_VULKAN_DRIVER=1
case "$MODE" in
  windowed) GEOM="${GEOM:-1024x768}"; EXTRA="-decorate" ;;
  borderless) GEOM="${GEOM:-1024x768}"; EXTRA="" ;;
  fullscreen)
    # Borderless full-size window covering the output. Do not use Xwayland's
    # -fullscreen: KWin direct scanout then hides Xwayland's GLX/EGL surfaces
    # from KMS capture and the GPU mirror.
    if [ -z "$GEOM" ]; then
      GEOM=$(env QT_QPA_PLATFORM=wayland kscreen-doctor -o 2>/dev/null |
        sed 's/\x1b\[[0-9;]*m//g' |
        sed -n 's/.*Geometry: *[0-9]*,[0-9]* *\([0-9]*x[0-9]*\).*/\1/p' | head -1)
    fi
    GEOM="${GEOM:-1280x1024}"; EXTRA="" ;;
  native-fullscreen)
    if [ -z "$GEOM" ]; then
      GEOM=$(env QT_QPA_PLATFORM=wayland kscreen-doctor -o 2>/dev/null |
        sed 's/\x1b\[[0-9;]*m//g' |
        sed -n 's/.*Geometry: *[0-9]*,[0-9]* *\([0-9]*x[0-9]*\).*/\1/p' | head -1)
    fi
    GEOM="${GEOM:-1280x1024}"; EXTRA="-fullscreen" ;;
  *) echo "mode must be windowed|borderless|fullscreen|native-fullscreen" >&2; exit 2 ;;
esac
echo "Xwayland $DISP $MODE geometry=$GEOM"
# shellcheck disable=SC2086
exec /usr/bin/Xwayland "$DISP" -geometry "$GEOM" $EXTRA -ac -nolisten tcp ${XWAYLAND_EXTRA_ARGS:-}
