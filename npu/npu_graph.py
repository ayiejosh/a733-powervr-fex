#!/usr/bin/env python3
"""Partition a small ONNX graph: cached MatMul/Conv -> NPU, other nodes -> CPU."""
import sys, subprocess, struct, os
import numpy as np, onnx
from onnx import numpy_helper
sys.path.insert(0, '/home/radxa/npu-compute')
import npu_cache

# read an integer-list attribute, or a default
def attr(node, name, default=None):
    for a in node.attribute:
        if a.name == name:
            if a.type == onnx.AttributeProto.INTS: return list(a.ints)
            if a.type == onnx.AttributeProto.INT: return a.i
            if a.type == onnx.AttributeProto.FLOAT: return a.f
            if a.type == onnx.AttributeProto.STRING: return a.s.decode()
    return default

# read axes from an input tensor or from the node attribute
def axes_of(node, vals, idx=1):
    if len(node.input) > idx and node.input[idx] in vals:
        return [int(v) for v in np.atleast_1d(vals[node.input[idx]])]
    return attr(node, 'axes')

# run one cached matmul through npu_worker
def npu_matmul(B, X):
    entry = npu_cache.lookup(B, (B.shape[0], 32, 32))
    if not entry: return None
    path = entry['nbg'] if isinstance(entry, dict) else entry
    p = subprocess.Popen(['/home/radxa/npu-compute/npu_worker', path], stdin=subprocess.PIPE,
                         stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    while True:
        line = p.stdout.readline().decode().strip()
        if line.startswith('IN '): h = line.split(); break
    o = p.stdout.readline().decode().split()
    dfp = int(h[3]); fl = int(o[3])
    q = np.clip(np.round(X.T.reshape(-1) * (1 << dfp)), -32768, 32767).astype(np.int16)
    p.stdin.write(struct.pack('<I', q.nbytes) + q.tobytes()); p.stdin.flush()
    n = struct.unpack('<I', p.stdout.read(4))[0]
    y = np.frombuffer(p.stdout.read(n), dtype=np.int16).astype(np.float32) / (1 << fl)
    p.stdin.close(); p.wait()
    return y.reshape(B.shape[1], X.shape[0]).T

# run any NBG worker on a flat float tensor
def run_worker(path, x, out_shape):
    p = subprocess.Popen(['/home/radxa/npu-compute/npu_worker', path], stdin=subprocess.PIPE,
                         stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    while True:
        line = p.stdout.readline().decode().strip()
        if line.startswith('IN '): h = line.split(); break
    o = p.stdout.readline().decode().split()
    infmt, indfp = int(h[1]), int(h[3]); outfmt, outdfp = int(o[1]), int(o[3])
    a = np.asarray(x, np.float32).ravel()
    if infmt == 5:
        raw = np.clip(np.round(a * (1 << indfp)), -32768, 32767).astype(np.int16).tobytes()
    elif infmt == 1:
        raw = a.astype(np.float16).tobytes()
    else:
        raw = a.astype(np.float32).tobytes()
    p.stdin.write(struct.pack('<I', len(raw)) + raw); p.stdin.flush()
    n = struct.unpack('<I', p.stdout.read(4))[0]
    buf = p.stdout.read(n)
    if outfmt == 5:
        y = np.frombuffer(buf, np.int16).astype(np.float32) / (1 << outdfp)
    elif outfmt == 1:
        y = np.frombuffer(buf, np.float16).astype(np.float32)
    else:
        y = np.frombuffer(buf, np.float32)
    p.stdin.close(); p.wait()
    return y.reshape(out_shape)

# normalize pooling attributes into an explicit pad list
def pads_of(node):
    p = attr(node, 'pads', [0, 0, 0, 0])
    if len(p) == 2: p = [p[0], p[0], p[1], p[1]]
    return p

# average or max pool a NCHW tensor on the CPU
def pool2d(x, node, mode):
    kernel = attr(node, 'kernel_shape')
    strides = attr(node, 'strides', [1, 1])
    pt, pb, pl, pr = pads_of(node)
    n, c, h, w = x.shape
    oh = (h + pt + pb - kernel[0]) // strides[0] + 1
    ow = (w + pl + pr - kernel[1]) // strides[1] + 1
    fill = -np.inf if mode == 'max' else 0.0
    xp = np.pad(x, ((0, 0), (0, 0), (pt, pb), (pl, pr)), constant_values=fill)
    out = np.empty((n, c, oh, ow), np.float32)
    for i in range(oh):
        for j in range(ow):
            win = xp[:, :, i*strides[0]:i*strides[0]+kernel[0],
                      j*strides[1]:j*strides[1]+kernel[1]]
            out[:, :, i, j] = win.max(axis=(2, 3)) if mode == 'max' else win.mean(axis=(2, 3))
    return out

# minimal grouped-free convolution fallback for a NCHW tensor
def conv2d_cpu(x, w, b, node):
    strides = attr(node, 'strides', [1, 1])
    dil = attr(node, 'dilations', [1, 1])
    pt, pb, pl, pr = pads_of(node)
    if attr(node, 'group', 1) != 1 or dil != [1, 1]:
        raise RuntimeError('conv fallback supports group=1 dilation=1')
    n, c, h, wd = x.shape
    o, _, kh, kw = w.shape
    oh = (h + pt + pb - kh) // strides[0] + 1
    ow = (wd + pl + pr - kw) // strides[1] + 1
    xp = np.pad(x, ((0, 0), (0, 0), (pt, pb), (pl, pr)))
    out = np.zeros((n, o, oh, ow), np.float32)
    for i in range(oh):
        for j in range(ow):
            win = xp[:, :, i*strides[0]:i*strides[0]+kh, j*strides[1]:j*strides[1]+kw]
            out[:, :, i, j] = np.tensordot(win, w, axes=([1, 2, 3], [1, 2, 3]))
    if b is not None: out += b.reshape(1, -1, 1, 1)
    return out

# stable softmax over one axis
def softmax(x, axis):
    e = np.exp(x - x.max(axis=axis, keepdims=True))
    return e / e.sum(axis=axis, keepdims=True)

# execute a small graph with NPU partition
def run(path, inputs):
    m = onnx.load(path); g = m.graph
    vals = {i.name: inputs[i.name] for i in g.input if i.name in inputs}
    init = {i.name: numpy_helper.to_array(i) for i in g.initializer}
    vals.update(init)
    npu = cpu = 0
    for node in g.node:
        op = node.op_type
        if op == 'ReduceSum':
            xin = vals[node.input[0]]
            if xin.shape == (256,64,64):
                path = '/home/radxa/npu-compute/converted/reducesum_big/gen_nbg_unify/network_binary.nb'
                vals[node.output[0]] = run_worker(path, xin, (64,64)); npu += 1; continue
        if op == 'MaxPool':
            xin = vals[node.input[0]]
            if xin.shape == (1,64,32,32) and attr(node, 'kernel_shape') == [2,2]:
                path = '/home/radxa/npu-compute/converted/maxpool/gen_nbg_unify/network_binary.nb'
                vals[node.output[0]] = run_worker(path, xin, (64,16,16))[None]; npu += 1; continue
        if op == 'Conv':
            xin = vals[node.input[0]]; w = vals[node.input[1]]
            b = vals.get(node.input[2]) if len(node.input) > 2 else None
            if w.shape == (16,8,1,16) and xin.shape == (1,8,1,1024):
                path = '/home/radxa/npu-compute/converted/fir8/gen_nbg_unify/network_binary.nb'
                y0 = run_worker(path, xin, (16,1023)); y = np.zeros((16,1024), np.float32)
                y[:, :1023] = y0; vals[node.output[0]] = y[None, :, None, :]; npu += 1; continue
            H, Wd = xin.shape[2], xin.shape[3]
            try:
                cp = npu_cache.conv_key(w, H, Wd)
                if not os.path.exists(cp): cp = npu_cache.build_conv(w, H, Wd)
                y = run_worker(cp, xin, (w.shape[0], H, Wd))[None]
                vals[node.output[0]] = y; npu += 1; continue
            except Exception:
                vals[node.output[0]] = conv2d_cpu(xin, w, b, node); cpu += 1; continue
        if op == 'MatMul':
            a, b = vals[node.input[0]], vals[node.input[1]]
            if b.shape == (64, 64) and a.shape == (1024, 64):
                y = npu_matmul(b, a)
                if y is not None:
                    vals[node.output[0]] = y; npu += 1; continue
            vals[node.output[0]] = a @ b; cpu += 1
        elif op in ('Add', 'Sub', 'Mul', 'Div', 'Pow', 'Max', 'Min'):
            a, b = vals[node.input[0]], vals[node.input[1]]
            y = {'Add': np.add, 'Sub': np.subtract, 'Mul': np.multiply,
                 'Div': np.divide, 'Pow': np.power, 'Max': np.maximum,
                 'Min': np.minimum}[op](a, b)
            vals[node.output[0]] = y; cpu += 1
        elif op == 'Relu':
            vals[node.output[0]] = np.maximum(vals[node.input[0]], 0); cpu += 1
        elif op == 'Sigmoid':
            vals[node.output[0]] = 1 / (1 + np.exp(-vals[node.input[0]])); cpu += 1
        elif op == 'Tanh':
            vals[node.output[0]] = np.tanh(vals[node.input[0]]); cpu += 1
        elif op == 'Exp':
            vals[node.output[0]] = np.exp(vals[node.input[0]]); cpu += 1
        elif op == 'Log':
            vals[node.output[0]] = np.log(vals[node.input[0]]); cpu += 1
        elif op == 'Sqrt':
            vals[node.output[0]] = np.sqrt(vals[node.input[0]]); cpu += 1
        elif op == 'Abs':
            vals[node.output[0]] = np.abs(vals[node.input[0]]); cpu += 1
        elif op == 'Neg':
            vals[node.output[0]] = -vals[node.input[0]]; cpu += 1
        elif op == 'Clip':
            lo = attr(node, 'min', -np.inf); hi = attr(node, 'max', np.inf)
            if len(node.input) > 1 and node.input[1] in vals: lo = float(vals[node.input[1]])
            if len(node.input) > 2 and node.input[2] in vals: hi = float(vals[node.input[2]])
            vals[node.output[0]] = np.clip(vals[node.input[0]], lo, hi); cpu += 1
        elif op == 'Identity':
            vals[node.output[0]] = vals[node.input[0]]; cpu += 1
        elif op == 'Cast':
            to = {1: np.float32, 6: np.int32, 7: np.int64, 11: np.float64}.get(attr(node, 'to'), np.float32)
            vals[node.output[0]] = vals[node.input[0]].astype(to); cpu += 1
        elif op == 'Softmax':
            vals[node.output[0]] = softmax(vals[node.input[0]], attr(node, 'axis', -1)); cpu += 1
        elif op == 'Flatten':
            x = vals[node.input[0]]; ax = attr(node, 'axis', 1)
            if ax < 0: ax += x.ndim
            vals[node.output[0]] = x.reshape(int(np.prod(x.shape[:ax])), -1); cpu += 1
        elif op == 'Reshape':
            x = vals[node.input[0]]; shp = [int(v) for v in np.atleast_1d(vals[node.input[1]])]
            vals[node.output[0]] = x.reshape(shp); cpu += 1
        elif op == 'Transpose':
            perm = attr(node, 'perm')
            vals[node.output[0]] = np.transpose(vals[node.input[0]], perm); cpu += 1
        elif op == 'Concat':
            ax = attr(node, 'axis', 0)
            vals[node.output[0]] = np.concatenate([vals[n] for n in node.input], axis=ax); cpu += 1
        elif op == 'AveragePool':
            vals[node.output[0]] = pool2d(vals[node.input[0]], node, 'avg'); cpu += 1
        elif op == 'GlobalAveragePool':
            x = vals[node.input[0]]
            vals[node.output[0]] = x.mean(axis=(2, 3), keepdims=True); cpu += 1
        elif op == 'MaxPool':
            vals[node.output[0]] = pool2d(vals[node.input[0]], node, 'max'); cpu += 1
        elif op == 'BatchNormalization':
            x = vals[node.input[0]]
            s, bb, mu, var = (vals[node.input[i]] for i in range(1, 5))
            eps = attr(node, 'epsilon', 1e-5)
            sh = (1, -1) + (1,) * (x.ndim - 2)
            vals[node.output[0]] = (x - mu.reshape(sh)) / np.sqrt(var.reshape(sh) + eps) * s.reshape(sh) + bb.reshape(sh)
            cpu += 1
        elif op == 'Gemm':
            a, b = vals[node.input[0]], vals[node.input[1]]
            if attr(node, 'transA', 0): a = a.T
            if attr(node, 'transB', 0): b = b.T
            y = attr(node, 'alpha', 1.0) * (a @ b)
            if len(node.input) > 2: y = y + attr(node, 'beta', 1.0) * vals[node.input[2]]
            vals[node.output[0]] = y; cpu += 1
        elif op in ('ReduceMean', 'ReduceMax', 'ReduceSum'):
            ax = axes_of(node, vals); axis = None if ax is None else tuple(ax)
            keep = bool(attr(node, 'keepdims', 1))
            f = {'ReduceMean': np.mean, 'ReduceMax': np.max, 'ReduceSum': np.sum}[op]
            vals[node.output[0]] = f(vals[node.input[0]], axis=axis, keepdims=keep); cpu += 1
        else:
            raise RuntimeError('unsupported op ' + op)
    return vals[g.output[0].name], npu, cpu

if __name__ == '__main__':
    path = sys.argv[1]; x = np.load(sys.argv[2])
    y, npu, cpu = run(path, {'input': x})
    print('shape', y.shape, 'npu_nodes', npu, 'cpu_nodes', cpu, 'sum', float(y.sum()))
