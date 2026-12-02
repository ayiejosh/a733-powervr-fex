#!/bin/bash
# End-to-end compatibility smoke test for the open PowerVR stack.
PASS=0; FAIL=0
ok(){ printf 'PASS  %s\n' "$*"; PASS=$((PASS+1)); }
no(){ printf 'FAIL  %s\n' "$*"; FAIL=$((FAIL+1)); }
XA=$(ps -eo pid,args | awk '/[\/]usr\/bin\/X /{print $1; exit}' | xargs -I{} sh -c "tr '\0' ' ' </proc/{}/cmdline" 2>/dev/null | grep -oE '/run/sddm/xauth_[A-Za-z0-9]+' | head -1)
E="DISPLAY=:0 XAUTHORITY=$XA LD_LIBRARY_PATH=/opt/mesa-open/lib/aarch64-linux-gnu LIBGL_DRIVERS_PATH=/opt/mesa-open/lib/aarch64-linux-gnu/dri GALLIUM_DRIVER=zink MESA_LOADER_DRIVER_OVERRIDE=zink VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/zz-powervr-open.json PVR_I_WANT_A_BROKEN_VULKAN_DRIVER=1"

[ "$(cat /var/lib/open-stack-health/boot-mode 2>/dev/null)" = open ] && ok "boot-mode=open" || no "boot-mode not open"
[ "$(basename "$(readlink -f /sys/bus/platform/devices/1800000.gpu/driver 2>/dev/null)")" = powervr ] && ok "powervr driver bound" || no "open GPU driver not bound"
pgrep -x kwin_x11 >/dev/null && pgrep -x plasmashell >/dev/null && ok "KWin+Plasma running" || no "session incomplete"
sudo DISPLAY=:0 XAUTHORITY=$XA scrot -o /tmp/smoke.png >/dev/null 2>&1 && runuser -u radxa -- env HOME=/home/radxa python3 -c "
import sys
from PIL import Image
im=Image.open('/tmp/smoke.png').convert('L'); a=list(im.getdata())
sys.exit(0 if 100*sum(1 for p in a if p>12)/len(a) > 50 else 1)" && ok "desktop painted" || no "desktop not painted"
R=$(sudo env $E timeout 8 glxgears -geometry 800x600+0+0 2>&1 | grep -oE '[0-9.]+ FPS' | tail -1 | cut -d' ' -f1)
awk -v r="${R:-0}" 'BEGIN{exit !(r>=45)}' && ok "glxgears ${R} fps" || no "glxgears ${R:-none} fps"
sudo env $E vulkaninfo --summary 2>/dev/null | grep -qi 'powervr' && ok "Vulkan open ICD visible" || no "Vulkan ICD missing"
if [ -x /opt/fex-test/bin/FEX ]; then FEX_ROOTFS=/home/radxa/crd-rootfs /opt/fex-test/bin/FEX /home/radxa/crd-rootfs/bin/true && ok "FEX x86 execution" || no "FEX failed"; else no "FEX missing"; fi
timeout 10 /home/radxa/crd-rootfs/usr/bin/python3 -c "print(6*7)" 2>/dev/null | grep -qx 42 && ok "binfmt x86 rootfs app" || no "binfmt rootfs app failed"
if [ -x /usr/bin/box64 ]; then BOX64_LOG=0 BOX64_AVX=0 BOX64_AVX2=0 box64 /home/radxa/crd-rootfs/bin/ls / >/dev/null 2>&1 && ok "box64 x86 execution" || no "box64 failed"; fi
XDG_RUNTIME_DIR=/run/user/1000 wpctl status 2>/dev/null | grep -q 'Built-in Audio' && ok "PipeWire audio sink" || no "audio sink missing"
for u in crd-mirror-x0 crd-mirror-x0-acct2 crd-audio-jon crd-audio-acct2 crd-x0-watchdog.timer; do
  systemctl is-active --quiet "$u" && ok "unit $u" || no "unit $u inactive"
done
runuser -u radxa -- env HOME=/home/radxa WINEPREFIX=/home/radxa/wp-test WINEDEBUG=-all timeout 25 wine cmd /c echo smoke-ok 2>/dev/null | tr -d "\r" | grep -qx smoke-ok && ok "Wine/Hangover x86 app" || no "Wine/Hangover failed"
[ "$(cat /sys/class/devfreq/3600000.npu/governor 2>/dev/null)" = performance ] && ok "GPU performance governor" || no "GPU governor not performance"
T=$(for z in /sys/class/thermal/thermal_zone*/temp; do cat "$z" 2>/dev/null; done | sort -n | tail -1)
awk -v t="${T:-0}" 'BEGIN{exit !(t>0 && t<85000)}' && ok "thermals <85C" || no "thermal high ($((T/1000))C)"
findmnt / -o OPTIONS -n | grep -q noatime && ok "root mounted noatime" || no "root not noatime"
[ -e "/lib/modules/$(uname -r)/extra/powervr/powervr.ko" ] && ok "powervr module for running kernel" || no "powervr module missing for $(uname -r)"
sudo /usr/local/sbin/open-stack-integrity.sh verify >/dev/null 2>&1 && ok "integrity manifest" || no "integrity mismatch"
[ "$(systemctl --failed --no-legend | wc -l)" -eq 0 ] && ok "no failed units" || no "failed units present"
echo "----"
echo "PASS=$PASS FAIL=$FAIL"
exit $([ "$FAIL" -eq 0 ] && echo 0 || echo 1)
