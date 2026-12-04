#!/usr/bin/env python3
# Recompute validation PSNR for the trained DIV2K ESPCN against a real bicubic baseline.
import glob, json, math
import numpy as np, torch
from PIL import Image
import torch.nn as nn, torch.nn.functional as F

ROOT = '/mnt/sdcard/npu-data'

class ESPCN(nn.Module):
    def __init__(self):
        super().__init__()
        self.c1 = nn.Conv2d(1, 64, 5, padding=2)
        self.c2 = nn.Conv2d(64, 32, 3, padding=1)
        self.c3 = nn.Conv2d(32, 4, 3, padding=1)
    def forward(self, x):
        return self.c3(F.relu(self.c2(F.relu(self.c1(x)))))

# stack four sub-pixel planes into a 2x image
def pixels(out):
    rec = np.empty((128, 128), np.float32)
    for a in range(2):
        for b in range(2):
            rec[a::2, b::2] = out[a * 2 + b]
    return np.clip(rec, 0, 1)

# PSNR in dB, capped for identical images
def psnr(a, b):
    mse = max(float(np.mean((a - b) ** 2)), 1e-12)
    return min(10 * math.log10(1 / mse), 99.0)

def load(paths):
    return [np.asarray(Image.open(p).convert('L'), np.uint8) for p in paths]

def main():
    net = ESPCN(); net.load_state_dict(torch.load('/home/radxa/npu-compute/espcn_div2k.pt'))
    net.eval()
    div = sorted(glob.glob(ROOT + '/div2k/DIV2K_valid_HR/*.png'))
    bsd = sorted(glob.glob(ROOT + '/bsd100/**/*.png', recursive=True))
    sin = sorted(glob.glob(ROOT + '/sintel/*.png'))
    set5 = sorted(glob.glob(ROOT + '/Set5_HR/*.png'))
    sets = {'div2k': load(div[80:]), 'bsd100': load(bsd[80:]),
            'sintel': load(sin[38:]), 'set5': load(set5)}
    metrics = {}
    for name, imgs in sets.items():
        nums, bics = [], []
        for im in imgs:
            y = (im.shape[0] - 128) // 2; x = (im.shape[1] - 128) // 2
            crop = im[y:y+128, x:x+128]
            hr = crop.astype(np.float32) / 255.0
            lr_u8 = np.asarray(Image.fromarray(crop).resize((64, 64), Image.BICUBIC), np.uint8)
            lr = lr_u8.astype(np.float32) / 255.0
            with torch.no_grad():
                out = net(torch.from_numpy(lr)[None, None]).clamp(0, 1)[0].numpy()
            bic = np.asarray(Image.fromarray(lr_u8).resize((128, 128), Image.BICUBIC), np.float32) / 255.0
            nums.append(psnr(pixels(out), hr)); bics.append(psnr(bic, hr))
        metrics[name] = {'model_psnr': round(float(np.mean(nums)), 3),
                         'bicubic_psnr': round(float(np.mean(bics)), 3),
                         'images': len(imgs)}
        print(name, metrics[name], flush=True)
    metrics['overall'] = {
        'model_psnr': round(float(np.mean([m['model_psnr'] for m in metrics.values()])), 3),
        'bicubic_psnr': round(float(np.mean([m['bicubic_psnr'] for m in metrics.values()])), 3)}
    json.dump(metrics, open('/home/radxa/npu-compute/espcn_div2k_metrics.json', 'w'), indent=1)
    print(json.dumps(metrics), flush=True)

if __name__ == '__main__':
    main()
