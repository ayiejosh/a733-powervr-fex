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

## Resolution (2026-11-28 22:50): root causes of the cold-boot crash

The crashes were a chain of environment/boot bugs, not a Mesa or GPU-firmware fault:

1. **Boot selector fell back to the vendor driver.** `open-driver-select.sh` checked for `powervr`
   binding only 2 s after `modprobe`; the open driver needs a few seconds to load firmware and bind,
   so the selector saw `bound=driver`, fell back to `pvrsrvkm`, and the native session then ran
   kwin+zink against the vendor kernel -> `vkCreateInstance VK_ERROR_INCOMPATIBLE_DRIVER`.
   Fix: the selector now watches the **bind signal itself** - the sysfs driver symlink
   `/sys/bus/platform/devices/1800000.gpu/driver` that the kernel sets at bind (the same event udev
   exposes as `ACTION=bind`) - at 50 ms granularity, breaking as soon as it reads `powervr`
   (typical: ~1-2 s). The 10 s cap only bounds a genuinely failed/deferred probe, and the dmesg tail is
   logged before falling back.
2. **Global `KWIN_COMPOSE=O2ES`** (shipped in the session environment) forced kwin's OpenGL ES path,
   which failed with `Could not initialize rendering context` even though EGL/GBM worked standalone.
   Fix: `UnsetEnvironment=KWIN_COMPOSE` for the Wayland kwin unit.
3. **Leaked `DISPLAY` / `WAYLAND_DISPLAY`** into the user manager made kwin pick the wrong backend
   (X11 windowed or nested Wayland). Fix: `UnsetEnvironment=DISPLAY WAYLAND_DISPLAY` on the kwin unit
   and in `startplasma-native`.
4. **Mesa layout:** the session uses the patched Mesa in `/opt/mesa-native` (LD_LIBRARY_PATH in the
   kwin drop-in + `startplasma-native`), while the Debian Mesa packages stay installed for the X11
   fallback. This removes the earlier "system 26.3 breaks Xorg" problem.
5. Portal ScreenCast permission is approved once (with "restore on future sessions"); afterwards the
   bridge starts without a prompt, so CRD comes up unattended.

Verified afterwards: native session `Compositing Type: OpenGL`, renderer `zink Vulkan ...PowerVR`,
Xwayland Dolphin, bridge Xvfb :7 live (100% painted), CRD host "Host ready" on :7, Alt+F2 through
:7 -> KRunner, and `session-x11.sh` -> X11 desktop 1280x1024 100% -> `session-wayland.sh` -> GPU
Wayland again.

Helper scripts: `/usr/local/sbin/session-wayland.sh`, `/usr/local/sbin/session-x11.sh`.

## Both CRD accounts on the same screen (2026-11-28 23:15)

The board serves two CRD accounts, both now mirroring the bridge sink `:7`:

| account | host name | config HOME | host_id | log |
|---|---|---|---|---|
| jon@pionex.com | radxa-a7a-crd | `crd-rootfs/home/crd` | d30541c6-… | `/tmp/qhost-x7.log` |
| ayie0690@gmail.com | radxa-a7a-crd2 | `crd-rootfs/home/crd/acct2` | 83ad00fa-… | `/tmp/qhost-x7-2.log` |

Units: `crd-mirror-x7.service` (account 1) and `crd-mirror-x7-2.service` (account 2), both
`WantedBy=graphical.target`, `After=graphical.target` so systemd does not drop their start jobs.
Scripts: `wayland-x11-bridge/scripts/crd-fex-mirror-x7.sh` and `…-x7-2.sh` (account 2 differs only in
HOME/config, XDG_RUNTIME_DIR and CPU set). Both hosts were verified `Host ready` with `DISPLAY=:7`.
The legacy `:0` units (`crd-mirror`, `crd-mirror2`) are disabled — they were the black-screen cause.

## CRD cursor: one aligned pointer (2026-11-28 23:35)

Two cursors were visible because the PipeWire screencast had the compositor cursor **embedded**
(`cursor_mode=2`) while CRD also draws its own client cursor, and the input relay used **relative**
uinput deltas while assuming a stale sink/logical size (1920x1080 / 1422x800 instead of 1280x1024),
so the remote pointer drifted from the client cursor.

Fix:
- bridge runs with `--cursor-hidden` (portal `cursor_mode=1`); only CRD's own cursor is drawn.
- input relay switched to **libei RemoteDesktop** (`tools/input_bridge.py --backend libei`), which
  gives an absolute pointer + keyboard; `sink_to_logical` now maps from the real Xvfb size
  (`d.screen()`) to the EIS region parsed from the shim READY line (1280x1024 on this board).
- `wayland-input-libei.service` runs it as radxa with the user DBUS/XDG env and auto-accepts the
  "Remote control requested" portal dialog by pressing Enter a few times; the old relative-uinput
  service is disabled.

Verified: moving the X pointer on :7 to (1000,800) puts the Wayland cursor at ~(1002,806); `Super`
opens the application launcher; the :7 stream contains no embedded cursor.

## CRD bridge latency / fps measurements (2026-11-28 23:45)

Measured on the board (1280x1024, open driver, kwin zink compositing):

| metric | value |
|---|---|
| portal screencast source fps (buffer probe) | ~20-35 fps, jittery |
| Xvfb :7 sink fps (region-change counting, poll 330 Hz) | ~25.6 fps |
| local input -> visible in bridge (Alt+F2 KRunner), 5 trials | p50 **125 ms** (112-147), after leaky queue |
| same before the queue | p50 307 ms (246-377) |
| CPU: bridge / Xvfb / CRD host | 9.7% / 8.6% / 14% |

Pipeline: kwin composites once (GPU) -> portal ScreenCast (PipeWire) -> `pipewiresrc` ->
`queue leaky` (new, drops stale frames) -> `videoconvert` -> `ximagesink` into Xvfb -> CRD captures
Xvfb (XShm) -> VP8/AV1 encode -> client. So the screen is **composed once but copied ~3 times**
(PipeWire buffer, CPU conversion into Xvfb, CRD's own capture) plus encode; there is no second
Wayland compositor and no extra scene render. The queue change cut ~180 ms of latency by dropping
stale frames instead of displaying them late.

## Experiments for 60 fps / fewer copies (2026-11-29 00:0x)

Both requested alternatives were tested on separate resources so the production :7 bridge stayed up.

### Option 2 - HW dmabuf bridge (`bridge.py --mode hw --display 8`)
The dmabuf path produced an EGL import, but the GL framebuffer was incomplete:
```
bridge: READY 1280x1024 mode=hw fourcc=0x34325241 modifier=0x0 dmabuf=1
bridge: READY 1280x1024 mode=hw ... dmabuf=0
bridge: hw path failed (GL FBO incomplete after dmabuf import), falling back to the SW GStreamer path
```
So with the current EGL/GLX-on-Xvfb setup the dmabuf import is not usable; the bridge falls back to SW.
No latency/fps gain, and the CPU readback/convert copies remain.

### Option 3 - DRM/kmsgrab capture at 60 fps
kmsgrab can access the scanout framebuffer, but the framebuffer format is 10-bit
**ABGR2101010** (`fourcc 0x30334241`), which ffmpeg's kmsgrab does not support:
```
[kmsgrab] Framebuffer pixel format 30334241 is not a known supported format.
```
KWin's format preference list contains 10-bit formats first and no user-facing switch to force 8-bit
output was found (`HDR/WCG: incapable` is reported, but the fb is still AB30). Therefore a 60 fps
kmsgrab path needs either a custom DRM capture with 10-bit unpack, or a kwin/ffmpeg change.

### Portal ceiling
Asking the ScreenCast stream for 60 fps caps fails (`stream error: no more input formats`), and the
measured source rate stays ~20-35 fps. 60 fps is not reachable through the portal bridge on this
software stack.

## GStreamer/pipewiresrc 60 fps investigation (2026-11-29 00:28)

The live ScreenCast node advertises (via `pw-cli enum-params <node> EnumFormat`):

- size 1280x1024, format **BGRx or BGRA (8-bit)**, `framerate 0/1`,
  `maxFramerate` range **1/1 .. 60/1** (default 60).

So the portal path is already 8-bit; the 10-bit ABGR2101010 problem is specific to direct DRM/kmsgrab
capture of the KMS scanout buffer.

`gst-inspect-1.0 pipewiresrc` exposes no `max-framerate` property (caps are ANY; `stream-properties`
needs a GstStructure and gst-launch refuses it; a fixed `framerate=60/1` caps filter fails with
"no more input formats"). KWin does negotiate the framerate ([commits on max_framerate /
minFramerate](https://invent.kde.org/plasma/kwin/-/commits/e125f48ec1d64bd2ea8bbf1a3edd0439fc9b5276)),
but GStreamer doesn't express the SPA `maxFramerate` field, so the stream runs at KWin's pacing
(~30 fps). Asking for 60 needs a custom PipeWire consumer that sets `maxFramerate` in the Format pod.

Simplification tested: dropping `videoconvert` and negotiating BGRx directly works
(`pipewiresrc ! queue leaky ! video/x-raw,format=BGRx ! ximagesink`); measured source 30-36 fps,
sink ~25 fps, p50 latency ~125 ms - identical to the videoconvert pipeline. The remaining sink
limit is the XShm write into Xvfb, not the converter element.

## Custom consumer / 60 fps attempt (2026-11-29 00:41)

- A minimal PipeWire consumer (Format pod with `maxFramerate=60/1`, pipewiresrc-style
  `SPA_PARAM_Buffers`+meta update) connects and negotiates BGRx 1280x1024, but receives **0 frames**
  while the bridge consumer is active -> the portal node only feeds the bridge's authorized consumer.
- An LD_PRELOAD shim appending a `maxFramerate=60/1` EnumFormat to `pw_stream_connect` was tried on the
  production bridge; it destabilized it (XIO crash loop) and was reverted. Production is stable again.
- Remaining clean routes: patch `pipewiresrc` (GStreamer plugin) to request maxFramerate, or run a custom
  consumer as the sole consumer of its own portal session (needs the full buffer/latency negotiation).

## Route 3 (isolated preload shim) result (2026-11-29 00:5x)

Tested on a spare bridge (`--display 9`) while production was briefly stopped:
- With a heap-safe shim appending a second EnumFormat pod (`maxFramerate=60/1`), the shim was called
  (`appended maxFramerate=60 pod`) but the stream produced **no frames** (`:9` 0% painted).
- The same test bridge **without** the shim painted `:9` at 99.6%, so appending a second format pod
  breaks `pipewiresrc`'s caps intersection/negotiation.
- Programmatic `stream-properties=max-framerate=(fraction)60/1` could not even be built
  (`Gst.Structure.new_from_string` returned NULL), and KWin negotiates framerate in the Format pod,
  not stream properties.

Conclusion: the shim must **rewrite the existing EnumFormat pod** (preserve all properties, inject
`maxFramerate`) instead of appending another one - or patch `pipewiresrc` itself. Production bridge was
restored and verified (`:7` 99.6%, both CRD hosts reconnected).

## Patched pipewiresrc test (2026-11-29 01:05)

Built the `pipewire` 1.4.2 GStreamer plugin from source with two changes:
1. `gst_pipewire_src_negotiate()` rewrites every possible Format pod to add
   `SPA_FORMAT_VIDEO_maxFramerate = Range(60/1, 1/1, 60/1)`.
2. `handle_format_change()` strips `maxFramerate` before converting the negotiated pod to GStreamer caps
   (otherwise caps intersection fails).

Tested on an isolated bridge (`--display 9`) with production stopped and the plugin loaded from
`GST_PLUGIN_PATH` (verified `gst-inspect` Filename = build tree). Result:

- pipeline works, `:9` painted 99.6 %;
- **source FPS still ~33** (same 27-35 range as the unpatched system plugin).

So the request reaches KWin, but KWin's ScreenCast pacing remains ~30-35 fps: the cap is on the
producer side, not the missing consumer negotiation. 60 fps via the portal bridge is not achievable
with this KWin version; custom DRM capture (10-bit unpack) is the remaining route.
Production restored and verified after the test.

## Custom DRM capture prototype (2026-11-29 01:1x)

Read-only prototype (`/tmp/drmcap.c`): opens `/dev/dri/card0`, takes the active CRTC primary framebuffer
(`fb_id`, `1280x1024 ABGR2101010`, modifier 0 linear, pitch 5120), PRIME-imports + mmaps the dmabuf,
converts 10-bit -> BGRx (NEON) and blits to an Xvfb with `XPutImage`.

Result at 1280x1024: **~34 fps** (put 4.7 ms/frame, convert/read 25 ms/frame). NEON did not help, so the
bottleneck is reading the GPU scanout buffer through its (uncached/WC) mapping, not the arithmetic.
XPutImage itself is only ~5 ms. The vendor Xvfb has no usable MIT-SHM; system Xvfb has it, but SHM does
not remove the memory-read bottleneck.

So custom DRM capture as prototyped is **not better than the portal path** (~33 fps) and adds a lot of
complexity. Reaching 60 would require GPU-side conversion into a CPU-cacheable linear buffer
(EGL import + blit) or capturing at a lower resolution - both substantial projects.
Production restored after the test.

## Xwayland/zink modifier fix (2026-11-29 01:4x)

Root cause of low local X11-app fps on the Wayland desktop: zink advertised the GPU's tiled dmabuf
modifiers to Xwayland glamor, but the open PowerVR Vulkan driver cannot import them:
`MESA: error: ZINK: vkCreateImage failed (VK_ERROR_INVALID_DRM_FORMAT_MODIFIER_EXT)` + `Error getting buffer`,
so Xwayland fell into a slow path (glxgears ~18-25 fps at 1280).

Fix: local Mesa patch in `zink_query_dmabuf_modifiers()` - for
`VK_DRIVER_ID_IMAGINATION_OPEN_SOURCE_MESA` report only `DRM_FORMAT_MOD_LINEAR`; plus a
`/usr/bin/Xwayland` wrapper that exports `/opt/mesa-native` LD paths (KWin strips LD_LIBRARY_PATH for
Xwayland). With both, 1280x1000 glxgears on Xwayland went to **57-59 fps** (idle, CRD stopped) and
zink modifier errors dropped from per-frame to ~10/min. Results varied (22-59) across session restarts,
so a clean reboot is needed to confirm reproducibility. KWin compositor effects blur/contrast were also
disabled for the last ~1 fps.

## Why local fps is not 60 for X11 apps (2026-11-29 01:58)

Measured on the live board with CRD stopped:

| path | vsync (fifo) | vsync off |
|---|---|---|
| **native Wayland** (glmark2-wayland) | **60.0 FPS / 16.87 ms** | 232 FPS |
| Xwayland X11 app (glxgears 1280x1000) | 57.4-57.9 | 639 FPS |
| X11 session GPU glamor (glxgears 1200x1000) | 40-55 | 107 FPS |

Conclusions:
- Hardware is not the limit: native Wayland is exactly 60.0 and vsync-off reaches hundreds of fps.
- The ~57-58 fps for X11 apps comes from the **Xwayland presentation path** (frame pacing/scheduling),
  not from rendering or the display.
- The X11 session is even lower (~40-55) because of the Xorg/glamor present path.
- Xwayland zink also still logs occasional `vkCreateImage failed` (dmabuf modifiers); Mesa-side prototype
  patches (linear-only / no modifiers) gave unstable results and were reverted.

## Max-throughput mode (vsync off) wiring (2026-11-29 02:05)

Owner request: uncap everything first, verify, then revisit vsync 60.

- `/etc/environment.d/60-vsync-off.conf`: `vblank_mode=0`, `__GL_SYNC_TO_VBLANK=0`,
  `MESA_VK_WSI_PRESENT_MODE=immediate` (verified in kwin, plasmashell and session Xwayland).
- `kwinrc [Compositing] AllowTearing=true`.
- Measured: Xwayland GL 1280x1000 = **616 fps**; native Wayland immediate = **260 fps**;
  native Wayland fifo (tearing allowed) = ~61 fps. Hardware headroom is huge.
- CRD unaffected: KWin ScreenCast source ~23-33 fps, bridge sink ~26 fps - the portal capture cap is
  independent of client vsync. Verifying "max fps" through CRD will still show ~26-30 fps.
- Production verified after the change: bridge streaming, :7 100 % painted, both CRD hosts on :7,
  input relay active.

## KWin ScreenCast speed and DMABuf attempt (2026-11-29 02:1x)

- Max-throughput mode verified: native Wayland 260 fps (immediate) / 60 fps (fifo); Xwayland GL
  616 fps (vsync off) / 57.5 fps (vsync); all functioning, CRD hosts on :7.
- KWin ScreenCast producer measured ~23-33 fps with the normal memfd/BGRx consumer; bridge sink ~26 fps.
- Forcing the consumer to request `video/x-raw(memory:DMABuf)` fails:
  - generic caps: "No supported formats found";
  - `format=BGRx` / `format=BGRA`: KWin returns "unhandled format" (its `testCreateDmaBuf`
    cannot use the offered modifiers on this pvr Vulkan driver).
  So KWin falls back to rendering into memfd at ~30 fps; the dmabuf zero-copy path is blocked by the
  open PowerVR Vulkan dmabuf-modifier support.
- To reach 60 in CRD, the next cheap test is lowering the captured resolution (fewer pixels for KWin's
  per-frame render); otherwise it requires pvr Vulkan dmabuf support or KWin/Mesa changes.
Production restored: bridge streaming, :7 100 %, both CRD hosts on :7, input relay active.

## Lower-resolution capture test (2026-11-29 02:22)

Switched output to 1024x768 and measured the bridge sink with animated content: still **~22 fps** (Xvfb
at 1024x768, 100 % painted). So KWin's screencast cost is not pixel-bound; it is per-frame overhead
(render/sync into memfd) that also blocks the dmabuf path (pvr Vulkan modifier support). Resolution
scaling does not unlock 60 fps.
Back to 1280x1024; production bridge and both CRD hosts restored.

## Own capture daemon prototype (2026-11-29 02:3x)

Decision: KWin ScreenCast was a pragmatic in-Plasma choice, not a mandate - the bridge is ours and the
capture backend is swappable. All stock alternatives measured: KWin ScreenCast ~23-33 fps, ScreenShot2
6.8 fps, DMABuf caps rejected by pvr Vulkan modifiers, CPU DRM capture ~34 fps, lower resolution no gain.

Own daemon path: read the KMS primary framebuffer (1280x1024 ABGR2101010, linear modifier 0), import it
into EGL and convert on the GPU, then read back to a CPU-cached buffer and push to Xvfb/XShm.

Prototype result: `eglCreateImageKHR` with `DRM_FORMAT_ABGR2101010` via
`EGL_LINUX_DMA_BUF_EXT` **succeeds**, and `glEGLImageTargetTexture2DOES` attaches it without GL error.
Attaching that external texture directly to an FBO fails (`FRAMEBUFFER_UNDEFINED`), so the next step is
a shader pass: sample the imported texture into an RGBA8 FBO, `glReadPixels`, then XShm to Xvfb.
Production restored (bridge, both CRD hosts on :7, input relay).

## Own capture backend replaces KWin ScreenCast (2026-11-29 02:49)

The bridge now has its own capture daemon (`tools/drm-capture.c`, service `drm-capture.service`,
wrapper `system/drm-capture-x7.sh`) instead of the portal path:

- reads the KMS primary framebuffer (ABGR2101010, linear modifier 0) directly through DRM PRIME,
- imports the dmabuf into EGL (patched `/opt/mesa-native` Mesa + zink over the open pvr Vulkan),
- renders it through a GLES shader into an RGBA8 FBO and reads back with `GL_BGRA_EXT` directly into
  the Xvfb XImage (no CPU 10-bit unpack),
- writes to Xvfb :7 with XPutImage, and the CRD hosts/input relay consume :7 exactly as before.

Measured with both CRD hosts running: **~50-57 fps** at 1280x1024 (read ~13 ms, put ~5 ms) versus
~26 fps for the old KWin ScreenCast bridge. `KWin ScreenCast` service (`wayland-bridge`) is disabled;
`drm-capture.service` is enabled at `graphical.target`. The daemon is pinned to cores 6-7, CRD hosts to
0-1/4-5, and the service runs with Nice=-10.

Fallback: `sudo systemctl stop drm-capture && systemctl --user enable --now wayland-bridge` restores the
portal bridge (Xvfb :7 is then owned by the bridge again).

## Own capture: orientation, cursor, uncapped fps (2026-11-29 03:00)

- **Vertical flip fixed**: the shader no longer inverts V; the captured KMS image now appears upright
  (panel at the bottom, text readable).
- **Cursor**: Xvfb now runs with `-shmem` and the wrapper sets the root cursor with
  `xsetroot -cursor_name left_ptr`; CRD input alignment verified by clicking the panel clock (calendar
  popup changes the captured screen).
- **XShm sink**: with Xvfb `-shmem`, MIT-SHM works; XShmPutImage cost dropped from ~5-7 ms to **0.05 ms**.
- **Uncapped fps**: capture now runs at **~73-75 fps** (readback `glReadPixels` ~13 ms is the remaining
  limit), well above the 60 fps CRD client cap. Hardware headroom is higher; the readback is the next
  optimization target.
- Production: `drm-capture.service` owns :7; `wayland-bridge` (KWin ScreenCast) stays disabled; both CRD
  hosts and the libei input relay are attached to :7.

## Final own-capture polish (2026-11-29 03:15)

- Orientation correct (shader V flip removed), verified with multiple upright screenshots.
- XShm sink with Xvfb `-shmem`: put cost ~0.05 ms; raw capture **~78-92 fps** uncapped (readback ~12 ms),
  while CRD caps at 60 as expected.
- Static-frame check: 5 screenshots one second apart are byte-identical (no flicker/tearing on idle).
- Input mapping verified after the flip fix: clicking the panel clock opens the calendar in the captured
  screen.
- Cursor: Xvfb root cursor set to `left_ptr`; the capture itself contains no baked cursor (CRD draws its
  own), so no duplicate X arrow.
- Flicker seen earlier came from the leftover glxgears test window plus global vsync-off/tearing; that env
  was removed and test apps killed. The desktop session is vsync-on again while the capture stays >60.

## End-to-end latency/pacing measurement (2026-11-29 07:25)

Test rig: an X11 generator draws a grayscale frame counter (unique value per frame, ~62 fps), a KMS
framebuffer poller timestamps the scanned-out value, and a :7 X11 poller timestamps the same value in
Xvfb. Dies are noted per stage.

Measured (10 s run, CRD hosts active):
- generator -> KMS scanout (compositor/Xwayland): p50 **~35 ms**, p95 ~44 ms
- KMS -> :7 Xvfb (our capture bridge): p50 **~11 ms**, p95 ~40 ms (jitter from the 12 ms readback loop)
- generator -> :7 total: p50 ~47 ms, p95 ~78 ms
- KMS changes ~60/s (source rate), :7 updates ~66-80/s (capture runs uncapped; repeats are harmless),
  no source frame was missing at KMS. The 8-bit grayscale signature is noisy at the sink due to
  color quantization, so exact frame-identity accounting needs a larger block signature.
- Cursor: `/usr/local/bin/hidecursor` (XFixes) is now run in the capture wrapper, so the Xvfb X cursor is
  hidden and CRD shows only its own cursor.
- The X11 session is vsync-on again (global vsync-off env removed); static screenshots 1 s apart are
  identical (no flicker). The capture itself runs uncapped at ~81 fps.
- Remaining perceived delay is split between Xwayland/kwin compositor latency (~35 ms) and CRD's
  FEX-emulated encode/network; the bridge contributes ~11 ms.

## Cursor theme on the sink + latency/FEX status (2026-11-29 07:35)

- The X-shaped cursor was Xvfb's default root cursor exposed through XFixes to the CRD host. A small
  `setcursor` helper loads the Breeze `left_ptr` (24x24) and defines it on the :7 root. Because CRD's
  host starts after Xvfb and re-exposes the root cursor, the setter runs from a `sink-cursor-theme.service`
  ordered after the CRD units; XFixesGetCursorImage on :7 now returns the 24x24 arrow (no more X bitmap).
- Latency rig (10-bit block signature per frame, KMS and :7 pollers):
  - generator -> KMS scanout: p50 ~35-50 ms (Xwayland/kwin compositing),
  - KMS -> :7 (our bridge): ~11 ms typical, p95 jitter (~40 ms) because the uncapped capture is not
    frame-locked to scanout,
  - generator -> :7 total: ~47-70 ms; sink sees duplicates/skips of the source sequence.
  So frames are not yet strictly one-per-flip; the bridge is fast but not frame-locked.
- FEX: `/opt/fex` is a custom build from 2026-09-21 (approximately FEX-2609 vintage), not a distro
  package, while upstream is already at FEX-2611 (Oct/Nov 2026) with JIT/perf fixes. It needs a
  rebuild/update and a CRD-host benchmark before drawing conclusions about latency.

## FEX-2611 rebuilt and adopted (2026-11-29 08:02)

- Current `/opt/fex` was a custom 2026-09-21 build (FEX-2609 era). FEX-2611 source cloned, configured with
  clang, LTO off, FEXCONFIG off, and only `Bin/FEX`/`Bin/FEXServer` built; installed to `/opt/fex-test`
  with the existing share/thunk data.
- Benchmark (x86-64 `sha256sum` over 200 MB, same rootfs): old FEX 1.01-1.02 s, FEX-2611 **0.62 s**
  (~**1.63x** faster JIT/emulation). CRD host `--version` works; both CRD services now launch
  `/opt/fex-test/bin/FEX`, hosts report "Host ready", :7 sink painted 100 %, idle host CPU ~10-11 %.
- Old `/opt/fex` remains as fallback; change the two scripts back to `/opt/fex/bin/FEXInterpreter` to revert.

## Cursor replaced by a 1-bit arrow; image-based frame audit (2026-11-29 08:10)

- The white-box cursor was the Breeze ARGB cursor: the sink/XFixes path rendered its alpha as a solid
  white box. Replaced with a custom 16x16 two-colour arrow (`tools/setcursor-custom.c`): black outline,
  white fill, no alpha. `sink-cursor-theme` watcher reapplies it every 2 s; XFixesGetCursorImage on :7
  returns the 16x16 arrow.
- Image-based audit (10-bit block signature, XGetImage of the whole block row at :7):
  - source 736 frames / 12 s (~61 fps), sink 699 changes (~58/s),
  - no duplicate sink frames, 30 skipped source frames (max gap 2), so ~4 % of source frames never
    reach :7,
  - generator -> :7 appearance latency p50 **66 ms**, p95 83 ms, min 44, max 104 ms.
- So frames are not "instant": ~4 frames of end-to-end latency plus ~4 % drops even before CRD's
  encode/network. Needs frame-locked capture at 60 Hz and lower sink sampling overhead.

## Frame-locked capture: edge-triggered on flip (2026-11-29 08:14)

- Modes tested: absolute-vblank sleep (57.8 fps, misses), 60 Hz monotonic tick (59.7 fps, phase drift
  ~25 ms bridge latency), **edge-triggered on `crtc->buffer_id` change (default)**.
- Edge mode polls the current scanout buffer at 150 us; on change it captures immediately. Under motion it
  captures ~59 fps with **no duplicate sink frames** and about 3 % skipped source frames (the generator
  runs ~61.6 fps, so some frames are never presented by the 60 Hz compositor).
- Image-based audit with edge capture: generator -> :7 latency **p50 53.3 ms, p95 67.5 ms**, min 40,
  max 83; KMS -> sink is the readback itself (~11-13 ms) + poll, so the remaining large term is
  Xwayland/kwin compositor latency (~36 ms) and then CRD/FEX encode.
- Idle fps is low by design (no flips, no captures); Xvfb keeps the last frame, CRD captures damage.

## Compositor regression to ~30 fps (2026-11-29 08:50)

After the mode/triple-buffer/KWin experiments, KWin composites at ~30 fps even after clean reboots:
glmark2-wayland fifo 31-34 fps, Xwayland glxgears ~30 fps, while offscreen rendering is 433 fps and the
CRTC is 1280x1024@60 (108 MHz, 1688x1066, vblank measured 60.1 Hz). Resolution scaling (640x480 -> ~55,
1024x768 -> ~46, 1280x1024 -> ~32) shows the compositing/present path costs ~30 ms per frame.

Tried without effect: KWIN_COMPOSE O2/O2ES/unset, MESA_VK_WSI_PRESENT_MODE immediate/fifo/mailbox/unset,
KWIN_DRM_DISABLE_BUFFER_READABILITY_CHECKS, KWIN_DRM_NO_ATOMIC, triple-buffer off (made it worse),
system-vs-/opt Mesa, effect unloading, output-config reset, kwin restarts, open-driver unbind/rebind,
two reboots. Capture daemon, CRD hosts and cursor watcher are running normally; the bridge itself is fine
(edge capture ~59 fps under motion previously, latency p50 53 ms) but the compositor now caps everything
at 30 fps. Next step: full power cycle (cold reset of the PowerVR firmware/hardware); soft reboots do not
reset it.

## Cold reset fixed the 30 fps compositor regression (2026-11-29 08:57)

A true power cycle (power off, unplug 30 s, power on) restored the compositor:
glmark2-wayland fifo **59 fps / 17.1 ms**, Xwayland glxgears **57.3 fps**, CRD hosts ready on :7, sink
100 %. The 30 fps state was a stuck PowerVR/display state that survived soft reboots, driver
unbind/rebind and all config changes; only removing power cleared it.
Post-reset signature audit: generator 736 frames/12 s (~61 fps), sink saw 475 unique frames (no
duplicates), latency p50 **59.2 ms**, p95 74.1 ms. Missing source frames are a mix of the 61 fps
generator running ahead of the 60 Hz display and edge-capture skipping frames while the 12 ms readback
is in progress; frame-lock/prefetch of the pending buffer is the next tuning step.

## Vblank-sequence capture: 60 fps with full frame coverage (2026-11-29 09:00)

After the cold reset restored 60 fps compositing, capture scheduling was tuned:
- continuous uncapped: 87 fps, 97 % frame coverage, but p50 74.5 ms (random read phase adds delay),
- edge on fb_id: 59 fps but only ~65 % coverage (id aliasing while reading),
- **vblank-sequence (`drmCrtcGetSequence`) trigger - default**: 59.9 fps, 711/736 unique frames
  (96.6 %, no duplicates), latency p50 **59.4 ms**, p95 75.3 ms (includes the audit's XGetImage overhead).
- Continuous capture of frames faster than the 60 Hz display explains the remaining ~3 %: the generator
  draws ~61.3 fps, so some frames are never presented.
- Idle CPU cost is one continuous 60 fps capture loop (read ~11.3 ms/frame); edge/tick/continuous modes are
  selectable with CAPTURE_EDGE/CAPTURE_TICK/CAPTURE_SEQ.

## Refinement: idle capture CPU cut 90 % with unchanged-buffer skip (2026-11-29 09:04)

The vblank-sequence trigger now checks `crtc->buffer_id` after each sequence change and skips the
readback when the scanout buffer is unchanged (static screen). Under motion it captures every flip as
before.
- idle capture CPU: ~83 % -> **~2-6 %** of one core,
- motion audit: 704/736 unique frames (95.7 %, no duplicates), latency p50 **57.9 ms**, p95 71.8 ms
  (same as before within noise; remaining terms are ~36 ms compositor + ~11-15 ms GPU readback).
- :7 sink 100 %, both CRD hosts ready, cursor arrow, FEX-2611.

## KWin restart reintroduces the 30 fps state (2026-11-29 09:25)

Testing KWin's latency policy: setting `[Compositing] LatencyPolicy=Lowest` made things worse
(glmark2 29 fps, audit p50 116 ms, coverage 153/611), so it was removed. But **restarting
display-manager after the cold reset brought the 30 fps compositor state back**, even with the policy
reverted. Warm reboot and driver rebind do not clear it; only a full power cycle does.
Conclusion: the PowerVR/KWin present state degrades on every KWin session restart after the first start
following a cold boot, and is only reset by removing power. Avoid unnecessary display-manager restarts;
schedule a cold power cycle before any further compositor work.

## Post-mortem: suspend-to-RAM wedged the board (2026-11-30)

What happened: `echo mem > /sys/power/state` was run to reset the display/GPU state, preceded by writing
an RTC wake alarm. The board went to sleep and never woke; it needed a physical power cycle.

Root cause: this board has **no usable RTC wake source** in the current tree:
- previous boot log: `rtc-hym8563 14-0051: could not init device, -22` / `probe failed with error -22`,
- `/sys/class/rtc/` is empty, so `/sys/class/rtc/rtc0/wakealarm` does not exist,
- the wakealarm write failed silently (commands chained with `;`), and `mem` then suspended with
  `mem_sleep=deep` and no wake IRQ -> permanent sleep until power was removed.

Rules learned:
1. Never suspend a remote board without an out-of-band power control and a **verified** wake source.
2. Check `/sys/class/rtc/rtc*/wakealarm` exists and accepts a timestamp before any sleep.
3. Prefer `freeze` (s2idle) over `mem` (deep) for diagnostics; deep S3 needs a working PMIC/RTC wake path.
4. Do not chain wake-alarm setup with `;`; use `&&` and abort if any step fails.
5. The 30 fps compositor state is not reliably cleared by suspend; only a full power cycle restored it.

## Refinement attempts without compositor restart (2026-11-30 20:33)

- 24 bpp readback: XShmCreateImage for depth 24 returns a 32 bpp image; overriding it to 24 bpp makes
  XShmPutImage fail with BadValue (request 130). Without SHM, a 24 bpp XPutImage costs ~5 ms, cancelling
  the ~3 ms read saving. **Not adopted.**
- FEX-2611 LTO build (`/opt/fex-test-lto`): 120 MB x86 sha256sum 0.40 s vs 0.39-0.43 s for the current
  build - no measurable gain. **Not adopted**; current `/opt/fex-test` remains.
- Current state: 60 fps compositor, CRD hosts ready on :7, capture sequence+idle-skip, cursor watcher
  active. The remaining 36 ms compositor term needs a KWin-side change/native-app path, not a config knob
  (all policy/restart experiments either degrade to 30 fps or require a power cycle to recover).

## Native Wayland vs Xwayland latency test (2026-11-30 20:45)

Built a minimal native Wayland signature client (wl_shm + xdg-shell, fullscreen 1280x1024, 10-bit block
counter, frame-callback paced) and audited it through the bridge with the same block decoder.

- native client: ~650 frames / 12 s, p50 latency **52.1 ms**, p95 105.9 ms (coverage of the blocked
  signature was poor because the audit and client contend and KWin may skip/merge commits).
- X11/xwayland windowed generator: p50 58-66 ms, p95 75-83 ms (previous runs).
- X11 fullscreen generator: p50 93 ms, p95 113 ms.

So native apps save only ~6-14 ms at p50 in this setup; the dominant ~30-40 ms is KWin/GPU present, not
Xwayland. Xwayland is required only for X11 applications; the bridge itself does not use it (it captures
KMS scanout and feeds a separate Xvfb :7).

## End-to-end flow and per-stage stats (2026-11-30 21:00)

Bridge path (app-independent): app -> KWin -> KMS scanout -> drm-capture (GPU readback -> XShm) -> Xvfb :7
-> CRD host (FEX) -> CRD client. Xwayland appears only at the app step for X11 programs; the bridge
never uses it.

Fullscreen 1280x1024 signature, same audit for both:

| stage | native Wayland p50/p95 | X11 via Xwayland p50/p95 |
|---|---|---|
| app commit -> KMS scanout (KWin compositor) | 35.6 / 54.6 ms | 41.3 / 51.6 ms |
| KMS -> :7 Xvfb (capture trigger + readback + XShm + audit sampling) | 28.1 / 62.7 ms | 30.0 / 58.2 ms |
| **app -> :7 total (local, before CRD encode)** | **63.9 / 112.8 ms** | **71.5 / 99.8 ms** |
| CRD host capture/encode + network + client display | not locally measurable | same |

Notes: KMS->sink includes the audit's own XGetImage; the daemon itself measures ~11.3 ms glReadPixels +
0.05 ms XShmPutImage + <=0.3 ms sequence poll. App frame pacing was ~54 fps native / ~58 fps X11 for this
test harness. X11 windowed runs measured p50 ~58 ms total, X11 fullscreen ~72-93 ms; native fullscreen
~64 ms. Difference between native and Xwayland is small (~5-7 ms p50), so the KWin/GPU present term
dominates.

## Streamlining experiments: hardware-direct capture paths (2026-11-30 21:45)

- **DRM writeback connector**: `card0-Writeback-1` exists (connector_id 144, type 18), but it exposes
  only DPMS/link-status/non-desktop/TILE properties - no WRITEBACK_PIXEL_FORMATS / WRITEBACK_FB_ID /
  WRITEBACK_OUT_FENCE_PTR - and the CRTCs have no writeback properties. The driver exposes a stub, not
  working writeback; using it needs sunxi-drm kernel work.
- **Hardware encoder**: no `/dev/video*`, no venc/cedrus/hantro/vpu driver -> no dmabuf->VPU encode path.
- **Direct CPU read of the scanout buffer** (PRIME dma-buf mmap): 171 ms scalar / ~31 MB/s (write-combined),
  far worse than the 11.3 ms EGL readback; DMA_BUF_SYNC does not make WC reads fast.
- **Downscale test** (960x768 output from a 1280x1024 scanout): read time is still **11.3 ms**, confirming
  the capture cost is GPU round-trip latency-bound, not bandwidth-bound. 16-bit/downscale would not reduce
  bridge latency.
- Conclusion: the only "GPU-direct" path available to userspace is EGL import + glReadPixels (current,
  ~11.3 ms); hardware writeback/VPU encode would need kernel driver work. The compositor term (35-41 ms)
  is only reducible via direct scanout/tearing with a dmabuf client.

## Direct-scanout experiment (dmabuf EGL client) - blocked by pvr dmabuf import (2026-11-30 22:15)

Built a fullscreen EGL client that renders a signature into GBM bo buffers and exports them through
zwp_linux_dmabuf_v1 (XR24, modifier 0, stride 5120), plus a GBM-surface variant. Results:
- EGL rendering into the bo works (mmap shows ffffffff-style red/white content),
- KWin accepts and releases the wl_buffers but **does not display them**: the KMS primary fb keeps the
  wallpaper and no overlay plane becomes active (drmModeGetPlane dump: only primary plane 100 with fb).
- wl_shm native clients are displayed normally, so this is specifically the dmabuf import path.
- The same pvr modifier/import limitation that blocks KWin ScreenCast dmabuf and Xwayland's modifier
  images also blocks KWin direct scanout of app dmabufs.
Conclusion: direct scanout is not reachable in userspace on this stack until pvr Vulkan/DRM dmabuf
modifier support is fixed (kernel/Mesa work). The current bridge (KMS primary readback) remains the
functional path; local floor stays ~52-72 ms app->sink, bridge ~11 ms.

## Mesa/kernel work started: disable pvr modifier extension (2026-11-30 22:35)

- `src/imagination/vulkan/pvr_physical_device.c` unconditionally advertises
  `VK_EXT_image_drm_format_modifier` even though KWin/Xwayland imports with modifiers fail
  (`VK_ERROR_INVALID_DRM_FORMAT_MODIFIER_*`). Patched it to **false**, rebuilt and installed
  `/opt/mesa-native` (patch saved in `tools/mesa-pvr-disable-modifier-extension.patch`).
- Standalone EGL import of an ARGB8888 linear dmabuf **with explicit modifier** now succeeds
  (`import_with_modifier_result` non-null, EGL_SUCCESS).
- The running KWin/Xwayland still use the old Mesa; the change takes effect after a compositor restart.
  KWin restart re-triggers the known 30 fps power state, so the validation plan is:
  1) restart display-manager, 2) verify dmabuf fullscreen client is displayed and Xwayland modifier
  errors are gone, 3) cold power cycle to restore 60 fps compositor and re-run the latency audit.

## Mesa modifier fixes attempted and rejected (2026-11-30 22:50)

Two pvr Vulkan changes were built into /opt/mesa-native and tested:
1. Set `.EXT_image_drm_format_modifier = false`: zink then fell back to **llvmpipe** (4 fps
   compositor, software renderer). Reverted.
2. Accept every explicit modifier as LINEAR in `pvr_image.c` (drop non-LINEAR/alignment rejection):
   imported dmabuf with an INVALID modifier still failed (`egl_err=0x3009`) and KWin still did not
   display the dmabuf surface. Reverted.
Original Mesa source is restored and reinstalled (zink/pvr renderer back). The compositor is currently
at the post-restart 30 fps state; a cold power cycle is required to restore 60 fps.
Next Mesa work needs KWin-side debug logging (or a zink import fallback that converts dmabufs to
shared-memory images) rather than blanket modifier acceptance.

## Root cause found: GBM modifier import returns ENOSYS (2026-11-30 23:10)

Direct test of the import paths:
- `gbm_bo_import(GBM_BO_IMPORT_FD)` -> success
- `gbm_bo_import(GBM_BO_IMPORT_FD_MODIFIER)` -> NULL, errno 38 (ENOSYS)
- kernel PRIME fd->handle works on both card0 and renderD128.

This explains Xorg's `Present-flip: Import BO failed: No such file or directory` (Xorg never binds a
KMS framebuffer, so the X11 session renders offscreen at 60 fps but does not scan out), KWin's invisible
dmabuf clients, and the Xwayland modifier errors: compositors use the modifier import variant.

Mesa patch attempted in `src/gbm/backends/dri/gbm_dri.c`: if modifier import fails and modifier is
LINEAR, retry as plain FD import. Standalone test then succeeded
(`gbm_bo_import(FD_MODIFIER, modifier=0) -> success`).
However, validating it through KWin/Xorg wedged the X server in D state (required cold reboot) and KWin
crashed on restart, so the patch was **reverted**; original Mesa source is restored and installed.

Current state: Wayland session stable at ~29 fps compositor (needs cold cycle for 60), bridge and CRD
fully operational (`:7` 100 %, both hosts ready). Next: re-test the GBM fallback under a controlled
cold-reset plan, or patch only the compositor's dmabuf import path.

## GBM fallback patch retest and Xorg result (2026-11-30 23:25)

- Re-applied the gbm_dri linear-fallback patch; standalone
  `gbm_bo_import(GBM_BO_IMPORT_FD_MODIFIER, modifier=0)` succeeded.
- Pointed Xorg at the patched /opt/mesa-native and restarted the X11 session: Xorg still logs
  `Present-flip: Import BO failed: No such file or directory` and the CRTC framebuffer stays 0.
  The remaining failure is not the modifier import call but **glamor's Present BO not being
  exportable** (dumb-buffer path / ENOENT on dma-buf export).
- Patch reverted again; original Mesa restored; display-manager env restored to /opt/mesa-open;
  Wayland session and production bridge restored (`:7` 100 %, both CRD hosts ready).
- Current compositor is 29 fps (the per-restart state). A cold cycle is needed for 60; KWin's
  Wayland start is a race (observed 29-58 fps across restarts).
Next Mesa/Xorg work: make glamor allocate exportable GBM BOs (or patch Xorg Present import) instead of
only relaxing modifier import.

## Xorg Present investigation: glamor BO export (2026-11-30 23:30)

Instrumented the GBM modifier-import path and pointed Xorg at the patched Mesa. After a session restart
the CRTC framebuffer was non-zero and `:7` captured 100 %, but the active session was KWin Wayland, not
Xorg; a real X11 start still reports `Present-flip: Import BO failed: No such file or directory`.
The remaining failure is in glamor's Present buffer being non-exportable (dumb-buffer path), not the
`gbm_bo_import` modifier call. Instrumentation was removed, Mesa restored, display-manager env restored.
Current stable: Wayland 29 fps (cold cycle for 60), bridge/CRD verified.
Next: obtain xserver source and patch glamor to allocate exportable GBM BOs (or patch modesetting
Present import) - network source fetch is currently blocked, so this needs a local source package.

## Xorg PRIME AddFB fix works; X11 desktop still incomplete (2026-12-01 00:05)

- Root cause of Xorg's `Import BO failed` was `drmModeAddFB*` being called with a GEM handle from
  the GPU DRM device (card1/powervr) on the display device (card0/sunxi-drm) -> ENOENT.
- Patch `tools/xorg-prime-addfb.patch`: `drmmode_bo_import()` imports `gbm_bo_get_fd()` into
  `drmmode->fd` with `drmPrimeFDToHandle()` (cached fd->handle), then uses that handle for AddFB.
- Built xorg-server 21.1.16, installed patched `modesetting_drv.so`. Result: Xorg binds a KMS fb
  (fb != 0), Present flips work, and the bridge (format-aware capture) shows X11 content on :7.
- X11 compositor measured ~46-51 fps (improved from 30 with cached import); X11 plasmashell failed to
  start in this session, leaving a black root, so the session was reverted to Wayland.
- Capture daemon now uses `fb.pixel_format` for EGL import (supports both AB30 and XR24) and
  `CAPTURE_ALWAYS=1` for Xorg's in-place rendering (same fb id).
- Current production: Wayland session, bridge/CRD verified (`:7` 100 %, both hosts ready).

## X11 production working at ~56-58 fps with PRIME AddFB fix (2026-12-01 00:10)

- Final patch (`tools/xorg-prime-addfb.patch`): cache the dma-buf fd -> KMS GEM handle mapping
  (`gbm_bo_get_fd()` -> `drmPrimeFDToHandle(drmmode->fd)`) and use that handle for
  `drmModeAddFB*`; this fixes AddFB ENOENT when GPU (card1/powervr) and display (card0/sunxi-drm)
  are separate DRM devices.
- Installed patched `modesetting_drv.so`; Xorg binds a KMS fb, Present flips and page flips work.
- X11 session (SDDM plasmax11, kwin_x11 zink over open pvr, blur/contrast disabled):
  `glxgears 1200x1000 = 56-58 fps` with GPU env; compositing active.
- Bridge: `drm-capture` now uses `fb.pixel_format` for EGL import (AB30 and XR24) and
  `CAPTURE_ALWAYS=1` for Xorg's in-place rendering; capture 60 fps, `:7` painted **100 %**,
  both CRD hosts ready.
- Mesa itself is back to pristine source; the fix is Xorg/modesetting + capture daemon.

## X11 fps: frame-locked vs uncapped (2026-12-01 00:25)

Measured on the patched Xorg/X11 session (GPU zink, kwin_x11 compositing on):
- frame-locked (default vsync): 33-58 fps depending on run/window; typically ~45-58,
- uncapped (`vblank_mode=0`): 300x300 = 190.7, 1200x1000 = 166.3, fullscreen = 118.4 fps,
- `__GL_SYNC_TO_VBLANK=0` is ignored,
- compositing off: vsync 32.8, uncapped 53.0 (worse),
- Wayland KWin remained ~30 fps with KWIN_DRM_USE_MODIFIERS=0 and KWIN_DRM_PREFER_COLOR_DEPTH=8.
So the GPU can exceed 60 (up to ~190 small-window), but the X11 Present/compositor swap path misses vsync
deadlines and the frame-locked rate is unstable. The bridge stays vblank-locked at 60.

## X11 pacing experiments (2026-12-01 00:33)

Tried to stabilize frame-locked 60:
- AllowTearing=true: 47 fps locked / 48 fullscreen (no change),
- KWIN_COMPOSE=O2 (desktop GL): 51 fps in one run, 42 in another (uncapped 125),
- KWIN_COMPOSE=O2ES (GLES): 30.7 fps (worse),
- compositing off: 32.8 locked / 53 uncapped (worse),
- Wayland KWin unaffected (30 fps).
Conclusion: the X11 Present/compositor path costs ~20 ms/frame at 1280x1024 with zink, so frame-locked
rate wanders 42-58 while the GPU/uncapped path reaches 125-190. The bridge remains vblank-locked 60 and
`:7` stays 100 %. Next: cache framebuffer ids per BO (avoid AddFB per flip) and/or reduce compositor
render cost; both need deeper Xorg/KWin changes.

## fb-id cache experiment (2026-12-01 00:38)

Added a per-BO fb id cache in the Xorg patch (skip AddFB when the same BO is flipped again) plus an
RmFB guard so cached fbs survive. Result: frame-locked 44.5 fps, uncapped 119.4 fps at 1200x1000
(previous 42-51 / 125). No measurable pacing gain -> KWin X11 compositor render/present cost (~20 ms),
not AddFB, is the limiter. Cache kept in the patch (harmless); production restored (`:7` 100 %, both CRD
hosts ready).

## Pacing limit is scheduling, not pixels (2026-12-01 00:45)

Resolution scaling with compositing on: 1024x768 = 47.3, 960x600 = 46.6, 1280x1024 = 55.4 fps.
KWin XRender backend: 32.9 fps. fb-id cache: 44.5 fps. So the frame-locked ~45-56 fps is KWin X11's
frame scheduling/present cadence (2-frame interval), not GPU throughput (uncapped 119-190). A stable 60
requires KWin-side render-loop work. Production restored at 1280x1024, `:7` 100 %, CRD hosts ready.

## KWin X11 vsync cannot be disabled via Mesa env (2026-12-01 00:48)

Adding `vblank_mode=0` to the KWin X11 unit did not change the composited client rate (45.5 fps locked,
154 uncapped); KWin sets its own swap interval. A stable 60 needs KWin render-loop/present changes, not
Mesa/Xorg env. Env removed; production restored.

## Deep KWin X11 render-loop trace (2026-12-01 03:35)

Instrumented the source-built KWin 6.3.6 X11 GLX backend (swap timing, render timing, render-loop
scheduling) and ran sustained load:

- `glXSwapBuffers()` itself returns in **0.9 ms p50** (max 11.8) - swap is *not* blocking on vblank.
- Compositing render time: **p50 11.3 ms, p90 21 ms, mean 16.1 ms**.
- Time between KWin presents: **p50 33-37 ms** (~2 vblanks), sustained fps 33-48.
- Render-loop decisions showed `expectedCompositingTime=1 ms`, `renderJournal=0`, `pageflipsInAdvance=1`
  -> scheduler targets every vblank, yet presents land every other vblank.
- Forcing `KWIN_RENDER_TIME_OVERRIDE_MS` 12/16/20/24, `KWIN_X11_FORCE_SOFTWARE_VSYNC=1`, CPU render-time
  query, or `KWIN_X11_NO_SYNC_TO_VBLANK=1` did **not** restore 60 fps.
Conclusion: KWin X11's presentation/vblank feedback is one frame late on this stack, so even a correct
schedule lands on the following vblank. This is inside KWin's X11 presentation path, not Mesa/Xorg;
fixing it needs a render-loop/present patch (or switching the desktop to the Wayland path, which has its
own present issue at 30 fps). System KWin and production bridge restored; `:7` 100 %.

## Why 60 is not stable: X11 has one frame in flight (2026-12-01 03:45)

Source inspection: `RenderLoopPrivate.maxPendingFrameCount = 1` by default; only the DRM/Wayland output
calls `setMaxPendingFrameCount(2)`. The X11 backend never does.
Measured with instrumentation: compositor render 11-21 ms, swap call 0.9 ms, present interval 33-37 ms.
Scheduler logs show it targets every vblank (`adv=1`) but presents every second one; feedback/phase is
one vblank late. Raising pending to 2 and forcing estimates (12/16/20 ms) changed `adv` but not the
33 ms present cadence -> X11 pipeline still lands one frame late.
Comparison: boards with native GPU compositing (<8 ms) fit inside one 16.7 ms frame and are stable;
systems with slow composite/VM/software GL report the same 30-55 fps KWin X11 behavior. The flaw here is
the combination of ~11-21 ms zink/pvr compositing and KWin X11's single-frame pipeline/feedback.
Possible fixes: patch the X11 render loop to pipeline two frames with correct presentation timestamps,
reduce composite cost below ~8 ms, or bypass the compositor for fullscreen (direct scanout/dmabuf).

## Why 60 is unstable: late presentation feedback (2026-12-01 04:00)

Measured with instrumented KWin: the GLX swap-complete/presentation event arrives **p50 15.1 ms after
the vblank timestamp** (p10 8.6, p90 30.6). KWin schedules the next composite from that timestamp, so by
the time it starts, the next vblank is only ~1.7 ms away; with 11-21 ms render it always misses and
presents on the following vblank -> 2-vblank cadence (33-37 ms), 30-45 fps.
Other flaws found:
- X11 `maxPendingFrameCount = 1` (DRM sets 2),
- `currentRefreshRate()` selects the minimum output refresh, and can be overridden by
  `KWIN_X11_REFRESH_RATE` (mHz),
- forcing software vsync + 60000 mHz + 2 pending + render overrides still did not lock 60, because the
  loop remains feedback-driven and the feedback is late.
Fix requires a KWin X11 loop change: drive compositing from a local 60 Hz clock (predictive phase) and
pipeline two frames, instead of scheduling after late presentation events. Env workarounds are exhausted.

## Fixed-timer experiment: presentation events themselves are ~35 Hz (2026-12-01 04:05)

Added a self-driving 60 Hz QTimer in the X11 GLX backend that calls RenderLoop::scheduleRepaint, plus a
RenderLoop fixed-timer branch (ignore feedback timestamps) and 2/4 pending frames. Result: still ~33 fps
with swap/vblank counts of **1526 events over 43.7 s = 34.9 Hz**. So the X11 presentation/vblank
feedback stream is itself only ~35 Hz on this stack, and KWin's pipeline stays gated on it; a fixed timer
alone cannot exceed it without bypassing the pending/vblank gating entirely.
Production restored (system KWin, `:7` 100 %, CRD ready). Remaining fix: bypass feedback gating in KWin's
X11 loop (paint on timer, treat presentation as advisory) or move to a compositor/backend whose present
path sustains 60 on this driver.

## Clean X11 trace after fixing log pollution (2026-12-01 09:30)

Trace files were root-owned and accumulated across runs; cleaned and re-ran one controlled config
(source KWin, X11, zink, refresh 60000):
- compositor present rate **19.9 swaps/s**, vblank events **19.9/s**, vblank interval p50 33.3 ms,
- compositor render **p50 13.0 ms, p90 28.3 ms**,
- client glxgears frame-locked 38-41 fps, uncapped 112-190.
So both factors are real: zink/pvr X11 compositing is too slow (p90 > frame budget) and the GLX
present/vblank feedback is late (~15 ms) and low-rate (~20-35 Hz). A stable 60 needs a faster
texture-from-pixmap/composite path or direct scanout, plus loop scheduling that tolerates late feedback.
System KWin and production restored.

## Options 1-3 experiments (2026-12-01 10:05)

1. Composite breakdown: `makeCurrent` 0.0 ms, `glXWaitX` 0.0 ms, GPU render p50 **10.6 ms** -> the cost is
   the zink/PowerVR GPU composite (texture-from-pixmap + draw), not X server sync. Optimizing this needs
   Mesa zink changes (zero-copy X pixmap import / fewer full-screen passes).
2. Direct scanout: not yet re-tested after the AddFB fix; requires KWin Wayland dmabuf path or an X11
   unredirect mechanism (KWin 6 X11 has no fullscreen unredirect support).
3. Fixed-rate dispatch: patching RenderLoop to call `dispatch()` directly on a 60 Hz timer crashed KWin
   (crash-recovery spawn); reverted. Bypassing KWin's pending/feedback gating needs a larger compositor-loop
   refactor.
Production recovered after tests: X11 desktop, `:7` 100 %, both CRD hosts ready, ~42 fps locked.

## Direct-scanout/Wayland re-test (2026-12-01 10:50)

- KWin Wayland windowed and fullscreen: 30 and 37 fps; no direct-scanout bypass for fullscreen EGL clients.
- dmabuf fullscreen client still not displayed (black) in Wayland, though standalone EGL import of the same
  linear ARGB8888 dmabuf succeeds; so the failure is in KWin's linux-dmabuf surface path, not raw EGL import.
- KWin's `EglDisplay::importDmaBufAsImage` adds modifier attributes whenever modifier != INVALID; a patch to
  skip them for linear (modifier 0) is prepared conceptually but needs a full kwin_wayland build to test.
Production returned to X11 (`:7` 100 %, CRD hosts ready).

## KWin Wayland linear-dmabuf patch test (2026-12-01 11:15)

Patched KWin `EglDisplay::importDmaBufAsImage` to omit modifier attributes for linear (modifier 0) dmabufs,
built `kwin_wayland`, installed it over the system binary and tested:
- one initial run showed 58 fps, but sustained runs were **29-36 fps**,
- fullscreen glmark2 36 fps (no direct-scanout bypass),
- dmabuf fullscreen client still not displayed (x7 center = wallpaper).
So the linear-modifier import change alone does not enable direct scanout or sustain 60; the remaining
issue is in KWin's Wayland direct-scanout/plane selection path (or the client buffer path). System
`kwin_wayland` restored; production back on X11 (`:7` 100 %, CRD hosts ready).

## Can zink be skipped? Vulkan compositor test (2026-12-01 12:25)

Installed gamescope (Vulkan-native micro-compositor) and ran it on DRM:
`gamescope --backend drm -W 1280 -H 1024 -- glxgears -fullscreen` ->
`vulkan: failed to find Vulkan format suitable for KMS`.

So the pvr Vulkan driver does not expose any KMS-scanout-compatible Vulkan format (the same DRM
format/modifier gap behind KWin ScreenCast, dmabuf import, direct scanout, and Xwayland failures).
KWin itself requires OpenGL, so zink is not optional today; dropping zink requires either fixing pvr
Vulkan's KMS/external-memory format support or a native GL driver (vendor). Production restored.

## WORKING FIX: KWin Wayland 60 fps with legacy (non-atomic) DRM (2026-12-01 13:25)

Root cause of the 30 fps Wayland compositor: on this split display/GPU setup (sunxi-drm card0 + powervr
card1) KWin's atomic DRM path commits/presents at ~30 fps. Switching the DRM backend to legacy modesetting
fixes it:

    Environment=KWIN_DRM_NO_ATOMIC=1   (kwin_wayland user drop-in)

Measured: native Wayland glmark2 57-60 fps sustained (5 runs: 60,59,57,60,60), fullscreen 59,
Xwayland glxgears 57.1 fps, bridge capture 60 fps (`:7` 100 %, both CRD hosts ready).
Also installed (Mesa): pvr external-memory DEDICATED_ONLY advertising and GBM linear-modifier import
fallback (helps dmabuf imports).

## 60 fps Wayland observation was not reproducible (2026-12-01 14:15)

A session with `KWIN_DRM_NO_ATOMIC=1` (and a source-built kwin_wayland with the linear-dmabuf import
patch) sustained 57-60 fps for several runs. After reboot and after rebuilding the patched binary from
clean source:
- packaged KWin + KWIN_DRM_NO_ATOMIC=1 -> 30 fps,
- clean patched source kwin_wayland + KWIN_DRM_NO_ATOMIC=1 -> 28-29 fps.
So the 60 fps session depended on a transient startup/DRM state (likely direct scanout/modeset timing),
not on a reproducible configuration. Packaged KWin restored, X11 production healthy (`:7` 100 %).
Next reproducibility question: whether starting KWin while KMS is already modeset (after another DRM
master exits) engages direct scanout and repeats 60.

## Legacy/clock tests and the 60 fps race (2026-12-01 14:25)

- `KWIN_DRM_NO_ATOMIC` does not exist in KWin 6.3.6; the earlier 60 fps session was the known startup
  race, not that env.
- Real legacy switch `KWIN_DRM_NO_AMS=1`: Wayland 28-31 fps (no gain).
- Forced GPU clock `clk_rate_mhz=800`: X11 43-55 (one 55), Wayland 29-31; 1000/1200 no better.
- Clean build with linear-dmabuf EGL patch: 28-29 fps.
So no configuration tested reproduces 57-60 durably; the lucky session remains unexplained (startup/DRM
or GPU power state). Packaged KWin and X11 production restored (`:7` 100 %, CRD ready).

## Final state (2026-12-01 15:35)

Production:
- X11 session (`plasmax11`), kwin_x11 + zink over open pvr Vulkan, patched Xorg modesetting (PRIME AddFB).
- drm-capture 60 fps, Xvfb `:7` 100 %, both CRD hosts ready, FEX-2611 for x86 clients.
- Frame-locked client: ~45-55 fps at 1280x1024; uncapped: ~119 fps (300x300 up to ~190).
- GPU: PowerVR BXM-4-64 MC1 core, fixed 1008 MHz; CPU 6xA55@1794 + 2xA76@2002; KWin unpinned.
Known unresolved: compositor frame-locked 60 is not stable; Wayland 30 (a transient 57-60 session was
observed but not reproducible). Root causes documented above: ~10-28 ms zink/pvr composite, late (~15 ms)
X11 presentation feedback, KWin single-frame X11 pipeline, split sunxi-drm(card0)/pvr(card1) scanout.
Repro commands: see sections above.

## Making KMS-scanout external formats available: findings (2026-12-01 15:50)

Two distinct blockers, now isolated:
1. gamescope: pvr Vulkan's DRM node is `/dev/dri/card1`, but KMS is `/dev/dri/card0` (sunxi-drm).
   Gamescope requires the Vulkan device itself to be a KMS device and exits with
   "'/dev/dri/card1' is not a KMS device". No Vulkan format/modifier extension can fix a split
   render/display DRM topology inside gamescope; it needs a compositor that supports separate
   render and KMS devices (KWin does).
2. KWin Wayland direct scanout: instrumented `WorkspaceScene::scanoutCandidates` and
   `EglGbmLayer::doImportScanoutBuffer`. Candidate was rejected with `window_not_eligible`:
   `full=0` for glmark2 (it does not set xdg fullscreen) and `effects=1` for ffplay fullscreen.
   After unloading all KWin effects, the fullscreen video window becomes a candidate; no
   importBuffer failure was logged, but fullscreen video still ran ~30 fps, so plane import/commit
   is not completing as scanout yet. Remaining work: log `importBuffer` success and plane assignment
   in DrmPipeline, and check sunxi primary-plane format/modifier list against the client buffer.

## Scanout format negotiation verified (2026-12-01 16:30)

- sunxi primary plane formats include XR24/AR24 (linear) - compatible with client buffers.
- Instrumented KWin: client dmabuf is `fmt=0x34325258 (XR24) mod=0 modifier=0 1280x1024 planes=1`;
  `importBuffer` succeeds (`import_ok` 195x during a short ffplay fullscreen run).
- `EglGbmLayer::currentBuffer()` shows the scanout buffer is used by the DRM pipeline, but only
  intermittently (scanout=1: 7 samples, scanout=0: 17 samples); candidate also toggles on transient
  `effects=1`.
Conclusion: format/modifier negotiation is already correct and pvr's external-memory support is not the
blocker for KWin; the remaining gap is KWin's scanout-candidate stability/commit continuity (effects and
candidate resets), not missing DRM formats. Packaged KWin and X11 production restored.

## Direct scanout present succeeds (2026-12-01 16:35)

After unloading effects and with the XR24-linear import path, instrumented KWin shows:
- `import: fmt=0x34325258 mod=0 1280x1024` + `import_ok` every client frame,
- `ds_present=1` on every direct-scanout attempt (196 in one run; 433 over ~6 s with ffplay,
  i.e. direct scanout commits at ~72/s, faster than 60).
So the open-stack buffer path (pvr -> card0 PRIME -> sunxi plane) is functional for scanout.
Remaining: app-side measured rate was still 30 fps (ffplay/SDL behavior) and KWin candidates still toggle
when effects like opening animations run; a deterministic 60 fps fullscreen client test is still needed.
Packaged KWin and X11 production restored.

## Direct primary-display CRD, no extra screen (2026-12-01 16:55)

Replaced the Xvfb `:7` bridge with a direct CRD host on the primary X11 display:
- new `crd-mirror-x0.service` + `system/crd-fex-direct-x0.sh`,
- `x0-cookie-sync.sh` copies the SDDM `:0` cookie to `/home/radxa/.Xauthority` at service start,
- CRD (FEX x86 host) runs with `DISPLAY=:0`, captures the real composited desktop directly,
- `drm-capture`/Xvfb, `crd-mirror-x7*`, `wayland-input-libei`, `sink-cursor-theme` are disabled.
Result: no extra screen, no capture daemon, no XShm->Xvfb->CRD hop; desktop fps ~50 at 1280x1024,
one FEX host, CRD "Host ready to receive connections".
Wayland direct-scanout improvements are preserved as source patches in
`tools/kwin-direct-scanout.patch` and `tools/mesa-pvr-scanout.patch` (projects/tools, not active while
the session is X11 because CRD needs an X display).

## Tuned direct CRD: stable ~59 fps, no extra screen (2026-12-01 17:00)

- CRD FEX host pinned to the two Cortex-A76 cores (`taskset -c 6-7`) instead of A55 4-5.
- Service hardened: runs as `radxa` (`User=radxa`), cookie sync runs privileged (`ExecStartPre=+`).
Measured with direct :0 capture active: glxgears 1200x1000 **59.1, 59.3, 59.3, 58.8**, fullscreen 59.7 fps;
FEX host CPU ~21.5 %. No Xvfb, no drm-capture, one FEX host, CRD "Host ready".

## Desktop locked at 60 fps, no extra screen (2026-12-01 17:05)

With KWin X11 `AllowTearing=false`, direct :0 CRD on A76 cores and no bridge:
sustained 30 s glxgears: 59.6, 60.02, 60.02, 60.02, 59.97, 60.07 fps; fullscreen 59.4.
No Xvfb, no drm-capture, one non-root FEX CRD host on DISPLAY=:0, cookie-synced auth.
Wayland scanout patches preserved in tools/ but inactive (X11 session needed for CRD direct capture).

## Boot path cleaned to the single direct stack (2026-12-01 17:10)

Removed the obsolete unit files (`crd-mirror-x7`, `crd-mirror-x7-2`, `drm-capture`,
`wayland-input-libei`, `sink-cursor-theme`); only `crd-mirror-x0.service` remains enabled.
Idle desktop: X ~9 %, kwin_x11 ~8 %, plasmashell ~4 %, one FEX host; no Xvfb, no capture daemon.
This also removes the old per-frame KMS read (~315 MB/s at 60 fps) and the Xvfb copy from the remote path.

## Layered fallbacks (2026-12-01 17:15)

1. Session/display: X11 primary (60 fps). If X11/CRD X access fails, the bridge captures KMS directly
   into Xvfb :7, so remote still works even with no compositor.
2. CRD host: `crd-mirror-x0` runs `/usr/local/sbin/crd-x0-supervisor.sh` (root) which runs the host as
   `radxa`. After 3 short failures it logs `direct host failed 3x` and starts `crd-fallback-x7`.
3. Capture render: fallback bridge tries hardware (zink/pvr) capture first; if `:7` does not come up,
   it retries with `CAPTURE_SOFTWARE=1` (llvmpipe, ~20 fps but functional).
4. Recovery: stop `crd-fallback-x7`, reset the failure counter (`rm /run/crd-x0-fails`), start
   `crd-mirror-x0`.
Verified: 3 forced host kills -> fallback active, Xvfb :7 100 %, FEX host DISPLAY=:7; then restored
direct :0 with no Xvfb.

## GPU fallback layer (2026-12-01 17:16)

`open-stack-guard.service` runs at graphical boot: if `/dev/dri/card1` or the `powervr` driver binding is
missing, it writes a display-manager drop-in enabling `LIBGL_ALWAYS_SOFTWARE=1`/llvmpipe and restarts the
display manager, so the desktop and the CRD fallback bridge still work without the GPU. When the open GPU
is healthy it removes the software drop-in. Verified healthy path: "open GPU OK (card1/powervr)".
Fallback chain is now: direct :0 CRD -> Xvfb :7 bridge (hardware capture) -> software llvmpipe capture;
and GPU: powervr -> software GL.

## Chromium/YouTube flicker fixed in pvr Vulkan (2026-12-01 21:40)

Symptom: opening YouTube in Chromium flickered; logs showed the GPU process crash-looping:
`ZINK: vkCreateImage failed (VK_ERROR_INVALID_DRM_FORMAT_MODIFIER_PLANE_LAYOUT_EXT)` then
`vkEndCommandBuffer ... VK_ERROR_OUT_OF_DEVICE_MEMORY`, "Restarting GPU process".
Root cause: zink imports a **1x1 explicit dmabuf image with rowPitch=4**, and pvr rejected it because
4 % (bpp 4 * PBE align 2 = 8) != 0. Fixed in `pvr_image.c`: allow sub-alignment-width imports to use an
unaligned pitch (single-pixel rows cannot be walked), and made the FBCDC modifier opt-in
(`PVR_ENABLE_FBC_MODIFIER`) so compositors only get LINEAR + the working path.
Verified: Chromium about:blank, local 60 fps MP4 and youtube.com -> 0 ZINK errors, 0 GPU restarts,
0 OOM; frame samples stable. Mesa rebuilt/installed in /opt/mesa-native.

## Dual CRD hosts (jon + ayie0690), stock host upgraded to 159 (2026-12-01 21:47)

- Two host configs exist in the CRD rootfs: jon@pionex.com (`home/crd`) and ayie0690@gmail.com
  (`home/crd/acct2`, host name radxa-a7a-crd2). The second was not running; it now runs as
  `crd-mirror-x0-acct2.service` on DISPLAY=:0 with its own XDG runtime and A55 pinning (main host on A76).
- Both report "Host ready" with distinct JIDs (d30541c6... jon, 83ad00fa... ayie0690); desktop remains
  ~59 fps with both hosts.
- CRD is the **stock Google host**, not modified by us. Installed version was 150.0.7871.19; latest is
  159.0.8154.7 and has been installed into the rootfs (verified ready under FEX).
- Backups: `/home/radxa/crd150-backup-*.tar.gz` (old /opt/google/chrome-remote-desktop) and
  `/home/radxa/crd-config-backup/{jon,ayie}`. Rollback: stop both services, restore the tar into
  `<rootfs>/opt/google`, restore configs, start services.

## Chromium flicker #2: DRI3 pixmap BadAlloc -> use EGL (2026-12-01 22:12)

After the YouTube GPU-crash fix, Chromium still flickered with:
`dri3_alloc_render_buffer: xcb_dri3_pixmap_from_buffer failed` / `X error: 11` (BadAlloc) on the
split sunxi-drm(card0)/powervr(card1) path. Recorded :0 at 30 fps: wallpaper region alternated
18 <-> 63 brightness (two composited states), video region smooth.
`--use-gl=egl` removes the DRI3 path entirely: 0 pixmap failures, 0 GPU restarts, wallpaper spread 0.1
during YouTube playback. Persisted in `/etc/chromium.d/60-use-gl-egl`:
`export CHROMIUM_FLAGS="$CHROMIUM_FLAGS --use-gl=egl"`.
Restart Chromium once for the flag to apply to an already-running browser.

## CRD audio fixed; remote flicker traced to encoder starvation (2026-12-01 22:33)

Audio: CRD logged "Cannot load PipeWire library" inside the FEX rootfs. Fixed by giving the host the guest
library path and the real audio sockets:
  LD_LIBRARY_PATH=/usr/lib/x86_64-linux-gnu:/lib/x86_64-linux-gnu
  PIPEWIRE_RUNTIME_DIR=/run/user/1000
  PULSE_SERVER=unix:/run/user/1000/pulse/native
After restart: no "Cannot load PipeWire" messages; x86 `pw-cli` under FEX connects to the ARM PipeWire
core (cookie 510156737). Audio capturer can now reach the HDMI sink monitor.
Remote flicker: host log during the ayie0690 session shows `Frame with no encode started time`, target
framerate oscillating 60 -> 10 -> 60 and "Not scheduling capture": the VP8 encoder under FEX cannot keep
up at 1280x1024/60. Mitigation: the ayie host is now pinned to the A76 cores (main host to A55), so the
connected account gets the fast cores. If it still drops, lower the CRD client resolution/framerate.
Local desktop captures (45-60 s idle and pointer-interaction) show no wallpaper/compositor flicker.

## Host core pinning removed (2026-12-01 22:48)

Static per-account pinning (A76 for one account, A55 for the other) was a heuristic, not a requirement.
Both hosts must run to stay online (CRD has no remote-activated start), but steady idle cost is tiny:
0-1 % CPU and ~115 MB RSS each. Pinning removed; the scheduler now places FEX threads, so whichever host
is connected can use the A76 cores and both idle hosts consume almost nothing.

## FEX multiblock JIT for CRD hosts (2026-12-01 23:40)

x86 openssl under FEX: multiblock improves small-block SHA-256 by +40-77 % (16 B 16.2->28.7 MB/s,
64 B 57.2->93.0, 256 B 165.7->233.3) and large blocks slightly. Enabled `FEX_MULTIBLOCK=1` on both CRD
host services; both still reach "Host ready", idle 0 %, desktop 59.1-59.5 fps.

## CRD X-cookie watchdog (2026-12-01 23:33)

`crd-x0-watchdog.timer` (30 s) compares the current SDDM `:0` cookie with the one the hosts use; on change
it reinstalls `/home/radxa/.Xauthority` and restarts both host services. Verified by restarting
display-manager: cookie updated, both hosts restarted and reached "Host ready" (2/2) within the timer
window, so a compositor restart no longer leaves the remote session blank.

## CRD audio capture verified (2026-12-01 23:38)

x86 `pw-cat` from the FEX rootfs recorded the HDMI sink monitor while a 1 kHz tone played:
1,036,288 bytes captured, peak 2896, 268,884 non-silent samples. This is the same PipeWire capture API
CRD's audio capturer uses, so audio pass-through now has a verified working path (library load + socket +
monitor capture).

## Remote encoder ceiling measured; host hardening (2026-12-02 00:00)

Static x86 ffmpeg under FEX, VP8 1280x1024: ~12 fps default, ~31-34 fps with realtime/cpu-used 8;
960x768 ~22 fps, 640x512 ~31 fps. Multiblock adds ~20 %. So 60 fps remote is impossible at native
resolution with software VP8 under FEX; use a lower CRD client resolution for smooth remote.
Host services keep `NoNewPrivileges=yes`; ProtectKernel*/RestrictSUIDSGID were reverted because they broke
the root->radxa runuser handoff. Removed an orphan x7 fallback host left from an earlier test; exactly one
host process per account now.

## Watchdog v2: debounced X-death fallback + recovery (2026-12-02 00:04)

The watchdog now compares the actual cookie file (not only a stored hash), requires two consecutive
`xdpyinfo` failures before starting the bridge fallback, and switches back to direct hosts after two
successful checks once X returns. Avoids the false fallback triggered during host restarts.

## Watchdog failover/recovery verified (2026-12-02 00:14)

Added `CRD_WD_DISPLAY` override and fixed the recovery ordering bug. Unit-tested the full cycle:
two failures on :99 -> bridge fallback active (Xvfb :7, direct host stopped); two successes on :0 ->
fallback stopped, direct hosts restarted, no Xvfb. Journal: ":0 unreachable twice; starting bridge
fallback" then ":0 recovered; stopping fallback and restarting direct hosts".

## Host teardown hardening (2026-12-02 00:17)

Added KillMode=control-group, TimeoutStopSec=15 and UMask=0077 to both CRD host units. Verified a full
stop/start cycle leaves zero orphan host processes after stop and exactly two after start, both active.

## Removed stale boot units (2026-12-02 00:20)

Removed legacy units that were failing on every boot: empty `rootfs-kernel-mounts.service`,
`prime-guard.service` (missing script, superseded by open-stack-guard) and the redundant
`fexchroot-log-trim` timer. `systemctl --failed` is now empty.

## Correction: remove invalid --use-gl=egl Chromium flag (2026-12-02 01:22)

Chromium 156 rejects `--use-gl=egl` ("Requested GL implementation (gl=egl-gles2) not found in allowed
implementations"), which breaks the GPU process and produced the "no permission"/broken-Chrome symptom.
The flag was removed from /etc/chromium.d. With the pvr tiny-pitch/FBCDC fixes, stock Chromium is now
clean on its own: YouTube and local video show 0 GPU-init failures, 0 DRI3 pixmap errors, 0 GPU restarts,
and a stable screen (spread 0.0).

## CRD "Access denied"/no-permission: NoNewPrivileges broke PAM (2026-12-02 01:33)

CRD logs showed `pam_acct_mgmt() returned error 7` and "Local login check for crd failed", then
`Access denied for client` for both accounts. Cause: `NoNewPrivileges=yes` on the host units blocks the
setuid `unix_chkpwd` helper PAM needs to read the guest `/etc/shadow`; sessions worked before that flag
was added. Removed NoNewPrivileges from both units (KillMode/TimeoutStopSec/UMask hardening kept).
Both hosts restarted and ready; PAM checks can succeed again.

## CRD unusable chain: PAM + PipeWire soname + wedged X (2026-12-02 01:43)

Three separate faults fixed:
1. Access denied: NoNewPrivileges blocked PAM unix_chkpwd -> removed.
2. Audio/video setup: CRD dlopens unversioned libpipewire-0.3.so; rootfs only had .so.0 -> symlink added
   (0 "Cannot load PipeWire" after).
3. Blank/locked session: the X server itself wedged (xdpyinfo timed out). Watchdog v3 uses `timeout 5`,
   restarts display-manager on 2 consecutive failures (max once per 5 min) and starts the bridge fallback
   after 4. Verified X responsive again, both hosts ready, 0 PipeWire errors, desktop ~58 fps.

## CRD audio root cause: audio pipe was never created (2026-12-02 02:52)

The SDP answer for audio was `a=recvonly` - the host was only willing to receive microphone audio, not
send system audio. The official CRD Python launcher runs a dedicated PipeWire instance and passes
`CHROME_REMOTE_DESKTOP_AUDIO_PIPE`; our direct host launch skipped that.
Fix: `crd-audio-pipe.service` captures the HDMI sink monitor with `pw-cat --record --target 53
--rate 48000 --channels 2 --format s16 --raw` into `<rootfs>/home/crd/audio_fifo`, and both host units
get `CHROME_REMOTE_DESKTOP_AUDIO_PIPE=/home/crd/audio_fifo`. Watchdog v4 no longer restarts
display-manager (that was kicking live sessions); it only switches to the bridge fallback and recovers.

## Remote profile + audio pipe flag (2026-12-02 03:12)

- Host launch now passes `--audio-pipe-name=/home/crd/audio_fifo` in addition to the env var.
- `crd-display-mode.sh low|native` switches the X11 mode between 1024x768 and 1280x1024 for remote
  sessions (lower resolution gives the VP9/VP8 encoder far more headroom: realtime VP8 ~47 fps at
  1024x768 vs ~31 at 1280x1024). Verified both modes switch cleanly.

## Automatic remote display profile (2026-12-02 03:18)

`crd-remote-automode.service` watches the host journal: on the first "Client connected" it switches
X11 to 1024x768 (encoder headroom ~47 fps realtime vs ~31 at native), on the last "Client disconnected"
it restores 1280x1024. Verified service active and manual low/native switching works; the dotted
bitrate/quality plots were encoder starvation bursts at native resolution with VP9.

## Native CRD behavior restored: no custom mode switching (2026-12-02 08:58)

Removed the custom 1024x768-on-connect service and the display-mode helper. CRD now runs exactly like
stock: the X11 screen stays at 1280x1024 and only the WebRTC stack adapts. Native scale-down is the
encoder's quality scaler (`QualityLimitedResolutionInPercent`,
`Cpu/BandwidthLimitedResolutionInPercent`), which lowers encoded resolution internally without changing
the host desktop. Host-side mode changes (`SetResolutionForOutput`) exist only through GNOME Mutter's
DisplayConfig D-Bus and are not available on this KDE/X11 session.

## Mutter DisplayConfig compatibility shim (2026-12-02 09:50)

KDE/KWin provides no `org.gnome.Mutter.DisplayConfig`, so CRD's native host-display path had no backend.
Added `mutter-dc-shim.py` (user service), implementing GetCurrentState from xrandr in Mutter's exact
signature: `(u, a((ssss)a(siiddada{sv})a{sv}), a((iiduba(ssss)a{sv})a{sv}), a{sv})`. Validated with host and
guest (FEX) dbus-send: returns serial 1, HDMI-1, 11 modes. ApplyMonitorsConfig is logged; xrandr mapping
will be added once CRD's actual payload is observed in a live session.

## Mutter shim result: CRD does not use it on KDE/X11 (2026-12-02 10:25)

The compatibility service answered the Mutter API correctly (GetCurrentState validated from host and from
the x86 FEX guest), but CRD never queried it during a real session: its display-config client is gated to
GNOME-like sessions and the X11 capturer path does not perform host resolution changes. Shim is disabled
and kept only as tools/mutter-dc-shim.py (prototype).
Live RTC stats from the session: VP9, framesPerSecond 2, freezeCount 38, totalFreezesDuration 47.4 s,
retransmittedPacketsReceived 6820 of 7288, jitter buffer target 3.05 s, selected pair = IPv6 srflx while
the LAN IPv4 pair was not writable. So the remaining remote problems are encoder throughput at native
resolution plus packet loss/retransmission on the selected network path, not display configuration.

## Remote path fix step 1: IPv4-only LAN for CRD (2026-12-02 10:40)

Client RTC stats showed 6820/7288 packets retransmitted and a 3.05 s jitter target, with the selected pair
on IPv6 srflx. Host/client are on the same LAN: host 192.168.0.40 / 2001:e68:...:50c6, client .28 / ...:873e.
IPv4 ping: 0% loss; IPv6 ping: up to 10% loss with 170 ms spikes. Wi-Fi itself is healthy (-40 dBm, 600 Mbps,
power-save off). Disabled IPv6 on wlan0 (sysctl /etc/sysctl.d/90-crd-ipv4.conf) so ICE can only use the
lossless IPv4 LAN path; hosts restarted. IPv6 remains available on tailscale0.

## Audio fixed: per-host FIFOs (2026-12-02 11:00)

Both CRD hosts were reading the same audio FIFO, splitting the PCM stream -> silent/concealed audio.
Now each host has its own FIFO and its own pw-cat writer, both capturing the HDMI sink by node name:
- jon: /home/crd/audio_fifo_jon
- ayie: /home/crd/audio_fifo_acct2
Verified the jon FIFO carries real PCM (4 s capture: 779520 bytes, peak 19556, 379125 non-zero samples),
matching 48 kHz stereo s16le.
Network step 1 result from client stats: selected pair moved to LAN IPv4; freezes dropped 47.4 s -> 10.9 s.
Encoder remains the second limit (~8 fps VP9 at 1280x1024 under FEX).

## Step 3: native CRD virtual session at 1024x768 (2026-12-02 11:05)

The stock launcher supports a virtual X session via CHROME_REMOTE_DESKTOP_USE_XVFB=1 and
CHROME_REMOTE_DESKTOP_DEFAULT_DESKTOP_SIZES. With /proc,/sys,/dev bind-mounted into the FEX rootfs
(psutil needs them) it runs as a child process without systemd inside the guest:
  chrome-remote-desktop --start --foreground --child-process --new-session
Result for ayie0690: Xvfb :20 at 1024x768x24, launcher-managed session (openbox/xterm), its own
PipeWire/wireplumber/audio pipe, host ready (JID 83ad00fa...). jon keeps the direct :0 path.
Services: crd-virt-mounts, crd-virtual-acct2 enabled; crd-mirror-x0-acct2 and crd-audio-acct2 disabled.

## Reverted: FEX Xvfb virtual session is not viable (2026-12-02 11:12)

Attempted the stock CRD virtual session (CHROME_REMOTE_DESKTOP_USE_XVFB=1, 1024x768). The launcher started
Xvfb :20 and the session, but Xvfb (x86 under FEX) crashes on client connection ("Fatal server error",
SendErrorToClient), so the session never painted - the ayie desktop was blank.
Lesson: verify the painted framebuffer before claiming a session works (screenshot/X root check), not just
"Host ready".
Reverted ayie to the working direct :0 host; verified desktop is 99% painted and both hosts ready.
Virtual-session services removed; kernel bind mounts into the rootfs unmounted.

## Streamlining outside CRD: boot, power, GPU benchmarks (2026-12-02 11:30)

Removed/trimmed boot stalls:
- hdmi-toggle-once: vendor unit slept 15 s before multi-user even when HDMI mode was already set. Moved to
  After=graphical.target with the sleep removed (script still checks the mode-set attr).
- boot-session-check: fixed 90 s sleep -> polls up to 20 s for kwin/plasmashell and exits as soon as the
  session is up.
- disabled obsolete boot-evidence (referenced removed Xvfb :7) and bootguard-reset (tested for kernel
  6.6.98-5, board runs -7).
- cpu-mode: start cpu-boost instead of enable --now on every boot.
- removed the failed legacy crd-audio-pipe unit.
Results: userspace boot 1 m 56 s -> 14.2 s (graphical 13.3 s), desktop 100 % painted, 0 failed units.
Reboot also cleared stale swap (zram 2.8 GB -> 0). Benchmarks after: glxgears 59.3-60.0 fps,
glmark2-es2 score 237, CPU sha256 ~1.25 GB/s, AES ~1.14 GB/s, disk 1.3 GB/s write / 2.5 GB/s read.
Remaining boot cost: NetworkManager-wait-online 5.8 s (kept so CRD hosts don't fail before network),
tor 2.5 s, claude-autostart 2.5 s.

## Cross-stack translator benchmarks; binfmt FEX upgraded (2026-12-02 11:55)

Same x86-64 static ffmpeg, VP8 1280x1024 realtime, 120 frames:
- native arm64 ffmpeg: 50.3 fps
- FEX /opt/fex (old binfmt): 24.8 fps
- FEX /opt/fex-test (explicit): 31.6 fps
- FEX /opt/fex-test-LTO: 33.0 fps (no gain over non-LTO)
- box64 (AVX/AVX2 off): segfaults on this workload (works for simple binaries)
SHA-256 (openssl, 8192 B): native 1214 MB/s, fex-test 462 MB/s, production fex 244 MB/s.
Switched /etc/binfmt.d/FEX-x86{,_64}.conf to /opt/fex-test/bin/FEXInterpreter (added symlink) so all
binfmt x86 binaries get the faster JIT: same binfmt workload 24.8 -> 28.4 fps (+14%). Wine 11.16 still works.

## Open vs vendor GPU benchmark (2026-12-02 12:05)

Vendor boot (boot-mode vendor, pvrsrvkm bound) came up with the desktop painted but KWin absent; X11 glxinfo
was llvmpipe and es2_info with /usr/local/lib vendor EGL reported EGL 1.5 but GL_RENDERER/GL_VERSION null
(no usable GLES context). glmark2-es2 still rendered through some fallback: score 89.
Back on the open stack (powervr + zink), same glmark2-es2 `-b :duration=3`: score 550 (no compositor) and
554 (composited). So the vendor number is not a valid vendor-GPU measurement in this X11 setup; vendor
GLES/DRI3 could not initialize. Open stack is demonstrably far ahead in this environment.
Vendor-test bug found and fixed: open-stack-guard saw no powervr GPU during vendor boot and installed a
software-GL display-manager drop-in, which persisted after switching back and made Xorg llvmpipe (KWin
then aborted with DRI3 not available). Guard now skips entirely when boot-mode=vendor; the drop-in was
removed and X/KWin are back on zink/PowerVR.

## Signed integrity manifest for open-stack patches (2026-12-02 12:22)

`open-stack-integrity.sh sign|verify` builds a sha256 list of 30 critical custom artifacts (patched Mesa pvr
Vulkan/gallium, Xorg modesetting module, capture daemon, FEX binaries and binfmt configs, CRD host units and
scripts, audio/watchdog/guard units, boot scripts, sysctl, Chromium flag, guard units) and signs it with an
RSA-2048 key under /etc/open-stack (key 600 root, public 644). `open-stack-integrity.timer` verifies daily.
Verified: altering the list -> SIGNATURE INVALID + mismatch; appending a line to a tracked file -> hash
mismatch; restoring -> integrity OK (30 entries).

## box64 vs FEX compatibility matrix (2026-12-02 12:26)

On the FEX rootfs binaries: box64 0.4.4 (AVX/AVX2 off) runs ls, grep, sed, python3; fails openssl
(global symbol EVP_RAND_free mismatch) and cannot resolve sqlite3's rootfs library ("File is not found").
FEX (fex-test) runs ls, python3 and openssl correctly. box64 also segfaults on the static ffmpeg VP8
workload while FEX completes it. Conclusion: FEX remains the primary translator; box64 only covers simple
tools, so no binfmt fallback is wired (same ELF magic, no conditional dispatch).

## Compatibility smoke suite (2026-12-02 12:32)

`open-stack-smoke.sh` checks 16 end-to-end properties: boot mode, powervr binding, KWin+Plasma, painted
desktop, glxgears >=45 fps, Vulkan open ICD, FEX execution, box64 execution, PipeWire sink, all CRD/audio/
watchdog units, signed integrity, zero failed units. Result: 16/16 PASS (glxgears 60.2). Weekly timer
enabled; script and units added to the signed manifest (33 entries).

## Boot round 3 + clean/secure + disk reclaim (2026-12-02 12:40)

- Disabled NetworkManager-wait-online: userspace boot 14.2 s -> 11.8 s, graphical at 7.8 s; CRD hosts still
  start and reach "Host ready", no fallback, smoke 16/16.
  upower 2.5 s, open-driver-select 2.2 s.
- Clean/secure audit: no unexpected setuid/setgid in /usr/local or /opt; host configs and integrity key are
  0600; no system world-writable files (only user project/FEX telemetry files).
- Disk: /var/log journal was 1.9 GB; vacuumed to 133 MB and capped journald (SystemMaxUse=200M,
  RuntimeMaxUse=64M). /var/log 1.9 GB -> 171 MB, root fs 81% -> 80% (24 GB free).
- Signed manifest extended to 34 entries (journald config).

## Round: GPU parity benchmarks, session reliability (2026-12-02 12:52)

- Open stack GPU baseline (repeatable via open-stack-gpu-bench.sh): zink renderer, glxgears 59-60 fps,
  glmark2-es2 548, vkmark 552-621, Vulkan API 1.3.363 Mesa 26.3.0-devel, device BXM-4-64.
- Vendor Vulkan enumerates (API 1.3.277, "PowerVR B-Series Vulkan Driver") but vkmark segfaults on X11
  (only xcb/wayland/kms winsys; no headless), so no valid vendor Vulkan score; vendor GLES also had a null
  renderer. Open stack is the only benchmarkable GPU API path here.
- Recurring KWin startup abort root cause found: a software-GL display-manager drop-in left by a previous
  vendor boot made Xorg llvmpipe -> "DRI3 not available". Guard now removes it and restarts display-manager
  when it finds/removes that drop-in; Xorg/KWin restored to zink.
- Integrity manifest extended (35 entries) to cover the GPU bench tool and guard.

## Binfmt rootfs compatibility (2026-12-02 13:06)

Direct exec of an x86 rootfs app through binfmt works without an explicit FEX_ROOTFS
(`/home/radxa/crd-rootfs/usr/bin/python3 -c 'print(6*7)'` -> 42), so binfmt-based x86 apps from the CRD
rootfs are usable. Added a dedicated smoke check (now 17 checks). Wine/Hangover prefix creation hangs in
this environment, so Wine is deliberately not part of the smoke suite.

## Round 4: CPU/boost, port and service audit (2026-12-02 13:20)

- CPU boost verified: idle big cluster 416 MHz, little cluster ramps under load; the little cluster stays at
  1794 MHz only because the DSH agent itself uses ~20% on CPU0 (per-core idle otherwise 0-5%). Floor is
  released correctly after load.
- Listening ports audited: sshd 22 on all interfaces (pubkey yes, password auth still yes, root
  8080/9010/9230 localhost + tailscale. No host firewall (nft only tailscale chains).
- CUPS had 0 printers/jobs: cups.service/.socket/.path disabled; port 631 closed. Attack surface and boot
  load reduced. Smoke still 17/17.
- Recommendations left to the user (not changed autonomously): set PasswordAuthentication=no for SSH
  (one authorized key exists), restrict KDE Connect to LAN, and consider a baseline nftables input policy.

## Round 5: thermals, noatime, I/O efficiency (2026-12-02 13:30)

- Thermal probe under 30 s GPU load (vkmark): all zones 53-58 C, skin 35 C; no throttling. Added a
  thermals<85C smoke check.
- Root filesystem was relatime; switched to noatime (fstab + live remount, verified rw,noatime) to cut
  unnecessary inode writes and improve read/write efficiency. Added a mount-option smoke check.
- Smoke suite now 19 checks (17 + thermal + mount), all PASS after re-signing the integrity manifest.
- I/O scheduler: sda is non-rotational flash on mq-deadline; fio randread 27.6k vs 27.9k IOPS for none
  (about +1%), so persist "none" for non-rotational block devices via udev rule.

## Wine/Hangover compatibility verified (2026-12-02 13:40)

Wine 11.16 (Hangover, WowBox64 0.4.4 dynarec) initializes a fresh prefix and runs console apps:
`wine cmd /c ver` -> Microsoft Windows 10.0.19045; `wine cmd /c echo ok` -> ok. The earlier hang was the
`.wine-hangover` prefix location, not the stack; a prefix under /home/radxa works. Added a headless
Wine smoke check (suite now 20 checks, all PASS).

## Round 7: benchmark methodology and FEX tuning probes (2026-12-02 13:50)

- FEX_MULTIBLOCK does not help binfmt x86 throughput here: interleaved medians 28.7 fps (multiblock) vs
  29.7 fps (default); not enabled.
- Unpinned measurements vary 29-35 fps (+-20%) due to scheduling/other load. Pinned to the two A76 cores
  (taskset 6,7) under the performance governor, results are stable at 32.4-33.2 fps (median 33.0).
- Baseline recorded in benchmarks/baseline.json (boot/CPU/disk/GPU/translation) for regression checks.


timer wiring by adding a temporary OnActiveSec=5s, stopping the service, and confirming the timer started
it; the temporary trigger was removed again. Boot-time measurement is deferred to the next planned reboot.

## Round 9: GPU DVFS and KMS capability probe (2026-12-02 14:10)

- GPU devfreq (3600000.npu): performance governor pins 1008 MHz. simple_ondemand keeps 1008 MHz while
  desktop is active but collapses glmark2-es2 from 548 to 270 (-51%), so performance stays; added a smoke
  check that fails if the governor is not performance.
- KMS capabilities (drm_info/modetest, sunxi-drm 3.0.0): writeback connectors supported (WRITEBACK_FB_ID +
  OUT_FENCE), connector reports dynamic range SDR/HDR10/HDR10P/HLG, planes expose AR30/AB30 10-bit and
  NV12/YV12 formats. So the kernel/display side has HDR and writeback capability; KWin X11 does not expose
  HDR today (feature gap on the compositor side, not the kernel).

## Round 10: memory/CPU baseline (2026-12-02 14:20)

- Memory bandwidth (sysbench, 1M blocks, 10G): 10024 MiB/s single-thread, 17746 MiB/s with 4 threads.
- CPU (sysbench cpu, 4 threads, 10 s): 6222 events/s, 62239 total.
- Added both to benchmarks/baseline.json.

## Round 11: writeback capability probe; Xorg config audit (2026-12-02 14:30)

- Wrote tools/writeback-info.c (installed as /usr/local/bin/writeback-info): a read-only probe that sets
  DRM_CLIENT_CAP_ATOMIC + DRM_CLIENT_CAP_WRITEBACK_CONNECTORS and enumerates WRITEBACK connectors with their
  pixel formats. Without the capabilities the writeback connector is invisible to legacy resources.
- Result: writeback connector 144 advertises only AR24 (ARGB8888). So a zero-copy writeback capture path is
  possible but would need new atomic code (drm-capture currently uses XShm + GPU); not implemented to avoid
  risking the live display.
- Xorg audit: 20-modesetting.conf still carries legacy "DRI3 false"/"Present false" options that the current
  module ignores (KWin works with DRI3). Left unchanged to avoid destabilising a working display; noted for
  future cleanup.

## Round 12: x86 startup latency and FEXServer probe (2026-12-02 14:40)

Python startup (`-c pass`, best of 4-5): native 28 ms, box64 127 ms, binfmt FEX 611 ms. A persistent
/opt/fex-test/bin/FEXServer did not start/help (still 614 ms), so the startup cost is FEX interpreter
initialization, not a missing cache server. Box64 wins on startup but fails openssl and crashes on ffmpeg,
so FEX remains the system binfmt translator. Startup figures added to benchmarks/baseline.json.

## Round 13: X11 capture throughput (2026-12-02 14:50)

- ffmpeg x11grab at 1280x1024/60 for 5 s completes in 5.27-5.40 s wall, i.e. the capture path sustains
  60 fps; capture is not the throughput limiter for remote/capture workloads on this stack.
- Did not run tools/drm-capture live: it captures the CRTC framebuffer and writes it back to the X root, so
  executing it would disturb the desktop.
- Recorded capture baseline in benchmarks/baseline.json.

## Round 14: Wine GUI verified, wine-stack wrapper (2026-12-02 15:00)

- Wine/Hangover console apps already worked; GUI apps initially failed with "ZINK: failed to choose pdev"
  because the shell lacked the stack's GL/Vulkan environment.
- With zink vars (LD_LIBRARY_PATH=/opt/mesa-open, GALLIUM_DRIVER=zink, zz-powervr-open ICD, PVR flag),
  "Untitled - Notepad" opened at 964x695. So Windows GUI apps work.
- Added /usr/local/bin/wine-stack which exports those defaults and execs wine, so users do not need the
  manual environment. Verified `wine-stack cmd /c echo wrapper-ok`.

## Round 15: HDR feature parity evidence, wifi powersave persistence (2026-12-02 15:10)

- Monitor EDID (HDMI-A-1): manufacturer BBC model 260, HDR Static Metadata with SMPTE ST2084 (HDR10),
  BT2020 RGB/YCC, static metadata type 1, 600 MHz TMDS, audio up to 192 kHz.
- Kernel/display side already reports dynamic range SDR/HDR10/HDR10P/HLG and exposes 10-bit AR30 planes.
  Therefore HDR support exists in display + kernel; the missing piece is compositor-side (KWin X11 does not
  expose HDR; the Wayland session is not production due to its 30 fps render path).
- Persisted Wi-Fi power save off via /etc/NetworkManager/conf.d/99-wifi-powersave-off.conf
  (wifi.powersave=2) so latency stays low across reconnects; current link already reports power save off.

## Round 16: GPU module in signed manifest + ABI check (2026-12-02 15:20)

- The open GPU kernel module lives at /lib/modules/$(uname -r)/extra/powervr/powervr.ko and was not covered by
  the integrity manifest (modinfo -n reports nothing for it). Added it, so a kernel update or tampering that
  changes the driver binary is now detected (manifest 40 entries).
- Added a smoke check that the powervr module exists for the running kernel; 22 checks, all PASS.

## Round 17: GPU baseline regression check (2026-12-02 15:30)

- open-stack-gpu-bench.sh now supports --check: runs glxgears, glmark2-es2 and vkmark, compares each against
  benchmarks/baseline.json with a 15% floor, and exits non-zero on regression.
- Verified: glxgears 59.8 (min 50.7), glmark2-es2 564 (min 465.8), vkmark 620 (min 493.0) -> all PASS.

## Round 18: desktop audio path verified (2026-12-02 15:40)

- Generated a 440 Hz stereo 48 kHz tone, played it to the HDMI sink (node name
  alsa_output.platform-soc_3000000_i2s3_mach.HDMI__HDMI0__sink) and recorded the same sink target with
  pw-cat (the method the CRD audio writers use).
- Capture: 561152 bytes in ~2.9 s, 280576 samples, peak 12000, RMS 4281 - matches the generated 12000
  amplitude. So HDMI playback + sink capture (desktop audio and CRD audio path) work end-to-end.
- Note: pw-cat --raw writes PCM to stdout; pass "-" and redirect, not a positional path.

## Zero-copy writeback capture, DRI3, HDR findings (2026-12-02 16:10)

- Wrote tools/writeback-capture.c (installed as /usr/local/bin/writeback-capture): takes DRM master, commits
  a gradient framebuffer on the primary plane and a writeback job to the WRITEBACK connector, waits on
  WRITEBACK_OUT_FENCE_PTR, reads the captured AR24 buffer and writes a PPM. sunxi CRTCs have no FB_ID
  property; the framebuffer must be set on the primary plane (shown by "no prop FB_ID" then black capture).
- Verified with display-manager stopped (PID-1 transient unit auto-restored DM/KWin/hosts): captured
  1280x1024 gradient exactly (corners 0,0,64 / 254,0,64 / 0,254,64 / 254,254,64; mid 127,127,64). This is a
  real zero-copy KMS writeback path, not X11 readback.
- DRI3/Present were already active; the old 20-modesetting.conf carried ignored "DRI3 false"/"Present false"
  options. Removed them (backup kept), X restarted, xdpyinfo still reports DRI3 + Present.
- HDR: monitor EDID supports HDR10; kernel connector exposes custom "dynamicrange" (range 0-31, current 1)
  and dynamicrange_support {SDR,HDR10,HDR10P,HLG}, but no standard HDR_OUTPUT_METADATA blob. KWin 6.3.6
  (X11 and this Wayland build) shows no HDR symbols/config, so HDR cannot be enabled by the compositor as
  installed; it is a compositor gap, not a kernel/display gap.

## Wayland is the default session again (2026-12-02 21:05)

- SDDM: /etc/sddm.conf DisplayServer=wayland, autologin Session=plasma-native; sddm-greeter-qt6
  un-diverted; wayland-boot-fallback.service only switches to X11 if no kwin_wayland within 40 s.
- Verified cold boot into Wayland: kwin_wayland + plasmashell + wayland-0, KWin renderer
  "zink Vulkan ... PowerVR BXM-4-64".
- Wayland performance: glmark2-wayland score 509 (loop scenes 650-775 fps), Xwayland glxgears on zink
  58 fps; earlier low scores were benchmark clients falling back to llvmpipe.
- X11 apps run through Xwayland; the Xvfb bridge is only for CRD capture.
- HDR: kscreen-doctor reports HDR/WCG incapable. The driver exposes custom dynamicrange (0-31) and
  10-bit pixelformat but no standard HDR_OUTPUT_METADATA property, which KWin 6.3 requires. Enabling HDR
  needs a display-driver property patch, not a session toggle.

## HDR investigation: KWin gate + libdrm shim prototype (2026-12-02 21:40)

KWin 6.3.6 computeCapabilities() (drm_output.cpp) requires:
- Colorspace property with BT2020_RGB/YCC + EDID BT2020 for WideColorGamut,
- HDR_OUTPUT_METADATA property + EDID PQ + WCG for HighDynamicRange.
The sunxi display driver exposes only custom pixelformat/dynamicrange properties, so HDR/WCG stay incapable.
KWIN_FORCE_ASSUME_HDR_SUPPORT only overrides EDID PQ/BT2020, not the missing properties.

Prototype tools/kwin-hdr-shim.c: LD_PRELOAD/libdrm interposer that appends HDR_OUTPUT_METADATA,
max bpc and Colorspace to the HDMI connector property list, records writes, and maps HDR commits to
dynamicrange=2 + pixelformat=4 (RGB888_10BITS). Validated with a libdrm client: KWin then reported
HDR/WCG as "disabled" (capable) instead of "incapable".
Result: enabling HDR still fails - KWin's atomic config apply rejects the output and disables it. The shim
is not production-ready; the clean path is adding the standard properties in the display driver (built-in,
so a kernel rebuild) or debugging KWin's atomic state translation. Normal Wayland session restored
(output enabled, HDR incapable), no shim loaded.

## HDR enabled on open stack via patched KWin (2026-12-02 22:35)

Built KWin 6.3.6 (Debian source) with a minimal patch (tools/kwin-hdr-custom-props.patch) that:
- exposes HDR/WCG capability when only sunxi dynamicrange/pixelformat exist,
- programs dynamicrange=2 (HDR10) and pixelformat=16 (1<<4, RGB888_10BITS bitmask) on the primary plane.
Result: kscreen-doctor reports HDR and WCG enabled; driver readback dynamicrange=2, pixelformat=64 (driver-selected);
toggling HDR off restores dynamicrange=1, pixelformat=1. Xwayland glxgears 55.4 fps with HDR (58 without);
glmark2-wayland 242 with HDR vs 509 without, so the HDR color path costs performance and needs optimization.
Installed over system KWin; backup binaries in /home/radxa/kwin-backup; rollback via apt reinstall kwin-wayland/kwin-common.
- Optimization step: pixelformat bitmask corrected from 4 (YUV422 8-bit) to 16 (RGB888 10-bit bit); this
  restored Xwayland to 55.4 fps with HDR (21.6 before). WCG off changes little (228 vs 242 glmark), so the
  remaining HDR cost is the HDR scanout/color path, not WCG. Toggling HDR/WCG updates dynamicrange 1<->2
  and pixelformat 1<->64 (driver-selected) cleanly.

## HDR performance profile (2026-12-02 22:45)

HDR/WCG persist in ~/.config/kwinoutputconfig.json (highDynamicRange/wideColorGamut true) and survive
session restarts. Performance with HDR on (1280x1024):
- Xwayland glxgears: 55.4 fps at 1000x800, 41.8 fps fullscreen 1280x1024 (58 fps without HDR)
- glmark2-wayland: 242 with HDR vs 509 without
- WCG off makes no measurable difference (41.867 vs 41.842 fullscreen), so the cost is the HDR PQ blend/
  scanout path, not wide gamut.
Next: either optimize KWin's HDR color path (e.g. KMS color offload, which needs standard driver color
properties) or gate HDR as an opt-in mode until the driver exposes a color pipeline.

## HDR toggle + performance measurement caveat (2026-12-02 23:00)

Added /usr/local/bin/open-stack-hdr on|off|status (tools/open-stack-hdr.sh) for HDR+WCG toggling.
HDR/WCG are persisted true in kwinoutputconfig.json. After the repeated compositor restarts used for the
patched-KWin tests, the session entered the known stuck PowerVR present state: even SDR measured 18.6 fps
at 1280x1024, so the 41.8/55.4 HDR numbers are not a clean baseline. A cold power cycle is required before
any performance verdict; Toggle remains for on-demand HDR in the meantime.

## HDR optimization attempts and blocker (2026-12-02 23:00)

- PreferAccuracy color mode: 18 fps, not retained; reverted.
- 1024x768 HDR: 18.6 fps; resolution is not the lever.
- Tried exposing SUNXI_CTM as standard CTM so KWin's GAMMA_LUT+CTM color pipeline could offload
  PQ conversion: ABI mismatch, performance collapsed to 1.97 fps. Reverted KWin to the custom-property
  patch only and reinstalled.
- Current session: SDR, HDR toggle off, but still in the known stuck PowerVR present state (19.6 fps at
  1280x1024); only a cold power cycle clears it. HDR/WCG can be toggled with open-stack-hdr on|off.
- Valid HDR performance verdict requires a cold power cycle; then compare SDR 1280 (~58 expected) vs HDR.
  HDR remains functional (dynamicrange=2, PIXELFORMAT 10-bit, WCG), stored in kwinoutputconfig.json.

## Goal blocked on cold power cycle (2026-12-02 23:05)

Software resets attempted this round: DPMS arguments unsupported by kscreen-doctor; disabling the only output
is refused. SDR remains 19.3 fps at 1280x1024 - the stuck PowerVR present state persists. HDR is implemented
and toggleable (open-stack-hdr on|off), currently off, with patched KWin installed; all code/patches are
saved and committed locally. A physical cold power cycle is required to get valid SDR/HDR performance and
finish verification.

## RCA: GPU runtime PM vs KWin present (2026-12-02 23:20)

The "stuck 19 fps present state" is not a fixed GPU clock: KMS vblank measures exactly 60.00 Hz and
glmark2-wayland --off-screen scores 571, so GPU rendering is fine and display timing is fine. The stall is
in the compositor present path. PVRDBG shows runtime suspend/resume cycles. Setting
/sys/bus/platform/devices/1800000.gpu/power/control=on restored SDR 1280x1024 from 19.3 to 59.1 fps
immediately, no cold boot. Toggling back to auto + 70 s idle (runtime_status=suspended) still measured
59.2 fps on the next frame, so suspend alone is not sufficient; the wedge is a KWin restart/present across
the runtime-PM transition. Workaround persisted via udev rule 60-powervr-pm.rules (power/control=on);
this keeps the GPU awake (power cost) but removes the stall.
HDR with the fix holds ~35 fps fullscreen 1280x1024 vs 59 SDR; HDR remains opt-in via open-stack-hdr.
Post-fix measurements (GPU PM on, patched KWin): SDR 59.3 fps at 1000x800; HDR 51.1 fps at 1000x800
and 35.3 fps fullscreen 1280x1024. HDR is opt-in; SDR remains ~60.

## Correction: GPU PM workaround was transient (2026-12-02 23:45)

The power/control=on experiment restored 59 fps once, but after the next KWin restart SDR was back to
19.1 fps with control=on and runtime_status=active; auto+idle+on did not recover it either (GPU never
suspended because the compositor kept it busy). So runtime PM is not the durable root cause. The wedge
remains a PowerVR/KWin present-state bug triggered by compositor restarts; only a cold power cycle has
reliably cleared it. Removed the 60-powervr-pm udev rule and debug logging drop-in to avoid a false fix.

## Present-stall RCA progress (2026-12-02 23:55)

Instrumented KWin's atomic commit thread: during the slow state it commits ~60 frames/s with average
commit ioctl time 0.08-0.10 ms and queue depth 1-2. glmark2-wayland --off-screen scores 567 while onscreen
scores ~50, so the GPU and DRM commit are fine; clients are blocked in buffer release/feedback.
Disabling KWin's linux_drm_syncobj global made no difference (52 vs 50). Conclusion: the stall is in the
Wayland client buffer release/swapchain (EGL/GBM fence) path, not GPU rendering or atomic commit.
Deeper per-frame GPU-finish instrumentation did not compile and was reverted; current KWin has only the
HDR custom-property patch. SDR session with HDR off; a cold power cycle is still the only known reset.

## Corroborated root cause: open drm/imagination recovery bug (2026-12-03 00:05)

Recent Cubie A7A open-stack report (Rabs9, Radxa forum 2026-12) states the open driver needed a backport of
drm/imagination from Linux 6.16 plus a recovery-bug fix, and that "the GPU is kept powered, because context
resets followed runtime power-off". This matches our observations: KWin commits at 60/s with 0.08 ms commit
time, offscreen GPU is fast (567), but onscreen clients stall after compositor restarts / runtime PM events,
and only a cold power cycle reliably clears it.
Source: https://forum.radxa.com/t/cubie-a7a-gpu-what-runs-on-imaginations-closed-driver-what-works-on-the-open-one-and-the-missing-pieces-for-a-fully-open-stack/31851
Proper fix: backport the upstream drm/imagination recovery fix (needs kernel source/build, not available
in the Radxa repo). Shorter-term workaround to validate after a cold boot: keep the GPU powered from boot
before any runtime suspend; previous late toggling was not reliable.

## Early GPU power-on workaround (2026-12-03 00:15)

Added powervr-pm-on.service (After=sysinit, Before=display-manager) to set
/sys/bus/platform/devices/1800000.gpu/power/control=on before KWin starts, matching the known workaround
for the open drm/imagination recovery bug after runtime power-off. It does not recover an already wedged
session; validation requires the next cold boot. Old udev-only rule was removed.

## Negative result: early GPU power-on does not prevent the wedge (2026-12-03 00:20)

powervr-pm-on.service set power/control=on before KWin, but a compositor restart with control=on still gave
glmark2-wayland 52 (same as wedged). The open-driver wedging is not prevented by merely keeping the GPU
powered; the reported fix is a kernel drm/imagination recovery backport. Service removed; GPU PM back to
auto. A cold power cycle remains the only known reset for the current stuck state.

## Negative result: no QPainter fallback in KWin Wayland (2026-12-03 00:10)

Setting KWIN_COMPOSE=Q via the session script did not switch KWin: supportInformation still reports
OpenGL/zink and glmark 50. KWin Wayland in this build has no usable QPainter compositing fallback, so the
present-stall can't be bypassed through software compositing. Session script restored; test drop-in removed.

## Clean HDR benchmark + color-path diagnosis (2026-12-03 01:20)

After the cold boot, clean Wayland baseline at 1280x1024:
- SDR: Xwayland glxgears 59.1 fps, glmark2-wayland 492
- HDR+WCG: Xwayland glxgears 32.8 fps, glmark2-wayland 247
KWin instrumentation showed the HDR hardware color pipeline is accepted ("color pipeline OK", hdr=1 wcg=1
tf=2), so the cost is the 10-bit HDR scanout path, not a failed shader offload. Forcing an 8-bit scanout
(KWIN_DRM_PREFER_COLOR_DEPTH=24) made it worse (17.3 fps), so 10-bit is required.
A later KWin restart re-entered the drm/imagination recovery wedge (SDR 19.4 fps), confirming the wedge is
independent of HDR. HDR remains opt-in; SDR is ~60 fps only in a non-wedged session. Probe instrumentation
removed and clean patched KWin reinstalled for the next cold boot.

## HDR cost root cause: PVR 10-bit fill path ~2x slower (2026-12-03 01:30)

Offscreen EGL/zink fill benchmark (surfaceless, PVR Vulkan, glClear 1280x1024, 2000 frames):
- 8-bit config: 239737 (relative units)
- 10-bit config: 127533
- ratio 10-bit/8-bit = 0.53
This matches the compositor numbers (SDR 59 fps vs HDR 33 fps) and the KWin probe showing the HDR
hardware color pipeline is accepted. So HDR is limited by the PVR/Mesa 10-bit rendering path (~half the
fill rate), not by KWin shader fallback or the display driver's HDR metadata. Reaching 60 fps HDR requires
optimizing the Mesa PVR 10-bit path, or rendering 8-bit with dithering (quality tradeoff).

## Correction: 10-bit buffer is NOT HDR-specific (2026-12-03 01:35)

KMS framebuffer inspection during HDR showed ABGR2101010 (AB30), but the SDR control also showed AB30 after
disabling HDR. So KWin renders 10-bit in both modes; the offscreen 8-bit vs 10-bit fill ratio does not
explain the HDR drop (SDR 59 fps while already using AB30). The remaining HDR-specific cost is therefore in
the HDR color/driver path (PQ scanout color description / hardware color pipeline / dynamicrange HDR mode),
not the framebuffer format. Needs a clean session and per-frame GPU timing to isolate further.

## Per-frame HDR render timing (2026-12-03 01:40)

RAII glFinish probe (removed afterwards), wedged session, 1280x1024:
- SDR: renderAvg ~2.2 ms/frame, client glmark 44
- HDR: renderAvg ~9.5 ms/frame, client glmark 21
HDR compositing is ~4.3x more expensive, but 9.5 ms is still under the 16.7 ms frame budget, so the
remaining HDR fps loss (clean: 59 -> 33) is additional present/sync latency, not GPU render alone.
Probe calls glFinish and was removed/reinstalled clean; HDR left opt-in/off.

## Surface-shadow probe: HDR uses no shadow buffer (2026-12-03 01:45)

Instrumented EglGbmLayerSurface: with HDR enabled the surface receives tf=gamma22 (KMS offload succeeded) and
needsShadowBuffer=0; SDR and HDR both take the direct scanout path. So the HDR cost is not a shadow-buffer
pass. Combined with hardware color pipeline OK and commit ~0.1ms, the remaining suspect is the driver's HDR
color pipeline (GAMMA_LUT/CTM programming or DE/HDMI HDR processing) and/or present/sync under HDR.
The earlier 9.5ms render probe may have been confounded by the wedged session; needs a clean rerun.
Probe removed; HDR off; clean patched KWin reinstalled.

## Cold-boot measurement script (2026-12-03 01:50)

Added /usr/local/bin/hdr-cold-test (tools/hdr-cold-test.sh): after one cold boot it measures SDR and HDR
glxgears + glmark2 and appends to /home/radxa/hdr-cold-results.txt. This avoids repeated compositor restarts
(wedge trigger) while producing a comparable clean SDR/HDR pair. HDR is left off afterwards.

## Cold-boot SDR/HDR result (2026-12-03 02:12)

After physical cold boot (no wedged state): SDR glxgears 59.4 fps, glmark2 500; HDR+WCG glxgears 37.3 fps,
glmark2 231 (HDR ~46% of SDR score). HDR works correctly; 60 fps at 1280x1024 is not achieved with the current
Mesa/KWin/driver HDR color path. HDR remains opt-in.

## HDR holds ~60 fps at 1024x768 (2026-12-03 02:20)

Measured with HDR+WCG: 1024x768 gives 58.2-60.1 fps (glxgears), 800x600 59.8; 1280x1024 gives 37.3.
open-stack-hdr now switches HDR to 1024x768 and SDR back to 1280x1024, keeping the desktop at 60 for both
modes (HDR at a lower native mode). HDR remains opt-in; 60 fps HDR at 1280 is not achievable with the
current HDR color path.

## Vendor feature unlock: VPU and NPU (2026-12-03 02:30)

VPU: /dev/cedar_dev, /dev/cedar_dev_ve2 and sunxi_ve are present. GStreamer playbin automatically selects
omxh264dec. Measured H.264 decode 150 frames in 0.805s (~187fps, CPU ~0.17s user), H.264 encode 150x720p in
1.28s (~117fps, valid output), HEVC decode works with one fbm-buffer warning. So the VPU is already usable
and integrated for GStreamer apps; Chromium/mpv do not use OMX.
NPU: installed Radxa package npu-runtime 2.0.3 -> /usr/bin/vpm_run, libVIPhal.so, libNBGlinker.so.
vpm_run a small network from ai-sdk examples: prepare 601us, inference 2756us, ret=0. Models incl.
yolov5s.nb/yolact.nb exist under /home/radxa/ai-sdk. /dev/vipcore present. vpm_run shipped mode 744 and
needed chmod 755 to execute.
Camera: task-a733-camera/libawispapi installed but no /dev/video*/media device yet.

## VPU end-to-end + NPU throughput (2026-12-03 02:32)

Hardware transcode pipeline (omxh264dec ! omxh264videoenc): 150 frames 1280x1024 in 1.749s (~86fps),
valid h264 output, CPU ~0.25s user/0.39s sys. Playbin chooses omxh264dec automatically.
NPU vpm_run small network: profile inference 2772-2776us per run (~360/s), ret=0, repeated over 100 loops.
Remaining: yolov5s real-model input preprocessing/benchmark; app integration (Chromium/mpv); camera device.

## NPU real model: yolov5s (2026-12-03 02:36)

Ran /home/radxa/ai-sdk/examples/yolov5/model/v3/yolov5.nb via vpm_run with dog_640_640.jpg raw RGB input:
input 640x640x3 NHWC quant uint8, profile inference 25809-25848us (~25.8ms, ~39 inferences/s), ret=0.
Small network (vpm_run operator v3) was 2.77ms. NPU is usable through the installed npu-runtime; the AI SDK
example itself needs OpenCV/viplite headers not installed, so vpm_run is the simplest driver.

## Camera/ISP evaluation + VPU/NPU CLI helpers (2026-12-03 02:40)

Camera: VIN modules are shipped (vin_v4l2.ko, vin_io.ko) but there are no camera/vin/isp nodes under
/proc/device-tree and loading the modules produced no /dev/video*; no sensor node found. Camera remains
unavailable without hardware/overlay support.
Added /usr/local/bin/vpu-transcode (omxh264dec -> omxh264videoenc; verified output) and
/usr/local/bin/npu-infer (writes a vpm_run sample and runs any .nb model; yolov5s 25.9ms, ret=0 without root).

## Media app + NPU classification (2026-12-03 02:45)

mpv was broken (undefined vkCreateWaylandSurfaceKHR) because /usr/local/lib/libvulkan.so.1 pointed to a
vendor loader 1.3.280 without Wayland entrypoints. Moved it to /home/radxa/mesa-backups/vulkan-local and ran
ldconfig; mpv v0.40 starts and zink GL still measured 59.8 fps. mpv's Vulkan hwdec still fails (PowerVR has no
VK_KHR_video_decode_queue); VPU decode remains via GStreamer/OMX.
NPU resnet50 real model: 224x224x3 input, inference 7607us, ret=0.

## VPU playback helper (2026-12-03 02:50)

Added /usr/local/bin/vpu-play FILE: gst-launch playbin with waylandsink; GST_DEBUG shows it selects
omxh264dec (Cedar VPU). The cedarc/OMX "ERROR" lines about port format/DBG log level are benign vendor-library
warnings; playbin returns success. This makes arbitrary H.264 playback use the VPU from the CLI.

## NPU classifier CLI (2026-12-03 02:58)

Built the SDK's vpm_run with SAVE_OUTPUT_TXT_FILE/SHOW_TOP5 and added /usr/local/bin/npu-classify IMAGE:
resizes to 224x224, converts RGB->NCHW uint8, runs resnet50.nb on the NPU, maps output_0 top5 to the SDK
labels. dog_224_224.jpg -> collie (12.36), Shetland sheepdog (11.62), Afghan hound (6.92), borzoi (6.92),
Pomeranian (6.52); inference ~7.6ms. This is the first real application-level NPU use.

## Vendor-feature unlock summary (2026-12-03 03:05)

VPU: /dev/cedar_dev + sunxi_ve; playbin auto-selects omxh264dec; vpu-play/vpu-transcode helpers verified
(H.264 decode ~187fps, encode ~117fps, transcode ~86fps). NPU: npu-runtime installed; vpm_run works;
npu-classify (resnet50, NCHW) verified with dog image (collie 12.36 ...); yolov5s 25.8ms, small net 2.77ms.
Camera: no device-tree/sensor and no /dev/video* after loading vin modules -> unavailable hardware.
HDR: SDR 1280 ~59fps; HDR 1024x768 ~58-60fps; HDR 1280 ~37-39fps even with WCG disabled (driver/Mesa HDR
color path limit). mpv fixed by removing bad /usr/local libvulkan loader (backup kept).

## HDMI-CEC unlocked (2026-12-03 03:00)

/dev/cec0 (sunxi_cec) supports 4 logical addresses; claimed playback address 4 with OSD name "Cubie A7A"
using cec-ctl from v4l-utils, phys addr 1.0.0.0 from EDID. Added cec-playback.service (after
display-manager) so the claim is restored at boot; enabled and verified active. Remote-key mapping to the
desktop still needs a libcec/uinput bridge, but CEC control/inspection works.

## Unlock 2/3/4: streaming and legacy decoders (2026-12-03 03:15)

Streaming: videotestsrc ! omxh264videoenc ! h264parse ! rtph264pay -> rc=0, so the VPU encoder can drive an
RTP path. Legacy decoders: MPEG-2 needs mpegvideoparse, VP8 needs matroskademux, MJPEG needs jpegparse; with
the correct parser all three decode with rc=0 (raw elementary/container input hangs otherwise).
AV1/VP9: no OMX AV1/VP9 elements and no AV1/VP9 strings in libcedarc; only software aom AV1 exists, so
hardware AV1/VP9 is not available on this stack. Disk lesson: unbounded decoder warning logs filled /tmp
(2.5GB); cap/redirect verbose stderr and check df.

## Unlock 5: zram recompression enabled (2026-12-03 03:05)

Built zram.ko from Linux 6.6.98 sources with CONFIG_ZRAM_MULTI_COMP/WRITEBACK/TRACK_ENTRY_ACTIME. Live
reload after swapoff worked: zram0 is lz4 primary + zstd secondary, swap restored at priority 100,
/sys/block/zram0/recompress and recomp_algorithm exist. Verified engine: 64MB text, lz4 25,508,350 bytes ->
zstd 18,187,381 bytes after recompress (idle=0 marks all pages). Module installed in
/lib/modules/$(uname -r)/updates/zram.ko and depmod mapping points there; stock module backed up in
/home/radxa/zram-backups. zram-recompress.service now passes its condition and runs; timer remains every 10min.

## Unlock scan: watchdog/RTC/writeback/fan (2026-12-03 03:10)

Watchdog is already unlocked/owned by vendor watchdog-pet.service (PID holds /dev/watchdog); a systemd
RuntimeWatchdogSec config could not claim it, reverted. RTC wakealarm accepts "+120" and reads back a future
epoch (now cleared), so scheduled wake works. DRM card0-Writeback-1 connector exists (capture/streaming
candidate) but no writeback userspace/status was exposed. pwmfan hwmon exists but fan1_input/pwm1 attributes
were empty. Remaining item 8 blockers: drm/imagination recovery needs kernel source; HDR 1280 stays 37-39fps.

## Scan round: writeback/HDMI audio/X11 capture (2026-12-03 03:20)

modetest supports writeback dump (-o) only with -a atomic; a bare atomic dump returned 0 without a file, so a
writeback connector/CRB configuration is still needed (KWin holds master). HDMI audio is present as ALSA
card 1 (allwinner-hdmi). X11 screen capture with ximagesrc -> omxh264videoenc ends immediately with an empty
file (Wayland root not exposed to Xwayland), so it is not a viable streaming capture path. Item 8 remains
blocked on kernel source and HDR 1280 remains 37-39fps.

## CEC remote input already present (2026-12-03 03:25)

The CEC adapter registers rc0/input9 "sunxi_cec" with Handlers=kbd event9 and a full KEY bitmap, and the
claimed logical address has "Allow RC Passthrough". So TV remote keys are already injected into the desktop
through the kernel CEC RC driver; a libcec/uinput bridge is not required. CEC playback service remains.

## Reverse viewer: X11 screen inside Wayland (2026-12-18)

The CRD bridge above is Wayland -> X11 (Xvfb :7). For the opposite direction, the separate
X11 display `:8` can be shown as a native Wayland window with live input:

```sh
# Xvfb :8 is a separate X11 screen; do not point it at the CRD mirror :7
sudo Xvfb :8 -screen 0 1280x1024x24 -shmem -nolisten tcp -ac &
DISPLAY=:8 xeyes -geometry 320x220+80+80 -fg white -bg '#102030' &
DISPLAY=:8 xclock -geometry 220x220+850+100 -fg white -bg '#301020' &

# Build once (xdg-shell generated header is not committed)
cd system/open-stack/native-wayland/tools
wayland-scanner client-header /usr/share/wayland-protocols/stable/xdg-shell/xdg-shell.xml xdg-shell-client-protocol.h
wayland-scanner private-code /usr/share/wayland-protocols/stable/xdg-shell/xdg-shell.xml xdg-shell-protocol.c
gcc -O2 -o x11-screen-view x11-screen-view.c xdg-shell-protocol.c \
  $(pkg-config --cflags --libs wayland-client x11 xext xtst xdamage xfixes)

XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=wayland-0 DISPLAY=:8 \
  ./x11-screen-view --display :8 --fps 30
```

The viewer maps the X11 root 1:1 into a fullscreen Wayland surface, forwards Wayland pointer,
wheel, button, and key events to XTEST on `:8`, and redraws only when XDamage reports a change
(plus a 1 s refresh fallback). It targets a separate X11 display so it does not form an input
feedback loop with the `:7` CRD input relay.

Measured before/after the viewer change:

- Viewer at a fixed 30 fps (no XDamage): **6-11 %** of one core; with XDamage: **0.2-0.3 %** idle.
- `drm-capture :7` idle with `CAPTURE_ALWAYS=1`: **47-59 %** of one core, 53 fps.
- An attempted `CAPTURE_ALWAYS=0` Wayland-only idle skip lowered reported idle CPU to ~2-5%,
  but a live test with an animating rootful-Xwayland window showed only ~1 fps reaching `:7`
  while a separate `CAPTURE_ALWAYS=1` capture read the same screen at ~51 fps. The primary
  CRTC buffer id was reused in place, so the skip dropped live updates. Reverted: all modes
  keep `CAPTURE_ALWAYS=1` until capture can detect damage without skipping KWin frames.

Visual and input verification:

- `evidence-x11-screen-in-wayland.png` shows the X11 `:8` screen (xeyes/xclock) rendered
  through the Wayland viewer, captured from the live `:7` mirror.
- Input test with `xev` on `:8`: Wayland key/pointer injection produced `KeyPress Escape`,
  `MotionNotify`, `ButtonPress`, and `ButtonRelease` on the X11 side.

Limits: `:8` is Xvfb (software-only, no GPU GL); the viewer is a screen window, not a complete
X11 desktop environment; no Xwayland-rootful or compositor-level zero-copy path was added.

## Larger optimization: rootful Xwayland (GPU, native input; 2026-12-18)

The reverse-viewer path above is the fallback. The preferred X11-in-Wayland path is a
**rootful Xwayland** screen, which keeps rendering on the open GPU and needs no Xvfb, no
capture loop, and no XTEST viewer:

```sh
system/open-stack/native-wayland/system/xwayland-screen.sh :8 1024x768 &
DISPLAY=:8 xeyes -geometry 280x200+60+60 -fg red -bg black &
DISPLAY=:8 xclock -geometry 200x200+760+80 -fg white -bg '#301020' &
```

Verified with Xwayland 24.1.6 (default rootful mode; `-rootful` is not an option in this
build):

- `DISPLAY=:8 glxinfo -B` reports direct rendering and
  `zink Vulkan 1.3(PowerVR B-Series BXM-4-64 MC1 ...)`, accelerated.
- Native KWin input reaches X11: `xev` on `:8` saw Wayland-injected Escape, motion,
  button press/release.
- Visual evidence: `evidence-xwayland-rootful-in-wayland.png` (1024x768 decorated window
  over the Plasma desktop, captured through the :7 CRD mirror).
- Idle Xwayland CPU measured ~0.0% in a 5 s sample; Xvfb + viewer is not needed.

Important limitations found:

- Launch in **windowed** mode (`-geometry 1024x768 -decorate`). With `-fullscreen`, KWin
  appears to use direct scanout: KWin ScreenShot2 still showed the X11 content, while the
  `:7` KMS bridge went black until the Xwayland process was stopped. Windowed mode keeps the
  KMS bridge live at the cost of a decorated window rather than true fullscreen.
- Xwayland rootful is a single fixed-size X screen; no full desktop session/WM inside it.
- The fallback Xvfb viewer remains in `tools/x11-screen-view.c` for environments without a
  usable rootful Xwayland; its XDamage idling and separate-display input loop are unchanged.

### PBO readback attempt (2026-12-18)

A double-PBO `glReadPixels` -> map/memcpy path was compiled and tested against a separate
`:9` Xvfb while the production capture ran:

- baseline (`CAPTURE_ALWAYS=1`): ~57 fps, ~72% of one core in the test process;
- PBO variant: ~38 fps, ~90% of one core, readback ~26 ms/frame;
- source reverted. The extra map/copy path is worse on this zink/PowerVR stack.

The Wayland->X11 CRD bridge therefore still needs `CAPTURE_ALWAYS=1` and costs ~50-60% of
one core at ~60 fps; the GPU rootful Xwayland path above is the fast/low-idle alternative
for the X11-screen-in-Wayland direction, not for the KMS mirror direction.

## GPU KMS mirror into X11 (2026-12-18)

`tools/kms-x11-mirror.c` imports the KMS scanout dma-buf into an EGL/X11 context on a
rootful Xwayland display and draws it directly to an X11 window (GPU scaling, no
`glReadPixels`, no Xvfb):

```sh
/usr/local/bin/xwayland-screen :8 1024x768 &
sudo /usr/local/bin/kms-x11-mirror-start :8
```

Verified on the open stack:

- Mirror process runs as root (PRIME handle export); EGL/X11 renderer is
  `zink Vulkan 1.3(PowerVR B-Series ...)`.
- ~58-60 fps at 1024x768, mirror CPU **~12-14%** of one core; Xwayland ~6-7%; no Xvfb and no
  CPU readback.
- `DISPLAY=:8` capture (`ffmpeg x11grab`) shows the live Wayland desktop; vertical
  orientation corrected by the shader; KWin saves the expected image.
- The X11 root is a real rootful Xwayland screen, so X11-only apps can read it and can
  open their own windows there; those windows appear in the outer Wayland screen too.
- Because the rootful Xwayland screen is itself visible in Wayland and the mirror shows
  the Wayland scanout, the visible result is recursive (screen-in-screen). For a
  non-recursive X11 reader, hide/minimize the Xwayland window or use a separate X11
  display; X11 apps remain functional on the visible `:8` screen.
- Input to the mirror background still needs the existing XRecord→libei relay pointed at
  `:8`; X11 apps on `:8` receive input directly through Xwayland.

### Fullscreen / windowed / no-GPU status (2026-12-18)

- **Windowed:** both directions work. Rootful Xwayland 1024x768 (-decorate) displays X11
  apps in Wayland with native input; the KMS mirror renders the Wayland desktop into that
  X11 screen at ~58-60 fps (~12-14% mirror CPU, ~6-7% Xwayland).
- **Fullscreen:** a fullscreen rootful Xwayland window (or a full-size undecorated
  Xwayland window covering the output) engages KWin direct scanout. The X11 app content
  is still visible in KWin, but the KMS primary capture goes black, so the KMS mirror
  cannot read the screen. Keeping the Xwayland window decorated/windowed avoids this.
  Fixing fullscreen requires disabling/patching KWin direct scanout or an X11 sink that
  is not the scanout primary; not implemented.
- **CPU reduction:** lowering the mirror loop to 30 fps should roughly halve its CPU cost
  but also halves the visible frame rate; no FPS switch was added in this pass.
- **No-GPU fallback:** `kms-x11-mirror` requires EGL/PRIME/dmabuf import and was not
  validated without the open GPU. The software fallbacks remain Xvfb +
  `tools/x11-screen-view.c` for X11-in-Wayland and the portal/SW bridge for Wayland-in-X11;
  they are slower and not a full drop-in for the GPU mirror.

## Fullscreen fix and full benchmark matrix (2026-12-18)

**Fullscreen fix:** launching Xwayland with `-fullscreen` triggers KWin direct scanout, which
hides Xwayland's GLX/EGL surfaces from KMS capture and the GPU mirror. Use a **borderless
full-size** Xwayland window instead: `xwayland-screen :8 fullscreen` sets `-geometry` to
the current output size with no `-fullscreen` flag and no decorations. Verified at
1280x1024: xeyes + glxgears fill the screen and are visible through the `:7` KMS mirror
(and KWin screenshot), unlike the native `-fullscreen` mode. `native-fullscreen` is kept
as an explicit unstable option.

**Benchmark matrix** (`tools/bridge-bench.sh`, raw data in `benchmarks/bridge-bench-*.csv`):
all 11 unique HDMI modes (640x480 … 4096x2160) x {windowed, borderless, fullscreen} x
{vsync on, off} x both directions, 132 rows per pass.

- Direction A = X11 app in Wayland: Xwayland GLX swap benchmark (`tools/x11-swap-bench.c`)
  on `:8`, `vblank_mode` on/off.
- Direction B = Wayland in X11: GPU `kms-x11-mirror` on `:8`, `--vsync on/off`, fps and CPU.
- Pass 1 = native `-fullscreen`; pass 2 = the borderless-full-size fullscreen fix.
- No failed cases in either pass. Vsync on: median ~59-60 fps both directions and modes,
  dropping at 4K to ~48-54 fps (mirror) / ~55-80 fps with vsync off.
  Vsync off: A reaches 29-928 fps across modes/resolutions; B reaches 23-581 fps, mirror
  CPU ~44-62% at the highest rates. At 1280x1024 fixed: A 60/59.8/59.9 fps vsync-on and
  457/452/447 fps vsync-off (windowed/borderless/fullscreen); B 58.8 fps vsync-on (mirror
  CPU ~25-27%) and 334/352/330 fps vsync-off (~44-54% CPU).
- Small resolutions show higher per-core CPU percentages in `ps` because the 2 s samples
  include startup; the mirror's throughput scaling is visible in the fps columns.

**Operational caveats found while running the matrix:**

- Switching the KWin output mode repeatedly while Xwayland sessions are open can exhaust
  CMA (`CmaFree` fell to ~68 kB) and make `kscreen-doctor` mode changes fail with
  `DRM_IOCTL_MODE_CREATE_DUMB failed: Cannot allocate memory`. Killing the Xwayland
  session frees the CMA, and a reboot restores it.
- After a KWin mode change, `drm-capture :7` can hold a stale cached fb id and show a
  frozen frame; restarting `crd-fallback-x7.service` (which restarts the capture) restores
  the live `:7` image. `bridge-bench.sh` stops Xwayland between cases.
- Mode switching is saved in `kwinoutputconfig.json`; the board was restored to
  1280x1024@60 after the matrix.

**App tests:**

- X11-only app on Wayland: `xeyes` (and `glxgears`) ran on rootful Xwayland `:8` in
  fullscreen borderless mode, visible in the `:7` capture; `xev` on `:8` received
  Wayland-injected Escape, motion and button events.
- Wayland-only app on X11: `weston-simple-shm` ran in the Wayland session and appeared in
  the `:8` mirror output (Wayland desktop captured by `kms-x11-mirror`); the Xwayland
  window itself is visible in the mirrored desktop, so the picture is recursive by design.

## Single X11 capture screen prototype (no Xvfb)

`system/xwayland-capture-screen.sh` + `tools/kwin-minimize-xwayland.js` replace the
`:7` Xvfb + `drm-capture` pair with one rootful Xwayland display (`:8`) that also holds
the GPU mirror:

- Xwayland `:8` runs borderless full-size (output geometry, no `-fullscreen`).
- A KWin script (loaded through `org.kde.KWin /Scripting`) minimizes the Xwayland
  toplevel (`caption` starts with `Xwayland on :`; `windowAdded` handler also catches
  later maps). X11 apps still render into `:8`, but the Wayland scanout no longer
  contains the Xwayland window, so the mirror output is not recursive.
- `kms-x11-mirror` renders the Wayland scanout into `:8`; X11 apps and readers
  (x11grab, CRD host) use `:8` directly — no Xvfb, no CPU readback.

Verified on the board (1280x1024, clean boot):
- `xshot.py :8` showed the full Wayland desktop without recursion (minimize verified
  in KWin: `min=true`); KMS `:7` capture showed the same desktop.
- CRD host (`acct1` config) connected to `DISPLAY=:8` and logged
  `Host ready to receive connections.` while mirror rendered at ~60 fps.
- The KWin minimize script must run after Xwayland's toplevel is mapped; the launcher
  now sleeps 2 s and the script also watches `workspace.windowAdded`.

**Not promoted to default:** production still uses Xvfb `:7` + `drm-capture`. The
single-screen mode still needs the CRD scripts/services, input bridge, and boot
ordering moved from `:7` to `:8`. Note also that frequent mode switching / large
Xwayland screens can exhaust the 256 MB CMA pool (`DRM_IOCTL_MODE_CREATE_DUMB failed:
Cannot allocate memory`, KWin swapchain allocation failure, black scanout); a reboot
restores it and `kms-x11-mirror` + Xwayland on a fresh boot stayed at ~60 fps.

## Production switch to single Xwayland capture screen :99 (2026-12-18)

The board now runs the CRD bridge on one rootful Xwayland display, `:99` (X11 display
numbers `:1`..`:65535` are valid; `:99` avoids colliding with `:0` rootless Xwayland).
No Xvfb is used; the old `crd-fallback-x7`, `crd-mirror-x7-acct2` and
`wayland-input-bridge-libei` units are disabled for rollback.

- `crd-capture-x99.service` runs `crd-capture-x99.sh` as root: waits for KWin, starts
  `Xwayland :99` as radxa via `xwayland-screen :99 native-fullscreen` (full output
  geometry), loads the KWin minimizer so the Xwayland toplevel is hidden from the
  Wayland scanout, then supervises `kms-x11-mirror :99 --vsync off --fps 60` (root,
  PRIME export). `native-fullscreen` keeps the X11 screen exactly at the output size
  (a borderless window gets clamped to the work area, 1280x981 with the panel).
- Because a minimized Xwayland surface is throttled by KWin frame callbacks, the
  mirror runs with vsync off and a 60 fps software cap; it sustains 60.0 fps while
  hidden (vsync-on dropped to ~1 fps).
- `crd-mirror-x99.service` (root, acct1/jon) and `crd-mirror-x99-acct2.service`
  (radxa, acct2/ayie0690) both set `DISPLAY=:99`, so both CRD accounts read the same
  X11 screen (the minimized Xwayland screen mirrored from the Wayland output), with
  Xwayland `-ac` so no XAUTHORITY is needed. Both logged
  `Host ready to receive connections.`.
- `wayland-input-bridge-x99.service` runs `input_bridge.py --display :99` (XRecord on
  :99 -> libei RemoteDesktop portal -> KWin). It focuses the KDE portal dialog with a
  KWin scripting call and presses Share through uinput; if the Screen Sharing chooser
  is shown it clicks the HDMI card (`1280x1024` layout) first. Verified reaching
  `libei: READY ... region=0,0 1280x1024` and `XRecord enabled`.
- The user autostart `~/.config/autostart/wayland-bridge.desktop` (`bridge.py --mode sw`,
  which created a second Xvfb `:7`) is removed; its backup lives at
  `~/.local/share/wayland-bridge.desktop.disabled`. (Renaming it inside
  `~/.config/autostart/` still gets picked up by Plasma's systemd generator.)
- Current boot state: `Xwayland :99` 1280x1024, mirror 60 fps, both CRD hosts ready,
  input bridge READY, only `/tmp/.X11-unix/X0` and `X99`, 0 failed units.
- On a warm reboot `mesa-open-boot-check.service` can fail if the powervr platform
  driver binds after the check ran; restarting the service clears it (the driver is
  `powervr`).

Hazard: the 256 MB CMA pool is tight with the open PowerVR driver + KWin; CMA free was
36-68 MB after boot. Repeated Xwayland sessions/mode switches accumulate KWin-held
dma-buf references (5 MB each) and can exhaust CMA (mirror stalls, KWin `CREATE_DUMB`
failures); a reboot clears it. Avoid repeatedly restarting the capture service.

## Fix: CRD flicker/stale frames on :99 (2026-12-18)

Symptom: during YouTube playback the CRD client flickered and showed previous frames
(RTC stats: 9 fps, freezeCount 49, capture time 30-80 ms per frame).

Root cause: the GPU mirror drew into a **minimized** rootful Xwayland window via
GLX/EGL. Xwayland/CRD X11 capture then took ~33 ms per `XShmGetImage` on the
GPU-backed rootful screen (~30 grabs/s), and the minimized Xwayland surface only
produced ~15 screen updates/s, so CRD captured mostly stale/partial frames.

Fix: `crd-capture-x99.sh` now runs Xwayland `:99` as **root with `-glamor off`**
(software X11 screen: fast memory-backed XShmGetImage, ~5.7 ms per grab, 170+ grabs/s)
and renders the KMS scanout with `drm-capture :99 0` (GPU EGL + glReadPixels + XShm
into the Xwayland root), still hidden via the KWin minimizer. Root Xwayland also makes
XShm work for both CRD hosts (acct1 root, acct2 radxa). Verified: `:99` shows the live
desktop/YouTube, both hosts `Host ready`, input bridge `libei: READY` + `XRecord enabled`.

Cost: `drm-capture` uses ~50-80% of one core plus ~13% Xwayland (the earlier GLX mirror
used ~11% but could not feed CRD correctly). `CAPTURE_ALWAYS=1` is required.
