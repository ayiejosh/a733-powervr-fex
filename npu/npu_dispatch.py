#!/usr/bin/env python3
"""Threshold dispatcher: CPU for small work, NPU broker for measured-winning sizes."""
import sys
sys.path.insert(0, '/home/radxa/npu-compute')
import json, os
import numpy as np
from npu_uds import Client

B = {(32,64,64): np.load('/home/radxa/npu-compute/matmul32_B.npy'),
     (64,32,32): np.load('/home/radxa/npu-compute/matmul64_B.npy'),
     (128,45,45): np.load('/home/radxa/npu-compute/matmul128_B.npy'),
     (256,64,64): np.load('/home/radxa/npu-compute/matmul256_B.npy'),
     (512,32,32): np.load('/home/radxa/npu-compute/matmul512_B.npy')}
OPID = {(32,64,64): 8, (64,32,32): 0, (128,45,45): 7,
        (256,64,64): 6, (512,32,32): 9}
NPU_MAC_THRESHOLD = 15_000_000
PER_SHAPE = {}
try:
    tbl = json.load(open('/home/radxa/npu-compute/npu_thresholds.json'))
    NPU_MAC_THRESHOLD = tbl.get('threshold_mac', NPU_MAC_THRESHOLD)
    PER_SHAPE = tbl.get('per_shape', {})
except Exception:
    pass
_client = None

# lazy broker connection
def _npu():
    global _client
    if _client is None: _client = Client()
    return _client

# CPU reference
def _cpu(op, x):
    if op == 'matmul':
        return np.einsum('kn,kij->nij', B[x.shape].astype(np.float32), x)
    if op == 'softmax':
        e = np.exp(x - x.max(0)); return e / e.sum(0)
    if op == 'maxpool':
        return x.reshape(64,16,2,16,2).max(axis=(2,4)).astype(np.float32)
    if op == 'reduce':
        return x.sum(0)
    if op == 'mips':
        return np.einsum('kn,k->n', np.load('/home/radxa/npu-compute/mips_DB.npy'), x)
    if op == 'sr':
        from PIL import Image
        return np.asarray(Image.fromarray((np.clip(x,0,1)*255).astype(np.uint8)).resize((128,128), Image.BILINEAR), np.float32)/255
    raise ValueError(op)

# choose backend from measured crossover
def choose(op, x):
    if op == 'matmul':
        mac = x.size * B[x.shape].shape[1]
        key = 'x'.join(map(str, x.shape))
        if PER_SHAPE.get(key) == 'npu' and x.shape in OPID:
            return 'npu', f'measured {key}'
        if key in PER_SHAPE:
            return 'cpu', f'measured {key}'
        if mac >= NPU_MAC_THRESHOLD and x.shape in OPID:
            return 'npu', f'mac={mac}'
        return 'cpu', f'mac={mac}'
    return 'cpu', 'no NPU speed win measured'

# run through chosen backend
def run(op, x):
    backend, why = choose(op, x)
    if backend == 'npu':
        y, _ = _npu().run(OPID[x.shape], x)
        return y, 'npu', why
    return _cpu(op, x), 'cpu', why

if __name__ == '__main__':
    for shape in [(32,64,64),(64,32,32),(128,45,45),(256,64,64),(512,32,32)]:
        x = np.random.RandomState(0).uniform(-.5,.5,shape).astype(np.float32)
        y, be, why = run('matmul', x)
        ref = np.einsum('kn,kij->nij', B[shape], x)
        print(shape, 'backend', be, why, 'corr', round(float(np.corrcoef(y.ravel(),ref.ravel())[0,1]),6))
