#!/bin/bash
# Run the GPU KMS mirror on a rootful Xwayland display (default :8).
# Extra args are passed to kms-x11-mirror (--vsync on|off, --fps N, ...).
set -euo pipefail
DISP="${1:-:8}"
shift || true
MIRROR="${MIRROR_BIN:-/usr/local/bin/kms-x11-mirror}"
export DISPLAY="$DISP"
export LD_LIBRARY_PATH="/opt/mesa-native/lib/aarch64-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export LIBGL_DRIVERS_PATH="/opt/mesa-native/lib/aarch64-linux-gnu/dri"
export VK_ICD_FILENAMES="/usr/share/vulkan/icd.d/zz-powervr-open.json"
export PVR_I_WANT_A_BROKEN_VULKAN_DRIVER=1
# PRIME handle export requires DRM permission; run this as root.
exec "$MIRROR" "$DISP" "$@"
