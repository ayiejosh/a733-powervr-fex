#!/bin/bash
# GPU-backed X11 screen inside the current Wayland session (rootful Xwayland).
set -euo pipefail
DISP="${1:-:8}"
GEOM="${2:-1024x768}"
NUM="${DISP#:}"
[ -e "/tmp/.X11-unix/X$NUM" ] && { echo "display $DISP already in use" >&2; exit 1; }
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
export WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}"
export LD_LIBRARY_PATH="/opt/mesa-native/lib/aarch64-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export LIBGL_DRIVERS_PATH="/opt/mesa-native/lib/aarch64-linux-gnu/dri"
export VK_ICD_FILENAMES="/usr/share/vulkan/icd.d/zz-powervr-open.json"
export PVR_I_WANT_A_BROKEN_VULKAN_DRIVER=1
# Windowed keeps compositing; fullscreen direct scanout hides it from KMS capture.
exec /usr/bin/Xwayland "$DISP" -geometry "$GEOM" -decorate -ac -nolisten tcp
