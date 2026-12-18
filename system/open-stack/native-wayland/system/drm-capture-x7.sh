#!/bin/bash
# Own high-fps capture: KMS scanout -> GPU convert -> Xvfb :7 (no KWin ScreenCast).
B=/home/radxa/wayland-x11-bridge
AUTH=$B/run/xauth7
mkdir -p "$B/run"
rm -f "$AUTH"
xauth -f "$AUTH" add :7 . "$(openssl rand -hex 16)" >/dev/null 2>&1
chown radxa:radxa "$AUTH" 2>/dev/null; chmod 600 "$AUTH" 2>/dev/null
/usr/bin/Xvfb :7 -screen 0 1280x1024x24 -shmem -nolisten tcp -nocursor -auth "$AUTH" &
XV=$!
cleanup(){ kill $XV 2>/dev/null; }
trap cleanup EXIT
trap 'exit 0' TERM INT
for _i in $(seq 1 50); do [ -S /tmp/.X11-unix/X7 ] && break; sleep 0.1; done
disown 2>/dev/null || true
su -s /bin/sh radxa -c "DISPLAY=:7 XAUTHORITY=$AUTH xsetroot -cursor_name left_ptr" 2>/dev/null || true
su -s /bin/sh radxa -c "XCURSOR_PATH=/usr/share/icons XCURSOR_THEME=breeze XCURSOR_SIZE=24 DISPLAY=:7 XAUTHORITY=$AUTH /usr/local/bin/setcursor :7" 2>/dev/null || true
SOFT=""; [ "${CAPTURE_SOFTWARE:-0}" = "1" ] && SOFT="LIBGL_ALWAYS_SOFTWARE=1 GALLIUM_DRIVER=llvmpipe"
# Xorg renders in place (same fb id); KWin Wayland flips buffers.
ALWAYS=1
pgrep -x kwin_wayland >/dev/null 2>&1 && ALWAYS=0
while :; do
  taskset -c 6-7 env CAPTURE_ALWAYS=$ALWAYS $SOFT DISPLAY=:7 XAUTHORITY="$AUTH" \
    LD_LIBRARY_PATH=/opt/mesa-native/lib/aarch64-linux-gnu \
    LIBGL_DRIVERS_PATH=/opt/mesa-native/lib/aarch64-linux-gnu/dri \
    VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/zz-powervr-open.json \
    PVR_I_WANT_A_BROKEN_VULKAN_DRIVER=1 \
    /usr/local/bin/drm-capture :7 0
  rc=$?
  echo "drm-capture :7 exited rc=$rc; retrying in 2s" >&2
  sleep 2
done
