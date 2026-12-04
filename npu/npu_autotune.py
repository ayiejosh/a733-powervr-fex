#!/usr/bin/env python3
# Measure CPU vs NPU for each matmul kernel and write a threshold table.
import json, socket, struct, time
import numpy as np

SOCK = '/run/npu-broker.sock'
SHAPES = [
    ((32, 64, 64), 8), ((64, 32, 32), 0), ((128, 45, 45), 7),
    ((256, 64, 64), 6), ((512, 32, 32), 9),
]

# read exactly n bytes from a socket
def recvn(s, n):
    b = b''
    while len(b) < n:
        x = s.recv(n - len(b))
        if not x: raise RuntimeError('eof')
        b += x
    return b

# run one op over the binary broker
def npu_run(op, x):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.settimeout(60)
    s.connect(SOCK)
    raw = np.ascontiguousarray(x, np.float32).tobytes()
    s.sendall(bytes([op]) + struct.pack('<I', len(raw)) + raw)
    st, be, n = struct.unpack('<BBI', recvn(s, 6))
    out = recvn(s, n); s.close()
    if st: raise RuntimeError(out.decode())
    return np.frombuffer(out, np.float32)

# median wall time of repeat calls
def bench(fn, reps=5):
    fn(); fn()
    ts = []
    for _ in range(reps):
        t = time.perf_counter(); fn(); ts.append(time.perf_counter() - t)
    return sorted(ts)[len(ts) // 2] * 1e3

def main():
    rows = []
    for shape, op in SHAPES:
        B = np.load('/home/radxa/npu-compute/matmul%d_B.npy' % shape[0])
        x = np.random.RandomState(3).uniform(-.5, .5, shape).astype(np.float32)
        mac = x.size * B.shape[1]
        cpu = bench(lambda: np.einsum('kn,kij->nij', B, x))
        try:
            npu = bench(lambda: npu_run(op, x))
            check = np.einsum('kn,kij->nij', B, x)
            got = npu_run(op, x).reshape(shape)
            corr = float(np.corrcoef(got.ravel(), check.ravel())[0, 1])
        except Exception as e:
            npu, corr = float('nan'), float('nan')
            print(shape, 'NPU unavailable:', e, flush=True)
        rows.append({'shape': shape, 'op': op, 'mac': int(mac),
                     'cpu_ms': round(cpu, 3), 'npu_ms': round(npu, 3),
                     'corr': corr})
        print('%-14s mac=%9d cpu=%7.3f ms npu=%7.3f ms winner=%s corr=%.6f' % (
            str(shape), mac, cpu, npu, 'npu' if npu < cpu else 'cpu', corr), flush=True)

    # threshold sits between the largest CPU win and the smallest NPU win
    cpu_win = [r['mac'] for r in rows if r['npu_ms'] == r['npu_ms'] and r['cpu_ms'] < r['npu_ms']]
    npu_win = [r['mac'] for r in rows if r['npu_ms'] == r['npu_ms'] and r['npu_ms'] < r['cpu_ms']]
    if cpu_win and npu_win and max(cpu_win) < min(npu_win):
        lo = max(cpu_win); hi = min(npu_win); threshold = int((lo + hi) / 2)
    else:
        threshold = 15_000_000
    per_shape = {}
    for r in rows:
        if r['npu_ms'] == r['npu_ms']:
            per_shape['x'.join(map(str, r['shape']))] = 'npu' if r['npu_ms'] < r['cpu_ms'] else 'cpu'
    out = {'threshold_mac': threshold, 'per_shape': per_shape, 'points': rows}
    json.dump(out, open('/home/radxa/npu-compute/npu_thresholds.json', 'w'), indent=1)
    print('threshold_mac', threshold, 'per_shape', per_shape, '-> npu_thresholds.json')

if __name__ == '__main__':
    main()
