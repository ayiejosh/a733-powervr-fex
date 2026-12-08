#!/bin/bash
set -euo pipefail
R="${1:-/mnt/sdcard/r9-vendor-open/rootfs}"

# The vendor profile hides the Plasma Wayland session; the open profile keeps it.
if chroot "$R" /usr/bin/dpkg-divert --list 2>/dev/null | grep -q 'plasma.desktop.*task-a733-xorg'; then
  chroot "$R" /usr/bin/dpkg-divert --remove --rename --package task-a733-xorg \
    /usr/share/wayland-sessions/plasma.desktop
fi

# Open kernel module and firmware.
install -D -m 644 /lib/modules/6.6.98-8-aw2511/extra/powervr/powervr.ko \
  "$R/lib/modules/6.6.98-8-aw2511/extra/powervr/powervr.ko"
mkdir -p "$R/lib/firmware/powervr"
cp -a /lib/firmware/powervr/. "$R/lib/firmware/powervr/"
install -D -m 644 /etc/modprobe.d/powervr-perf.conf "$R/etc/modprobe.d/powervr-perf.conf"

# Open Mesa / Vulkan userspace and helper scripts.
for d in opt/mesa-open opt/mesa-native usr/local/lib; do
  mkdir -p "$R/$d"
  cp -a "/$d/." "$R/$d/"
done
for f in open-driver-select.sh open-stack-libs.sh open-stack-guard.sh \
         open-stack-smoke.sh open-stack-gpu-bench.sh open-boot-revert.sh \
         fan-curve.sh gpu-fw-guard.sh; do
  [ -e "/usr/local/sbin/$f" ] && install -D -m 755 "/usr/local/sbin/$f" "$R/usr/local/sbin/$f"
done
for f in startplasma-native startplasma-open startplasma-soft startplasma-wayland-open \
         startplasma-wayland-zink startplasma-x11-zink; do
  [ -e "/usr/local/bin/$f" ] && install -D -m 755 "/usr/local/bin/$f" "$R/usr/local/bin/$f"
done

# Open stack / fan units (keep vendor units, add these on top).
mkdir -p "$R/etc/systemd/system"
for f in fan-curve.service open-driver-select.service open-stack-guard.service \
         mesa-open-boot-check.service pvrsrvkm-load.service gpu-fw-guard.service \
         gpu-power.service gpu-test-guard.service; do
  [ -e "/etc/systemd/system/$f" ] && install -m 644 "/etc/systemd/system/$f" "$R/etc/systemd/system/$f"
done
mkdir -p "$R/etc/systemd/system/display-manager.service.d"
[ -e /etc/systemd/system/display-manager.service.d/30-a733-drm-device.conf ] && \
  install -m 644 /etc/systemd/system/display-manager.service.d/30-a733-drm-device.conf \
    "$R/etc/systemd/system/display-manager.service.d/30-a733-drm-device.conf"

# Fan: vendor rule selects automatic PWM; keep manual mode for our curve.
mkdir -p "$R/etc/udev/rules.d"
cat > "$R/etc/udev/rules.d/91-pwm-fan-manual.rules" <<'RULE'
ACTION=="add", SUBSYSTEM=="hwmon", ATTR{name}=="pwmfan", ATTR{pwm1_enable}="1"
RULE

# Open desktop policy: compositing on and Wayland session available.
mkdir -p "$R/etc/xdg"
cat > "$R/etc/xdg/kwinrc" <<'KWR'
[Compositing]
AllowTearing=false
Backend=OpenGL
Enabled=true
KWR
[ -e /etc/sddm.conf ] && install -m 644 /etc/sddm.conf "$R/etc/sddm.conf"
mkdir -p "$R/etc/sddm.conf.d"
[ -e /etc/sddm.conf.d/autologin.conf ] && \
  install -m 644 /etc/sddm.conf.d/autologin.conf "$R/etc/sddm.conf.d/autologin.conf"

# Start in open mode; vendor mode can be selected by changing this file.
mkdir -p "$R/var/lib/open-stack-health"
echo open > "$R/var/lib/open-stack-health/boot-mode"

echo "open layer applied to $R"
