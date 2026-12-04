#!/usr/bin/env python3
# Compare the converted DIV2K ESPCN on the NPU with the trained PyTorch model.
import glob, json, os, shutil, subprocess
import numpy as np, torch
from PIL import Image
import torch.nn as nn, torch.nn.functional as F

ROOT = '/mnt/sdcard/npu-data'
WORK = '/tmp/sr_verify'
os.makedirs(WORK, exist_ok=True)
raw_dir = WORK + '/raw'; out_dir = WORK + '/npu'
for d in (raw_dir, out_dir):
    shutil.rmtree(d, ignore_errors=True); os.makedirs(d)

class ESPCN(nn.Module):
    def __init__(self):
        super().__init__()
        self.c1 = nn.Conv2d(1, 64, 5, padding=2)
        self.c2 = nn.Conv2d(64, 32, 3, padding=1)
        self.c3 = nn.Conv2d(32, 4, 3, padding=1)
    def forward(self, x):
        return self.c3(F.relu(self.c2(F.relu(self.c1(x)))))

# stack four sub-pixel planes into a 2x image
def pixels(planes):
    y = np.empty((128, 128), np.float32)
    for a in range(2):
        for b in range(2):
            y[a::2, b::2] = planes[a * 2 + b]
    return np.clip(y, 0, 1)

# peak signal-to-noise ratio between two [0,1] images
def psnr(a, b):
    return 10 * np.log10(1.0 / max(float(np.mean((a - b) ** 2)), 1e-12))

# query the model's output fixed-point position
def out_dfp(nbg):
    p = subprocess.run(['/home/radxa/npu-compute/npu_worker', nbg],
                       input=b'', capture_output=True)
    for line in p.stdout.decode(errors='replace').splitlines():
        if line.startswith('OUT '):
            return int(line.split()[3])
    raise RuntimeError('no OUT header')

def main():
    imgs = sorted(glob.glob(ROOT + '/div2k/DIV2K_valid_HR/*.png'))[80:]
    crops = []
    for im in imgs:
        a = np.asarray(Image.open(im).convert('L'), np.uint8)
        y = (a.shape[0] - 128) // 2; x = (a.shape[1] - 128) // 2
        hr = a[y:y+128, x:x+128]
        lr = np.asarray(Image.fromarray(hr).resize((64, 64), Image.BICUBIC), np.uint8)
        crops.append((hr, lr))
        lr.tofile('%s/%03d.raw' % (raw_dir, len(crops) - 1))

    nbg = '/home/radxa/npu-compute/converted/espcn_div2k/gen_nbg_unify/network_binary.nb'
    dfp = out_dfp(nbg)
    env = dict(os.environ)
    env['NPU_OUTDIR'] = out_dir
    env['LD_LIBRARY_PATH'] = '/home/radxa/ai-sdk/viplite-tina/lib/aarch64-none-linux-gnu/v2.0'
    subprocess.run(['/home/radxa/npu-compute/npu_stream', nbg] +
                   sorted(glob.glob(raw_dir + '/*.raw')), env=env,
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    net = ESPCN(); net.load_state_dict(torch.load('/home/radxa/npu-compute/espcn_div2k.pt'))
    net.eval()
    rows = []
    for i, (hr, lr) in enumerate(crops):
        q = np.fromfile('%s/f%03d.bin' % (out_dir, i), np.int16).astype(np.float32).reshape(4, 64, 64)
        npu = pixels(q / (1 << dfp))
        with torch.no_grad():
            t = net(torch.from_numpy(lr.astype(np.float32) / 255)[None, None])[0].numpy()
        ref = (hr.astype(np.float32) / 255.0)
        rows.append({'npu_psnr': psnr(npu, ref), 'torch_psnr': psnr(pixels(t), ref),
                     'corr': float(np.corrcoef(npu.ravel(), pixels(t).ravel())[0, 1]),
                     'name': os.path.basename(imgs[i])})
    res = {k: round(float(np.mean([r[k] for r in rows])), 4) for k in ('npu_psnr','torch_psnr','corr')}
    res['images'] = len(rows); res['out_dfp'] = dfp
    json.dump(res, open('/home/radxa/npu-compute/espcn_div2k_npu_metrics.json', 'w'), indent=1)
    print(json.dumps(res))
    for r in sorted(rows, key=lambda r: r['corr'])[:4]: print('LOW', r)
    print('min corr', min(r['corr'] for r in rows), 'min npu psnr', min(r['npu_psnr'] for r in rows), 'min torch psnr', min(r['torch_psnr'] for r in rows))

if __name__ == '__main__':
    main()
