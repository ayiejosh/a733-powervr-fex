# v0.1.2

This release makes the open PowerVR stack the default desktop and adds working HDR, hardware video, NPU and HDMI-CEC support.

## Highlights

- **Open stack by default.** Plasma Wayland boots on the open PowerVR driver; the vendor stack is an automatic fallback.
- **HDR/WCG.** Opt-in HDR at 1024×768 (~60 fps); SDR remains 1280×1024 (~59 fps).
- **Hardware video.** H.264/HEVC/VP8/MPEG-2/MJPEG decode, H.264/HEVC encode, and hardware transcode through the VPU.
- **NPU.** ResNet50 and YOLOv5 inference through `npu-runtime`, including a `npu-classify` command.
- **HDMI-CEC.** The board identifies as a playback device and TV remote keys reach the desktop.
- **zram recompression.** lz4 + zstd, measured at 25.5 MB → 18.2 MB on a test set.
- **Media fix.** mpv starts again after correcting the Vulkan loader.
- **GPU.** Transform-feedback support and native PVR Gallium driver improvements.

## Known issues

- HDR at 1280×1024 is slow (~37–39 fps).
- The GPU can wedge after compositor restarts; a cold boot is required.
- No camera/ISP or hardware AV1/VP9 support; the NPU is inference-only.
