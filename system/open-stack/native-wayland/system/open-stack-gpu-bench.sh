#!/bin/bash
# Repeatable GPU benchmark for the open stack: GLX fps, GLES and Vulkan scores.
XA=$(ps -eo pid,args | awk '/[\/]usr\/bin\/X /{print $1; exit}' | xargs -I{} sh -c "tr '\0' ' ' </proc/{}/cmdline" 2>/dev/null | grep -oE '/run/sddm/xauth_[A-Za-z0-9]+' | head -1)
E="DISPLAY=:0 XAUTHORITY=$XA LD_LIBRARY_PATH=/opt/mesa-open/lib/aarch64-linux-gnu LIBGL_DRIVERS_PATH=/opt/mesa-open/lib/aarch64-linux-gnu/dri GALLIUM_DRIVER=zink MESA_LOADER_DRIVER_OVERRIDE=zink VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/zz-powervr-open.json PVR_I_WANT_A_BROKEN_VULKAN_DRIVER=1"
echo "renderer: $(env $E glxinfo -B 2>/dev/null | grep -m1 'OpenGL renderer' | sed 's/.*: //')"
GX=$(env $E timeout 10 glxgears -geometry 1200x1000+0+0 2>&1 | grep -oE '[0-9.]+ FPS' | tail -1 | cut -d" " -f1)
GM=$(env $E timeout 120 glmark2-es2 -b :duration=3 2>/dev/null | grep -oE 'glmark2 Score: [0-9]+' | tail -1 | awk "{print \$3}")
VK=$(env $E timeout 120 vkmark -b :duration=2 2>/dev/null | grep -oE 'vkmark Score: [0-9]+' | tail -1 | awk "{print \$3}")
echo "glxgears: ${GX:-none} fps"
echo "glmark2-es2: ${GM:-none}"
echo "vkmark: ${VK:-none}"
if [ "${1:-}" = "--check" ]; then
  python3 - "$GX" "$GM" "$VK" <<"PY"
import json, sys
b = json.load(open("/home/radxa/a733-powervr-fex/system/open-stack/native-wayland/benchmarks/baseline.json"))
gx, gm, vk = (float(x) for x in sys.argv[1:4])
lim = {"glxgears": b["gpu"]["glxgears_fps"] * 0.85,
       "glmark2-es2": b["gpu"]["glmark2_es2_score"] * 0.85,
       "vkmark": b["gpu"]["vkmark_score"] * 0.85}
bad = [k for k, v in (("glxgears", gx), ("glmark2-es2", gm), ("vkmark", vk)) if v < lim[k]]
for k, v in (("glxgears", gx), ("glmark2-es2", gm), ("vkmark", vk)):
    print(("FAIL " if k in bad else "PASS ") + k + " %.1f (min %.1f)" % (v, lim[k]))
sys.exit(1 if bad else 0)
PY
fi
