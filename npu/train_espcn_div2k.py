#!/usr/bin/env python3
# Train ESPCN 2x super-resolution on DIV2K plus BSD100, Set5, and Sintel.
import glob, json, math, os
import numpy as np
import torch, torch.nn as nn, torch.nn.functional as F
from PIL import Image

torch.set_num_threads(int(os.environ.get("SR_THREADS", "4")))
torch.manual_seed(11)
rng = np.random.RandomState(11)
ROOT = '/mnt/sdcard/npu-data'

# load one dataset as grayscale uint8 images
def load(paths):
    return [np.asarray(Image.open(p).convert('L'), np.uint8) for p in paths]

# deterministic split keeps every source represented in validation
div = sorted(glob.glob(ROOT + '/div2k/DIV2K_valid_HR/*.png'))
bsd = sorted(glob.glob(ROOT + '/bsd100/**/*.png', recursive=True))
sin = sorted(glob.glob(ROOT + '/sintel/*.png'))
set5 = sorted(glob.glob(ROOT + '/Set5_HR/*.png'))
train_imgs = load(div[:80] + bsd[:80] + sin[:38])
val_sets = {
    'div2k': load(div[80:]),
    'bsd100': load(bsd[80:]),
    'sintel': load(sin[38:]),
    'set5': load(set5),
}
print('train images', len(train_imgs), 'val', {k: len(v) for k, v in val_sets.items()}, flush=True)

class ESPCN(nn.Module):
    def __init__(self):
        super().__init__()
        self.c1 = nn.Conv2d(1, 64, 5, padding=2)
        self.c2 = nn.Conv2d(64, 32, 3, padding=1)
        self.c3 = nn.Conv2d(32, 4, 3, padding=1)
    def forward(self, x):
        return self.c3(F.relu(self.c2(F.relu(self.c1(x)))))

# draw random 128x128 HR patches and their bicubic 64x64 inputs
def batch(n=8):
    xs, ys = [], []
    for _ in range(n):
        im = train_imgs[rng.randint(len(train_imgs))]
        y = rng.randint(im.shape[0] - 127)
        x = rng.randint(im.shape[1] - 127)
        hr_u8 = im[y:y+128, x:x+128]
        hr = hr_u8.astype(np.float32) / 255.0
        lr = np.asarray(Image.fromarray(hr_u8).resize((64, 64), Image.BICUBIC), np.float32) / 255.0
        t = torch.from_numpy(hr)[None, None]
        tgt = torch.empty(1, 4, 64, 64)
        for a in range(2):
            for b in range(2):
                tgt[0, a*2+b] = t[0, 0, a::2, b::2]
        xs.append(torch.from_numpy(lr)[None, None])
        ys.append(tgt)
    return torch.cat(xs), torch.cat(ys)

# rebuild a 2x image from the four sub-pixel planes
def pixels(out):
    rec = np.empty((128, 128), np.float32)
    for a in range(2):
        for b in range(2):
            rec[a::2, b::2] = out[a*2+b]
    return np.clip(rec, 0, 1)

# peak signal-to-noise ratio on a centered 128x128 crop
def psnr_pair(net, im):
    y = (im.shape[0] - 128) // 2
    x = (im.shape[1] - 128) // 2
    crop_u8 = im[y:y+128, x:x+128]
    hr = crop_u8.astype(np.float32) / 255.0
    lr = np.asarray(Image.fromarray(crop_u8).resize((64, 64), Image.BICUBIC), np.float32) / 255.0
    with torch.no_grad():
        out = net(torch.from_numpy(lr)[None, None]).clamp(0, 1)[0].numpy()
    npu = pixels(out)
    bic = np.asarray(Image.fromarray(crop_u8).resize((128, 128), Image.BICUBIC), np.float32) / 255.0
    mse_n = float(np.mean((npu - hr) ** 2))
    mse_b = float(np.mean((bic - hr) ** 2))
    def db(v): return 99.0 if v <= 1e-12 else 10*math.log10(1/v)
    return db(mse_n), db(mse_b)

net = ESPCN()
CKPT = os.environ.get('SR_CKPT', '/home/radxa/npu-compute/espcn_div2k_ckpt.pt')
STEPS = int(os.environ.get('SR_STEPS', '500'))
INIT = os.environ.get('SR_INIT')
LR = float(os.environ.get('SR_LR', '5e-4'))
opt = torch.optim.Adam(net.parameters(), lr=LR)
start = 0
if os.path.exists(CKPT):
    ck = torch.load(CKPT, map_location='cpu')
    net.load_state_dict(ck['model']); opt.load_state_dict(ck['opt']); start = ck['step']
    print('resume from', start, flush=True)
elif INIT:
    net.load_state_dict(torch.load(INIT, map_location='cpu'))
    print('init from', INIT, 'lr', LR, flush=True)
for step in range(start + 1, STEPS + 1):
    x, y = batch()
    loss = F.mse_loss(net(x), y)
    opt.zero_grad(); loss.backward(); opt.step()
    if step % 200 == 0:
        torch.save({'model': net.state_dict(), 'opt': opt.state_dict(), 'step': step}, CKPT)
        print('step', step, 'loss', float(loss), flush=True)

# report PSNR against bicubic on every validation source
net.eval()
torch.save(net.state_dict(), '/home/radxa/npu-compute/espcn_div2k.pt')
metrics = {}
all_n, all_b = [], []
for name, imgs in val_sets.items():
    vals = [psnr_pair(net, im) for im in imgs]
    n = sum(v[0] for v in vals) / len(vals)
    b = sum(v[1] for v in vals) / len(vals)
    metrics[name] = {'npu_psnr': round(n, 3), 'bicubic_psnr': round(b, 3), 'images': len(vals)}
    all_n.append(n); all_b.append(b)
    print(name, metrics[name], flush=True)
metrics['overall'] = {'npu_psnr': round(sum(all_n)/len(all_n), 3),
                      'bicubic_psnr': round(sum(all_b)/len(all_b), 3)}

torch.save(net.state_dict(), '/home/radxa/npu-compute/espcn_div2k.pt')
torch.onnx.export(net, torch.randn(1, 1, 64, 64), '/home/radxa/npu-compute/espcn_div2k.onnx',
                  input_names=['input'], output_names=['Y'], opset_version=12)

# calibration uses twelve real low-resolution patches from validation images
cal = []
for name, imgs in val_sets.items():
    for im in imgs[:3]:
        y = (im.shape[0] - 128) // 2; x = (im.shape[1] - 128) // 2
        lr = np.asarray(Image.fromarray(im[y:y+128, x:x+128]).resize((64, 64), Image.BICUBIC), np.float32) / 255.0
        cal.append(lr[None])
np.save('/home/radxa/npu-compute/espcn_div2k_calib.npy', np.stack(cal[:12]).astype(np.float32))
json.dump(metrics, open('/home/radxa/npu-compute/espcn_div2k_metrics.json', 'w'), indent=1)
print(json.dumps(metrics), flush=True)
print('done', flush=True)
