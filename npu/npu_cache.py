#!/usr/bin/env python3
"""Content-addressed NPU kernel cache: weight hash + shape -> NBG path."""
import hashlib, json, os, shutil, subprocess, sys
import numpy as np, onnx
from onnx import helper, TensorProto, numpy_helper

CACHE = '/mnt/sdcard/npu-cache'
os.makedirs(CACHE, exist_ok=True)
MANIFEST = os.path.join(CACHE, 'manifest.json')

# load manifest
def _load():
    if os.path.exists(MANIFEST):
        try: return json.load(open(MANIFEST))
        except Exception: return {}
    return {}

# save manifest atomically
def _save(m):
    tmp = MANIFEST + '.tmp'; json.dump(m, open(tmp, 'w'), indent=1); os.replace(tmp, MANIFEST)

# content key for a weight matrix and shape
def key(B, shape):
    h = hashlib.sha256(np.ascontiguousarray(B, np.float32).tobytes()).hexdigest()[:32]
    return f'{h}_{"x".join(map(str, shape))}'

# lookup a cached kernel
def lookup(B, shape):
    return _load().get(key(B, shape))

# register an existing NBG
def register(B, shape, nbg):
    m = _load(); k = key(B, shape)
    raw = os.path.join(CACHE, k + '.f32'); np.ascontiguousarray(B, np.float32).tofile(raw)
    m[k] = {'nbg': nbg, 'shape': list(shape), 'b': list(B.shape), 'weight': raw}
    _save(m); return nbg

# compile and cache a matmul NBG for a new weight matrix
def build(B, shape, name=None):
    B = np.ascontiguousarray(B, np.float32); K, N = B.shape; H, W = shape[1], shape[2]
    name = name or f'matmul_{key(B, shape)}'
    d = f'/tmp/npu-cache-build/{name}'; os.makedirs(d, exist_ok=True)
    w = numpy_helper.from_array(B.T.reshape(N, K, 1, 1), 'W'); b = numpy_helper.from_array(np.zeros(N, np.float32), 'B')
    g = helper.make_graph([helper.make_node('Conv', ['input','W','B'], ['Y'], kernel_shape=[1,1])], name,
        [helper.make_tensor_value_info('input', TensorProto.FLOAT, [1,K,H,W])],
        [helper.make_tensor_value_info('Y', TensorProto.FLOAT, [1,N,H,W])], [w,b])
    m = helper.make_model(g, opset_imports=[helper.make_operatorsetid('',12)]); m.ir_version = 7
    onnx.save(m, f'{d}/model.onnx')
    np.save(f'{d}/calib.npy', np.random.RandomState(0).uniform(-.5,.5,(2,K,H,W)).astype(np.float32))
    import glob
    nbg = None
    for pat in (name, name.replace('_', '')):
        for p in glob.glob(f'/home/radxa/npu-compute/converted/{pat}/**/network_binary.nb', recursive=True):
            nbg = p; break
    if not nbg:
        subprocess.run(['/home/radxa/npu-build.sh', name, f'{d}/model.onnx', f'{d}/calib.npy', str(K*H*W),
                        'asymmetric_affine', 'int16'], check=False, capture_output=True)
        for pat in (name, name.replace('_', '')):
            for p in glob.glob(f'/home/radxa/npu-compute/converted/{pat}/**/network_binary.nb', recursive=True):
                nbg = p; break
    if not nbg:
        try:
            tensor = f'{WD}/gen/input_1_0.tensor'
            np.savetxt(tensor, np.load(f'{d}/calib.npy')[0].reshape(-1), fmt='%.8f')
            subprocess.run(['/home/radxa/npu-compute/build_nbg_ide.sh', f'{WD}/gen', tensor], check=False, capture_output=True)
        except Exception:
            pass
        for pat in (name, name.replace('_', '')):
            for p in glob.glob(f'/home/radxa/npu-compute/converted/{pat}/**/network_binary.nb', recursive=True):
                nbg = p; break
    if not nbg: raise RuntimeError('no NBG produced')
    dst = os.path.join(CACHE, key(B, shape) + '.nb'); shutil.copy2(nbg, dst); register(B, shape, dst); return dst

# export a C header for the BLAS interposer
def export_header(path='/home/radxa/npu-compute/npu_cache_entries.h'):
    m = _load(); lines = ['#ifndef NPU_CACHE_ENTRIES_H', '#define NPU_CACHE_ENTRIES_H', 'typedef struct { int k,n,m; const char *nbg; const char *w; } npu_cache_entry;', 'static const npu_cache_entry NPU_CACHE[] = {']
    for k, v in m.items():
        if isinstance(v, dict) and 'b' in v: lines.append(f'  {{{v["b"][0]}, {v["b"][1]}, {v["shape"][1]*v["shape"][2]}, "{v["nbg"]}", "{v["weight"]}"}},')
    lines += ['};', '#endif']; open(path, 'w').write('\n'.join(lines)); return path

# export a simple line-based index for the C broker
def export_index(path='/mnt/sdcard/npu-cache/index.txt'):
    m = _load(); lines = []
    for k, v in m.items():
        if isinstance(v, dict) and 'b' in v:
            kk, nn = v['b']; mm = v['shape'][1] * v['shape'][2]
            nbg = v['nbg'] if os.path.isabs(v['nbg']) else os.path.abspath(v['nbg'])
            lines.append(f'{kk} {nn} {mm} {nbg}')
    open(path, 'w').write('\n'.join(lines) + '\n'); return path

# content path for a conv kernel
def conv_key(W, H, Wd):
    import hashlib
    h = hashlib.sha256(np.ascontiguousarray(W, np.float32).tobytes()).hexdigest()[:32]
    O,I,k,_ = W.shape
    return os.path.join(CACHE, f'conv_{h}_{I}x{O}x{H}x{Wd}x{k}.nb')

# compile a conv NBG if missing
def build_conv(W, H, Wd, pads=1):
    W = np.ascontiguousarray(W, np.float32); O,I,k,_ = W.shape
    dst = conv_key(W, H, Wd)
    if os.path.exists(dst): return dst
    name = f'conv_{I}x{O}x{H}x{Wd}x{k}'
    d = f'/tmp/npu-cache-build/{name}'; os.makedirs(d, exist_ok=True)
    wt = numpy_helper.from_array(W, 'W'); bt = numpy_helper.from_array(np.zeros(O, np.float32), 'b')
    g = helper.make_graph([helper.make_node('Conv', ['input','W','b'], ['Y'], kernel_shape=[k,k], pads=[pads]*4)], name,
        [helper.make_tensor_value_info('input', TensorProto.FLOAT, [1,I,H,Wd])],
        [helper.make_tensor_value_info('Y', TensorProto.FLOAT, [1,O,H,Wd])], [wt,bt])
    m = helper.make_model(g, opset_imports=[helper.make_operatorsetid('',12)]); m.ir_version = 7
    onnx.save(m, f'{d}/model.onnx')
    np.save(f'{d}/calib.npy', np.random.RandomState(0).uniform(-.5,.5,(2,I,H,Wd)).astype(np.float32))
    import glob
    for stale in glob.glob(f'/home/radxa/npu-compute/converted/{name}/**/network_binary.nb', recursive=True): os.remove(stale)
    subprocess.run(['/home/radxa/npu-build.sh', name, f'{d}/model.onnx', f'{d}/calib.npy', str(I*H*Wd),
                    'asymmetric_affine', 'int16'], check=False, capture_output=True)
    nbg = None
    for pat in (name, name.replace('_','')):
        for p in glob.glob(f'/home/radxa/npu-compute/converted/{pat}/**/network_binary.nb', recursive=True):
            nbg = p; break
    if not nbg:
        try:
            tensor = f'{WD}/gen/input_1_0.tensor'
            np.savetxt(tensor, np.load(f'{d}/calib.npy')[0].reshape(-1), fmt='%.8f')
            subprocess.run(['/home/radxa/npu-compute/build_nbg_ide.sh', f'{WD}/gen', tensor], check=False, capture_output=True)
        except Exception:
            pass
        for pat in (name, name.replace('_','')):
            for p in glob.glob(f'/home/radxa/npu-compute/converted/{pat}/**/network_binary.nb', recursive=True):
                nbg = p; break
    if not nbg: raise RuntimeError('conv NBG not produced')
    shutil.copy2(nbg, dst); return dst

if __name__ == '__main__':
    mode = sys.argv[1]
    if mode == 'register':
        B = np.load(sys.argv[2]); shape = tuple(map(int, sys.argv[3].split('x'))); print(register(B, shape, sys.argv[4]))
    elif mode == 'lookup':
        B = np.load(sys.argv[2]); shape = tuple(map(int, sys.argv[3].split('x'))); print(lookup(B, shape) or 'MISS')
    elif mode == 'build-conv':
        W=np.load(sys.argv[2]); H,Wd=map(int,sys.argv[3].split('x')); print(build_conv(W,H,Wd))
    elif mode == 'export-index':
        print(export_index())
    elif mode == 'export':
        print(export_header())
    elif mode == 'build':
        B=np.load(sys.argv[2]); shape=tuple(map(int,sys.argv[3].split('x'))); print(build(B,shape))
    else:
        m = _load(); print(len(m), 'entries'); [print(k, v) for k, v in m.items()]
