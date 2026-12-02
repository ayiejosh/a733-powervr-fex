#!/bin/bash
# One-shot SDR/HDR measurement; run manually after a cold boot.
OUT=/home/radxa/hdr-cold-results.txt
XAUTH=$(ls /run/user/1000/xauth_* 2>/dev/null | head -1)
run_glx() {
  sudo -u radxa env DISPLAY=:0 XAUTHORITY="$XAUTH" \
    LD_LIBRARY_PATH=/opt/mesa-native/lib/aarch64-linux-gnu \
    LIBGL_DRIVERS_PATH=/opt/mesa-native/lib/aarch64-linux-gnu/dri \
    GALLIUM_DRIVER=zink MESA_LOADER_DRIVER_OVERRIDE=zink \
    VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/zz-powervr-open.json \
    PVR_I_WANT_A_BROKEN_VULKAN_DRIVER=1 timeout 8 \
    glxgears -geometry 1280x1024+0+0 2>&1 | grep -oE '[0-9.]+ FPS' | tail -1
}
run_glmark() {
  sudo -u radxa env XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=wayland-0 \
    LD_LIBRARY_PATH=/opt/mesa-native/lib/aarch64-linux-gnu \
    LIBGL_DRIVERS_PATH=/opt/mesa-native/lib/aarch64-linux-gnu/dri \
    VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/zz-powervr-open.json \
    PVR_I_WANT_A_BROKEN_VULKAN_DRIVER=1 timeout 180 \
    glmark2-wayland -b :duration=3 2>/dev/null | grep -oE 'glmark2 Score: [0-9]+' | tail -1
}
sudo -u radxa env XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=wayland-0 open-stack-hdr off >/dev/null 2>&1; sleep 2
{ echo "date=$(date -Is)"; echo "SDR glxgears: $(run_glx)"; echo "SDR glmark: $(run_glmark)"; } | tee "$OUT"
sudo -u radxa env XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=wayland-0 open-stack-hdr on >/dev/null 2>&1; sleep 2
{ echo "HDR glxgears: $(run_glx)"; echo "HDR glmark: $(run_glmark)"; } | tee -a "$OUT"
sudo -u radxa env XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=wayland-0 open-stack-hdr off >/dev/null 2>&1
