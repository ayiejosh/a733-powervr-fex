# r9 vendor rootfs + open-stack layer

Built 2026-12-07 on the Cubie A7A.

## Base

Source: `radxa-a733_trixie_kde_r9.rootfs.tar.xz` from the r9 release.

The base contains the full r9 package set, including:

- `task-a733 0.2.14`
- `task-a733-xorg 0.2.14`
- `task-allwinner 0.2.14`
- `chromium-browser-sunxi 120.0.6099.224-6`
- vendor `xserver-xorg-img-bxm` and `xserver-xorg-img-bxm-1.21.1-2.deb`
- kernel `6.6.98-8-aw2511`
- the vendor `plasma.desktop` diversion and `[Compositing] Enabled=false`

## Open layer

`apply-open-layer.sh` adds the open stack on top:

- `powervr.ko` for `6.6.98-8-aw2511` and its firmware
- `/opt/mesa-open`, `/opt/mesa-native`, `/usr/local/lib`
- `open-driver-select`, `open-stack-libs`, open guard/smoke scripts
- open systemd units and display-manager DRM drop-in
- fan curve with udev override for manual PWM
- `/etc/xdg/kwinrc` with compositing enabled
- `plasma.desktop` diversion removed; the Wayland session is available
- `/var/lib/open-stack-health/boot-mode` set to `open`

The vendor packages remain installed. Select vendor at boot with:

```sh
echo vendor > /var/lib/open-stack-health/boot-mode
```

Select open again with:

```sh
echo open > /var/lib/open-stack-health/boot-mode
```

## Validation done

- `dpkg --audit` clean inside the chroot.
- `task-a733`, `task-a733-xorg`, `chromium-browser-sunxi` installed.
- `powervr.ko` vermagic matches `6.6.98-8-aw2511`.
- `plasma.desktop` restored (not diverted).
- Open units enabled offline with `systemctl --root`.
- `depmod` and `ldconfig` regenerated.

## Not done

- This is a rootfs, not a bootable partition image.
- Neither vendor nor open mode has been boot-tested from this rootfs.
- A separate medium/image is required to validate both modes without touching the running rootfs.

## Notes

- Vendor mode keeps the vendor `kwinrc` state? The open layer currently sets compositing on. If vendor mode needs the vendor config, use the pristine r9 rootfs or restore `/etc/xdg/kwinrc` from `task-a733-xorg`.
- The fan udev rule `91-pwm-fan-manual.rules` keeps `pwm1_enable=1`; vendor `90-pwm-fan-enable.rules` sets automatic mode 2 at device add. The later rule wins.
