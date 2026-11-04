# Open Mesa as the system GL/EGL/GBM/Vulkan while the open driver is bound

The open stack (open `powervr` kernel driver + the Mesa in `../../mesa/`) is installed next to the
vendor stack, in its own prefix, and switched on only while the open kernel driver is bound.

**Status 2026-11-04:** the board still boots the vendor driver; the open stack is switched to by hand
(`open-driver-perf/tools/verify/switch-safe.sh open`) and `mesa-open-boot-check.service` turns these
libraries off again at boot. PR #13 (`open-driver-perf/PR13-OBJECTIVES.md`) makes an open-stack
Plasma Wayland boot the default with an automatic vendor fallback; after that change the notes below
apply at every boot.

Why system configuration and not environment variables: `kwin_wayland` has file capabilities
(`cap_sys_nice`), so it runs in secure mode. The dynamic linker then ignores `LD_LIBRARY_PATH` and the
Vulkan loader ignores `VK_ICD_FILENAMES`, and kwin would load the vendor `libgbm`/`libEGL` from
`/usr/local/lib` (listed by `/etc/ld.so.conf.d/00_xserver-xorg-img-bxm.conf`).

- **`open-stack-libs.sh on|off|status`** (`/usr/local/sbin/`). `on` writes
  `/etc/ld.so.conf.d/00-mesa-open.conf` (the open Mesa, then the system library directories; it sorts
  before the vendor entry), copies the open Vulkan ICD to `/etc/vulkan/icd.d/`, sets
  `PVR_I_WANT_A_BROKEN_VULKAN_DRIVER=1` in `/etc/environment.d/`, renames the vendor Vulkan driver's
  manifest (`/usr/share/vulkan/icd.d/img_icd.json`) aside, and runs `ldconfig`. `off` undoes all
  four. The Vulkan loader loads every manifest it finds, and with the open kernel driver bound the
  vendor `libVK_IMG.so` crashes Vulkan X11 clients (`vkcube --wsi xcb`); a same-named manifest in
  `/etc` does not mask it, so it has to leave the search path. `open-driver-perf/tools/verify/switch-safe.sh` calls `on` after the open driver binds and
  `off` before the vendor stack comes back.
- **`mesa-open-boot-check.service`** runs `open-stack-libs.sh off` at boot, before the display
  manager, unless the open driver is bound. The board boots on the vendor driver, so a switch left
  on (power loss, a reboot from the wedge guard) never reaches the vendor desktop.

With the open driver bound, Plasma Wayland's kwin opens GBM on the display device (`card0`,
`sunxi-drm`). No driver matches it, so Mesa falls back to kmsro: zink renders on the PowerVR and KMS
dumb buffers are scanned out. No Mesa change is needed for that. The vendor X11 session's
`MESA_LOADER_DRIVER_OVERRIDE=zink` must not reach that session (GBM on `card0` fails with it).

## Install

### Boot health check, stage 0 (PR13 objective 1, log-only)

`open-health-check.service` runs once after the display manager, checks the open stack in a fixed
order (DRM/module precheck first, then GL/EGL), logs everything to the journal and
`/var/log/open-stack/health.log`, and records `/var/lib/open-stack-health/state`
(`open-success`/`open-failed`/`vendor-fallback`; a vendor boot is not a failed open boot). Stage 0
does not reboot, switch drivers or enable/disable the open libraries; it is harmless on the vendor
desktop (records `vendor-fallback`). Test mode: `OPEN_HEALTH_TEST_FAIL=driver|gl` only logs/marks.
Manual reset: `sudo /usr/local/sbin/open-health-check.sh --reset` (status with `--status`).

```sh
sudo install -m 755 open-health-check.sh /usr/local/sbin/
sudo install -m 644 open-health-check.service /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable open-health-check
# revert: sudo systemctl disable --now open-health-check; sudo rm -f\
#   /etc/systemd/system/open-health-check.service /usr/local/sbin/open-health-check.sh;\
#   sudo rm -rf /var/lib/open-stack-health /var/log/open-stack
```

```sh
# Mesa from the PR #12 tree, in its own prefix (glvnd off: it ships its own libEGL/libgbm)
meson setup build-open --prefix=/opt/mesa-open -Dlibdir=lib/aarch64-linux-gnu -Dbuildtype=release \
  -Dgallium-drivers=zink,pvr -Dvulkan-drivers=imagination -Dplatforms=wayland,x11 -Dgbm=enabled \
  -Dglvnd=disabled -Dglx=dri -Dvideo-codecs= -Dvalgrind=disabled -Dteflon=false -Dbuild-tests=false \
  -Dgallium-rusticl=false
ninja -C build-open && sudo ninja -C build-open install
# meson also installs its bundled expat and zlib; they are older than the system ones
sudo rm -f /opt/mesa-open/lib/aarch64-linux-gnu/libexpat.so* /opt/mesa-open/lib/aarch64-linux-gnu/libz.so*
sudo install -m 755 open-stack-libs.sh /usr/local/sbin/
sudo install -m 644 mesa-open-boot-check.service /etc/systemd/system/
sudo systemctl enable mesa-open-boot-check
```

Undo: `sudo systemctl disable mesa-open-boot-check`, remove the two files, `sudo rm -rf /opt/mesa-open`.

## Launchers

`emulation/wrappers/d3drun` and `glrun` and `fex/chrome-fex-gpu.sh` were written for the vendor
stack. They now follow the bound driver: on the open driver `d3drun` uses the open Vulkan manifest
and wine's own wined3d, drawing on the GPU through zink (DXVK-Sarek v1.12.0 currently crashes after
device creation on both stacks with Hangover 11.16, an open item), `glrun` runs
the program unchanged (the system GL is already zink on the GPU), and the FEX Chrome launcher uses the
session's X display and auth file (Xwayland under Plasma Wayland has its own).
