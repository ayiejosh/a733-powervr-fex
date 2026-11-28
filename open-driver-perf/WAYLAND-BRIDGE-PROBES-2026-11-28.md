# X11 <-> Wayland bridge probes (open stack, r8, 2026-11-28)

Goal: find what is needed for the two compatibility directions:
- X11-only apps under a Wayland desktop (Xwayland),
- Wayland desktop visible/usable from X11 (the `wayland-x11-bridge` Xvfb mirror for CRD),
- and (bonus) Wayland apps inside X11 via a nested compositor.

## Probe matrix and results

| probe | result |
|---|---|
| nested **weston on X11** (`weston --backend=x11-backend.so --xwayland`) | **works**: window on the X11 desktop, renderer `zink Vulkan ... PowerVR`, Wayland clients run |
| Xwayland inside nested weston (`:1`) | starts, but **no GL visuals** (`couldn't get an RGB, Double-buffered visual`) |
| `kwin_wayland --drm` started outside a logind session | refuses: `Could not determine the active graphical session`; DRM open fails |
| `kwin_wayland` via SDDM (X11 greeter, autologin) | `drmSetMaster failed: Device or resource busy` (greeter X / kmscon hold master) |
| `kwin_wayland` via SDDM **Wayland greeter** (`DisplayServer=wayland`) | no Xorg started, but `kwin_core: Failed to create gbm device for "/dev/dri/card0"` |
| same + user drop-in giving kwin `/opt` Mesa zink env and open ICD | same GBM failure |
| standalone `gbm_create_device`+EGL on `/dev/dri/card0` | **works** with system Mesa and with `/usr/local` Mesa; `/opt` open Mesa needs `VK_ICD_FILENAMES`/`PVR_I_WANT_A_BROKEN_VULKAN_DRIVER` exported (zink pdev) |
| DRM master holders observed | `kmscon` (console), SDDM greeter `Xorg`, occasionally `D`-state X after failed switches |
| GPU health during probes | 0 job timeouts, no D-state at the end |

## What this means

1. **DRM master is exclusive and logind-managed.** Xorg/kmscon hold it; a compositor cannot steal it,
   only logind revocation (session/VT switch) or the holder's exit releases it. SDDM's X11 greeter was
   the recurring holder; `kmsconvt@tty1` is now masked.
2. **The hard wall for Wayland is GBM/EGL on the KMS node.** `kwin_wayland` needs
   `gbm_create_device(/dev/dri/card0)` + EGL; it fails inside the session even when a standalone
   gbm/EGL creation succeeds. System Mesa has no `sunxi-drm` DRI driver mapping for the KMS node;
   the only build shipping `sunxi-drm_dri.so` is the vendor Mesa in `/usr/local/lib`, which pairs
   with the vendor kernel stack.
3. **Nested Wayland works** (weston X11 backend, GPU zink), so Wayland clients/protocol paths are
   usable inside X11 today; what is missing is a DRM/KMS-capable compositor session.
4. **The CRD bridge needs a live kwin_wayland**; its software Xvfb path is ready but untestable until
   `kwin_wayland` starts. The hardware (dmabuf) path remains gated by the known open-driver stall.

## Next experiments (ordered)

1. **weston DRM backend** on card0 (bypasses kwin) to prove whether the GBM/EGL stack can do a real
   KMS compositor at all; if weston also fails at gbm, the wall is Mesa, not kwin.
2. **Session-owned launch**: a greetd/SDDM-Wayland autologin that creates the logind session first,
   then kwin (no X greeter, no master contention).
3. **Mesa mapping**: add a `sunxi-drm` -> render-driver kmsro mapping (or a small Mesa backend) so
   `gbm`/EGL initialize on card0 with zink; that is what would unlock GPU Wayland + Xwayland.
4. Then: Xwayland GL test, CRD-against-Xwayland vs bridge `:7`, SW screencast bridge run.

## Current safe state

X11 desktop at 1280x1024 (software glamor, llvmpipe), CRD active; `kmsconvt@tty1` masked;
SDDM autologin back to `plasmax11`; no GPU timeouts.
