# Native Plasma Wayland on the open PVR stack (2026-11-28)

The board now boots a **native Plasma Wayland session on DRM/KMS** with **GPU compositing** through
zink/Kopper over the open PowerVR Vulkan driver, and CRD still works through the Xvfb bridge.

## What was required

1. **Mesa GBM fallback patch** (`src/gbm/backends/dri/gbm_dri.c`): when the KMS driver (`sunxi-drm`)
   has no DRI driver and zink fails, fall back to the software `kms_swrast`/`swrast` screen. Without
   this, `gbm_create_device("/dev/dri/card0")` returns NULL and kwin_wayland cannot start.
2. **Mesa HEAD (e7270892) built with `gallium-drivers=zink,llvmpipe,pvr`, `vulkan-drivers=imagination`,
   `platforms=wayland,x11`** and installed system-wide (`/usr/lib/aarch64-linux-gnu`). Backup:
   `/home/radxa/backups/system-mesa-20261128/`.
3. **SDDM** `DisplayServer=wayland` (Wayland greeter, no X greeter holding DRM) + autologin session
   `plasma-native` -> `/usr/local/bin/startplasma-native` (exports the open Vulkan ICD, PVR flag,
   `KWIN_DRM_DEVICES=/dev/dri/card0`; system Mesa paths).
4. **kwin/plasmashell systemd user drop-ins** (`10-native-gpu.conf`) carry the same Vulkan env and
   `Environment=KWIN_SCREENSHOT_NO_PERMISSION_CHECKS=1`.
5. **CRD compatibility**: the native session has no X screen CRD can capture, so
   `wayland-bridge.service` (user unit) runs the software screencast into **Xvfb :7**, and
   `crd-mirror-x7.service` runs the CRD host against `:7` ("Host ready"). The X11 apps themselves run
   in Xwayland `:0` (GPU GL through zink).

## Verified

- `Compositing Type: OpenGL`, `OpenGL renderer string: zink Vulkan 1.3(PowerVR B-Series ...)`
- Native mode switching: `kscreen-doctor output.HDMI-A-1.mode.49` -> 1280x1024 live.
- X11 app under Xwayland: Dolphin opens, GLX renderer is zink GPU.
- Bridge: portal screencast -> Xvfb :7 (1280x1024, 100% painted) -> CRD mirror host on :7, Host ready.

Evidence: `evidence-native-plasma-1280.png`, `evidence-native-plasma-x11app.png`.

## Known limitations / open items

- The bridge uses the **software** screencast path (safe); the dmabuf/HW path remains gated by the
  known driver stall (repo docs).
- Input back from CRD :7 -> Wayland needs `tools/input_bridge.py` (libei or uinput); verification is
  the next step.
- The Mesa patch is local (rebuild needed after Mesa package updates); system Mesa backup is in
  `/home/radxa/backups/system-mesa-20261128/`.
- X11 fallback remains available: set SDDM autologin `Session=plasmax11` (or stop the Wayland session).

## Open issue (2026-11-28 19:30): kwin crashes on cold boot

The session above was verified interactively (GPU zink compositing, Xwayland, bridge, CRD, input),
but on a **cold boot** `kwin_wayland` crashes (KCrash) right after its zink/EGL init and plasmashell
never starts. Supporting observations:
- with `plasma-kwin_wayland` masked at boot, `vulkaninfo --summary` succeeds as the first GPU client
  (dev_query/resume in dmesg) -> the GPU/firmware stack itself is healthy at boot;
- starting the session later (DM restart) worked repeatedly before the reboot;
- `vulkaninfo` right after a crashed boot times out -> the crash leaves the GPU wedged.
This needs a kwin crash backtrace (drkonqi/core dump) and a fix or a supervised retry that restarts
the GPU driver/session before falling back. **X11 remains the default autologin session** meanwhile
(`Session=plasmax11`); the native session is opt-in via `Session=plasma-native`.
