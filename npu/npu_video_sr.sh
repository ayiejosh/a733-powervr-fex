#!/bin/sh
# Quality-gated video upscale: GPU/PIL bilinear by default; NPU learned SR with --npu.
set -e
IN=$1; OUT=$2; MODE=${3:-auto}
mkdir -p "$OUT/frames" "$OUT/png"
gst-launch-1.0 -q filesrc location="$IN" ! h264parse ! omxh264dec ! videoconvert ! videoscale \
  ! video/x-raw,format=GRAY8,width=64,height=64 ! multifilesink location="$OUT/frames/%03d.raw"
if [ "$(ls "$OUT"/frames/*.raw 2>/dev/null | wc -l)" -eq 0 ]; then
  echo "VPU decode failed; falling back to software decode" >&2
  ffmpeg -y -loglevel error -i "$IN" -vf "fps=6,scale=64:64" "$OUT/frames/%03d.png"
  python3 - "$OUT" <<'PY'
import sys, glob, os
from PIL import Image
out = sys.argv[1]
for p in sorted(glob.glob(os.path.join(out, 'frames', '*.png'))):
    Image.open(p).convert('L').resize((64,64)).save(p.replace('.png', '.raw'), 'raw')
PY
fi
if [ "$MODE" = npu ] || { [ "$MODE" = auto ] && [ "$(/home/radxa/npu-compute/soc_dispatch.py learned_upscale | cut -f1)" = npu ]; }; then
  mkdir -p "$OUT/sr"
  V=/home/radxa/ai-sdk/viplite-tina/lib/aarch64-none-linux-gnu/v2.0
  NPU_OUTDIR="$OUT/sr" LD_LIBRARY_PATH=$V /home/radxa/npu-compute/npu_stream \
    /home/radxa/npu-compute/converted/espcn_div2k/gen_nbg_unify/network_binary.nb "$OUT"/frames/*.raw >/dev/null
  python3 /home/radxa/npu-compute/post_sr.py "$OUT/sr" "$OUT/png" 15 1.0
else
  python3 /home/radxa/npu-compute/bilinear_upscale.py "$OUT/frames" "$OUT/png"
fi
