#!/bin/bash
# Repeatable GPU benchmark for the open stack: GLX fps, GLES and Vulkan scores.
XA=$(ps -eo pid,args | awk '/[\/]usr\/bin\/X /{print $1; exit}' | xargs -I{} sh -c "tr '\0' ' ' </proc/{}/cmdline" 2>/dev/null | grep -oE '/run/sddm/xauth_[A-Za-z0-9]+' | head -1)
E="DISPLAY=:0 XAUTHORITY=$XA LD_LIBRARY_PATH=/opt/mesa-open/lib/aarch64-linux-gnu LIBGL_DRIVERS_PATH=/opt/mesa-open/lib/aarch64-linux-gnu/dri GALLIUM_DRIVER=zink MESA_LOADER_DRIVER_OVERRIDE=zink VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/zz-powervr-open.json PVR_I_WANT_A_BROKEN_VULKAN_DRIVER=1"
echo "renderer: $(env $E glxinfo -B 2>/dev/null | grep -m1 'OpenGL renderer' | sed 's/.*: //')"
echo -n "glxgears: "; env $E timeout 10 glxgears -geometry 1200x1000+0+0 2>&1 | grep -oE '[0-9.]+ FPS' | tail -1
echo -n "glmark2-es2: "; env $E timeout 120 glmark2-es2 -b :duration=3 2>/dev/null | grep -oE 'glmark2 Score: [0-9]+' | tail -1
echo -n "vkmark: "; env $E timeout 120 vkmark -b :duration=2 2>/dev/null | grep -oE 'vkmark Score: [0-9]+' | tail -1
