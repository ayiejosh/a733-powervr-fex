# Nested Plasma Wayland session inside X11 (open stack, r8)

Why: `kwin_wayland` cannot take the DRM/KMS path on this board (Mesa has no GBM/EGL driver for
`sunxi-drm`; the vendor Mesa is the only one shipping `sunxi-drm_dri.so`). KWin 6.3 supports a
**windowed mode** (`--x11-display`), so a full Plasma Wayland session can run inside the X11 desktop as
a normal window. That gives the compatibility bridge without touching DRM:

- Plasma Wayland desktop runs (kwin_wayland windowed + plasmashell), visible on the X11 screen;
- X11 apps run inside it through Xwayland (started manually on `:2`; GLX works via llvmpipe);
- Wayland clients render inside it;
- input from the X11 side reaches the nested session (click to focus, Right Ctrl to grab; verified by
  typing into a nested `weston-terminal`);
- CRD (X11-only) mirrors `:0`, so the remote sees the nested Wayland desktop (fullscreen).

## Usage

```sh
# start (fullscreen 1920x1080 nested Plasma on the X11 display :0)
system/open-stack/nested-wayland/start.sh 1920 1080

# stop and restore the X11 Plasma shell
system/open-stack/nested-wayland/stop.sh
```

Logs/pids: `/home/radxa/open-perf/nested-wayland/`.

## Evidence

`evidence-nested-plasma-1280.png`: full-screen nested Plasma (panel, desktop icons, wallpaper) with a
weston-terminal (Wayland) and `glxgears` (X11 via Xwayland) inside, on the X11 screen.

## KDE session environment

`start.sh` exports `XDG_MENU_PREFIX=plasma-`, `KDE_FULL_SESSION=true`, `KDE_SESSION_VERSION=6`,
`XDG_CURRENT_DESKTOP=KDE`, `XDG_SESSION_TYPE=wayland` and runs `kbuildsycoca6` with them before
starting plasmashell. Without these, KService looks for `applications.menu` instead of
`plasma-applications.menu`: the application launcher and "Open With" dialogs come up **empty** and
clicking a folder icon raises an empty "Choose Application" dialog. With the env, Dolphin opens
folders and the launcher lists all apps (evidence: `evidence-nested-plasma-apps.png`).

## Qt software rendering (dialogs / System Settings)

Nested Wayland clients cannot create EGL contexts on this compositor (Mesa llvmpipe has no
`wl_drm` path with kwin windowed): Qt QML/Kirigami windows such as **System Settings, Display
Configuration, file dialogs** failed with `EGL not available` / `QRhiGles2: Failed to create
context` and never appeared. `start.sh` therefore exports `QT_QUICK_BACKEND=software`,
`QT_OPENGL=software`, `LIBGL_ALWAYS_SOFTWARE=1`; the Display Configuration KCM now opens
(evidence: `evidence-nested-display-config.png`). Resolution changes there do not resize the
nested windowed output - set the size with `start.sh W H`.

## Limitations

- Xwayland must be started with `-rootless`; without it the manual Xwayland maps a default
  640x480 black window on the nested desktop (this was the "black rectangle" artefact).
- Compositor and clients are **software-rendered** (llvmpipe) in this mode; GPU Vulkan still works for
  apps that use it when the open driver is bound (`PVRSRV_FP16`/ICD setup from the open stack).
- The nested session is a window on X11; DRM/Plasma session (KMS) is still blocked (see
  `open-driver-perf/WAYLAND-BRIDGE-PROBES-2026-11-28.md`).
- Input needs pointer focus on the nested window; Right Ctrl toggles input grab.
- Two plasmashell instances cannot run at once (same D-Bus name): `start.sh` stops the X11
  `plasma-plasmashell` before starting the nested one (`kwin_x11` stays for window management);
  `stop.sh` restarts it.
