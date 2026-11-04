# PR13 objective 2 — Firefox 1080p video at parity: out-of-scope-blocked, Xwayland mitigation landed

Status: 2026-11-05. Objective 2 is **out of PR13 scope**: the remaining native-Wayland penalty is in
kwin's Wayland dmabuf import/compose path (outside this PR's Mesa/kernel scope). The open desktop now
runs Firefox under **Xwayland** (`MOZ_ENABLE_WAYLAND=0`) as a mitigation; native-Wayland drops measured
17-21 % at 1280x960 vs 5-7 % under Xwayland.

## Acceptance vs measured baseline (installed /opt stack, 3 reps unless noted)
| config | dropped / frames | notes |
|---|---|---|
| native Wayland, 1280x960 (baseline) | 54-104 / 598 full-page; 95-142 / 598 video-only | 9-24 % |
| native Wayland, 1920x1080 scale 1.35 | 390-407 / ~600 | 65-68 % |
| vendor (context) | 0 / 598 | reference |
| **Xwayland mitigation, 1280x960 (4 reps, full page)** | **20/598 (3.3 %), 18/597 (3.0 %), 46/599 (7.7 %), 38/599 (6.3 %)** | visual-fails 0/4; WebGL 44-52 fps, CSS 8-11 fps |
Target < 1 % / < 3 % is not met for objective 2; the objective remains blocked outside scope.

## Evidence trail (why it is out of scope)
- `OBJ2-BASELINE.md`: baseline numbers, older-Mesa A/B (no Mesa-build effect), ranked hypotheses.
- `OBJ2-H1-TRACE.md`: trivial native GL/Vulkan clients hit 60 Hz; rVFC ~40 ms is main-thread callback
  pacing (vendor shows it too with 0 drops); `droppedVideoFrames` is the metric.
- `OBJ2-STAGE.md`: same driver/Firefox — **Xwayland 5.7-6.5 % vs native Wayland 16.5-21.2 %**;
  fullscreen worse than windowed (no direct scanout); 100 Hz tracing shows CPU/serialized per-frame
  work in the Firefox Wayland backend + kwin Wayland composition, no single blocking GPU wait.
- `OBJ2-DMABUF.md`: all Vulkan external-memory/drm-format-modifier/queue-family-foreign extensions
  present, zink EGL imports dmabuf(+modifiers), kwin feedback and Firefox buffers are XRGB8888
  **LINEAR**, no forced copy; cost scales with pixels (720p 8.8 % vs 1080p 17.6 %), improves with
  SHM (9.3 %) and software WebRender (11.0 %).
- `OBJ2-SYNTH.md`: synthetic zink benchmark — sampling a LINEAR dmabuf-imported EGLImage is as fast as
  a normal/tiled texture (p50 16.65-16.73 ms vs 16.66-16.67 ms, both 60 Hz; import 322 us), so the
  penalty is **not** the pvr Vulkan linear/stride sampling path.
**Fix owner:** kwin's Wayland dmabuf import/compose per-frame logic (primary) or Firefox's Wayland
buffer lifecycle (secondary); both outside PR13 Mesa/kernel scope. Owner decision pending.

## Mitigation (what landed for the open desktop)
Firefox runs under Xwayland in the open-stack session only:
- `system/open-stack/open-stack-libs.sh`: `on` writes `/etc/environment.d/90-mesa-open.conf` with
  `PVR_I_WANT_A_BROKEN_VULKAN_DRIVER=1` **and `MOZ_ENABLE_WAYLAND=0`**; `off` removes the file, so
  the vendor session is untouched and the setting cannot leak to it.
- `open-driver-perf/tools/desktop-bench/plasma-open.sh`: exports `MOZ_ENABLE_WAYLAND=0` as well, so
  held/hand-switched sessions (already-running user managers that will not re-read environment.d) get
  the same path as a real open boot.
- Verified: Firefox processes carry `MOZ_ENABLE_WAYLAND=0`, `DISPLAY=:0`; X tree shows the Firefox
  windows (`xwininfo`), `xlsclients` lists Firefox; 4 reps at 1280x960 with visual-fails=0.
**Revert:** delete the `MOZ_ENABLE_WAYLAND=0` line from `open-stack-libs.sh` (and the export in
`plasma-open.sh`) and run `sudo /usr/local/sbin/open-stack-libs.sh off && ... on` (or simply switch
stacks) — Firefox returns to native Wayland. The mitigation is env-only; no driver/Mesa/kernel change.

## Remaining work if the owner wants the objective unblocked
kwin Wayland dmabuf import/compose profiling/fix (outside PR13), or a Firefox-side buffer-lifecycle
change; objective acceptance (<1 %/<3 %) unchanged. No kwin/Firefox product code was touched here.
