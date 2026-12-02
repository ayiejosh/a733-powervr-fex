# v0.1.2 — open stack as the daily desktop, plus vendor feature unlocks

**Base:** v0.1.1 (`0eb8099`, the trixie line with the A733 hardware map and the native
PVR Gallium series carried as patches)
**Target:** `trixie` @ `de82a6f` (squash merges of PR #12 and PR #13)
**Date:** 2026-12-03

This release turns the open PowerVR stack from "works when selected by hand" into the
default daily desktop, and unlocks the vendor hardware blocks that the open kernel
already exposes. Everything below was built and measured on a Radxa Cubie A7A
(A733, BXM-4-64).

## Highlights vs v0.1.1

### Open stack is the default desktop

- The board boots into Plasma Wayland on the open `powervr` kernel driver, open
  firmware, and this repo's Mesa; the vendor stack remains an automatic fallback.
- Boot guard, boot counter and wedge guard: a failed open-stack boot falls back to the
  vendor stack through a reboot, and a wedged driver is not unloaded while running.
- A rebuilt `powervr.ko` is loaded per kernel; the fallback catches a missing module.
- The nested-Wayland launcher and evidence are included.
- `open-boot-select.sh` switches the default back to the vendor stack in one command.

### Open GPU and display

- Mesa open-driver series 0270-0399: `VK_EXT_transform_feedback` port and the native
  PVR Gallium GLES driver, plus desktop GL through zink.
- PR #12 measurements at 1280x960: Chromium WebGL 44–46 fps (vendor: none), Firefox
  WebGL correct (vendor: wrong picture), glmark2 495–526 (vendor: 297).
- HDR/WCG output on the open stack through a small KWin patch that consumes the sunxi
  `dynamicrange` and `pixelformat` properties (`dynamicrange=2`, RGB888_10BITS).
- SDR stays at 1280x1024, ~59 fps.
- HDR is opt-in: `open-stack-hdr on` selects 1024x768 HDR/WCG (~58–60 fps);
  `off` restores 1280x1024 SDR.
- HDR at 1280x1024 is ~37–39 fps and remains a known limitation (Mesa/driver HDR
  color path, not a failed KWin color pipeline).

### VPU (Cedar) unlocked

- `/dev/cedar_dev`, `/dev/cedar_dev_ve2`, `sunxi_ve` are used through OpenMAX.
- Hardware decode: H.264 (~187 fps on 150 frames), HEVC (with one non-fatal FBM
  warning), MPEG-2 (via `mpegvideoparse`), VP8 (via `matroskademux`), MJPEG
  (via `jpegparse`).
- Hardware encode: H.264 (~117 fps for 150x720p), HEVC.
- Full hardware transcode: `omxh264dec ! omxh264videoenc`, 150 frames in ~1.75 s
  (~86 fps) with valid output.
- RTP stream path: `omxh264videoenc ! h264parse ! rtph264pay` returns success.
- GStreamer `playbin` automatically selects `omxh264dec`; helpers installed:
  `vpu-play` and `vpu-transcode`.
- AV1 and VP9 are not available in hardware on this stack (no OMX elements and no
  libcedarc support); software `aom` remains the fallback.

### NPU (VIP9000) unlocked

- Radxa `npu-runtime 2.0.3` installed: `vpm_run`, `libVIPhal`, `libNBGlinker`.
- Models from the AI SDK run on `/dev/vipcore`:
  - small operator network: ~2.77 ms/inference;
  - resnet50 (224x224, NCHW): ~7.6 ms/inference;
  - yolov5s (640x640): ~25.8 ms/inference.
- `npu-infer model.nb input.dat` wraps `vpm_run`.
- `npu-classify image.jpg` runs resnet50, converts RGB to NCHW, and maps top-5
  ImageNet labels. Verified on the SDK dog image: collie, Shetland sheepdog,
  Afghan hound, borzoi, Pomeranian.
- The NPU accepts FP16/BFP16 and INT4 tensor formats; it does not expose FP8/FP4
  and does not run general CPU/GPU/FEX work.

### HDMI-CEC unlocked

- `/dev/cec0` claims the playback logical address with OSD name "Cubie A7A" from the
  HDMI EDID; `cec-playback.service` restores the claim at boot.
- The kernel registers `sunxi_cec` as a keyboard input (`kbd` handler), so TV remote
  keys already reach the desktop; no libcec/uinput bridge is required.
- CEC inspection/control uses `cec-ctl` from `v4l-utils`.

### zram recompression unlocked

- Built an out-of-tree `zram.ko` from Linux 6.6.98 with
  `CONFIG_ZRAM_MULTI_COMP`, `CONFIG_ZRAM_WRITEBACK` and
  `CONFIG_ZRAM_TRACK_ENTRY_ACTIME`.
- zram0 now uses **lz4 primary + zstd secondary**; `recompress` and
  `recomp_algorithm` are available and the 10-minute recompression service runs.
- Verified: 64 MB text compressed from 25,508,350 bytes (lz4) to 18,187,381 bytes
  (zstd) after recompression (~29% smaller).
- Module installed under `/lib/modules/$(uname -r)/updates/zram.ko`; stock module
  backed up in `/home/radxa/zram-backups`. Build helper in
  `system/zram-multicomp/build.sh`.

### Media and app fixes

- mpv could not start (`undefined symbol: vkCreateWaylandSurfaceKHR`) because
  `/usr/local/lib/libvulkan.so.1` was a vendor loader without Wayland entrypoints.
  The file is backed up and the system loader is used; mpv v0.40 starts, zink GL
  remains ~59.8 fps. mpv still cannot use the VPU (no Vulkan video decode queue),
  so GStreamer/OMX stays the VPU path.
- The X11 bridge remains Xwayland; `ximagesrc` capture of the Wayland root is not a
  viable streaming path (empty output).

## Verified numbers

| Test | Result |
|---|---|
| SDR 1280x1024, glxgears | 59.4 fps |
| SDR 1280x1024, glmark2 | 500 |
| HDR 1024x768, glxgears | 58.2–60.1 fps |
| HDR 1280x1024, glxgears | 37.3 fps |
| HDR 1280x1024, glmark2 | 231 |
| VPU H.264 decode | 150 frames in 0.805 s |
| VPU H.264→H.264 transcode | 150 frames in 1.749 s |
| NPU small net | 2.77 ms |
| NPU resnet50 | 7.6 ms |
| NPU yolov5s | 25.8 ms |
| zram lz4→zstd recompression | 25.5 MB → 18.2 MB |

## Known limitations

- HDR at 1280x1024 runs at 37–39 fps; only 1024x768 holds ~60 fps.
- The open `drm/imagination` recovery wedge after compositor restarts still requires
  a cold power cycle. The kernel source for the open driver is not published; the
  closed `img-bxm` DKMS is not compatible with the open userspace, so no fix is
  included.
- Camera/ISP is not usable: VIN modules are shipped, but no camera/sensor
  device-tree node and no `/dev/video*` device exists.
- No hardware AV1/VP9 decode; no VPU integration in Chromium/mpv/CRD; playback
  through GStreamer/OMX only.
- NPU provides inference only; detection post-processing and app integration beyond
  `npu-classify` are not included.
- zram is configured for kernel `6.6.98-7-aw2511`; a kernel update requires rebuilding
  `zram.ko` (helper included) and the `powervr.ko`.
- HDR mode switching is via `open-stack-hdr`; HDR remains opt-in.

## Upgrade / verification

```sh
# HDR (1024x768) and back to SDR (1280x1024)
open-stack-hdr on
open-stack-hdr off

# VPU playback / transcode
vpu-play file.h264
vpu-transcode in.h264 out.h264

# NPU classification
npu-classify image.jpg

# zram state
cat /sys/block/zram0/comp_algorithm
cat /sys/block/zram0/recomp_algorithm
systemctl status zram-recompress.service

# CEC
cec-ctl -d /dev/cec0 -L

# Cold-boot SDR/HDR pair (no compositor restart)
sudo hdr-cold-test
```

The 0.1.2 tag points at `de82a6f` plus this note; compare against `v0.1.1`.
