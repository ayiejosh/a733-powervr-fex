#!/usr/bin/env python3
"""Persistent binary client for the native NPU broker."""
import socket, struct
import numpy as np


SOCK = '/run/npu-broker.sock'
OPS = {
    0: ('matmul', (64, 32, 32), (64, 32, 32)),
    1: ('reduce', (256, 64, 64), (64, 64)),
    2: ('softmax', (64, 8, 8), (64, 8, 8)),
    3: ('maxpool', (64, 32, 32), (64, 16, 16)),
    4: ('mips', (64,), (1024,)),
    5: ('sr', (64, 64), (128, 128)),
    6: ('matmul256', (256, 64, 64), (256, 64, 64)),
    7: ('matmul128', (128, 45, 45), (128, 45, 45)),
    8: ('matmul32', (32, 64, 64), (32, 64, 64)),
    9: ('matmul512', (512, 32, 32), (512, 32, 32)),
}

# read exactly n bytes
def recvn(c, n):
    b = b''
    while len(b) < n:
        x = c.recv(n - len(b))
        if not x: return None
        b += x
    return b

class Client:
    # persistent binary client
    def __init__(self, path=SOCK):
        self.s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); self.s.connect(path)
    def run(self, op_id, x):
        name, ishape, oshape = OPS[op_id]
        raw = np.ascontiguousarray(x, np.float32).reshape(ishape).tobytes()
        self.s.sendall(bytes([op_id]) + struct.pack('<I', len(raw)) + raw)
        st, backend, n = struct.unpack('<BBI', recvn(self.s, 6))
        payload = recvn(self.s, n)
        if st: raise RuntimeError(payload.decode())
        return np.frombuffer(payload, np.float32).reshape(oshape), backend
