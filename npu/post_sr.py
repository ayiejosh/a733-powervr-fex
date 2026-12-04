#!/usr/bin/env python3
"""Convert npu_stream int16 outputs (4x64x64) to 128x128 PNGs."""
import sys, glob, os, numpy as np
from PIL import Image
indir, outdir = sys.argv[1], sys.argv[2]
fl = int(sys.argv[3]) if len(sys.argv) > 3 else 15
scale = float(sys.argv[4]) if len(sys.argv) > 4 else 1.0
os.makedirs(outdir, exist_ok=True)
for p in sorted(glob.glob(os.path.join(indir, 'f*.bin'))):
    y = np.fromfile(p, dtype=np.int16).astype(np.float32).reshape(4, 64, 64) / (1 << fl) * scale
    rec = np.empty((128, 128), np.float32)
    for r1 in range(2):
        for r2 in range(2):
            rec[r1::2, r2::2] = y[r1 * 2 + r2]
    Image.fromarray((np.clip(rec, 0, 1) * 255).astype(np.uint8)).save(os.path.join(outdir, os.path.basename(p).replace('.bin', '.png')))
print('wrote', len(glob.glob(os.path.join(outdir, '*.png'))), 'images')
