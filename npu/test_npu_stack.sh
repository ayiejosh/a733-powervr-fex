#!/bin/sh
set -e
cd /home/radxa/npu-compute
echo '== health =='; curl -sf http://127.0.0.1:8077/health >/dev/null || true
systemctl is-active npu-broker-c.service
echo '== cache =='; python3 npu_cache.py lookup matmul256_B.npy 256x64x64
echo '== broker dynamic op129 =='; python3 - <<'PY'
import socket,struct,numpy as np
s=socket.socket(socket.AF_UNIX,socket.SOCK_STREAM); s.settimeout(30); s.connect('/run/npu-broker.sock')
B=np.load('matmul256_B.npy'); x=np.random.RandomState(1).uniform(-.5,.5,(4096,256)).astype(np.float32)
raw=np.ascontiguousarray(x.T).astype(np.float32).tobytes(); s.sendall(bytes([129])+struct.pack('<I',len(raw))+raw)
hdr=b''
while len(hdr)<6: hdr+=s.recv(6-len(hdr))
st,be,n=struct.unpack('<BBI',hdr); data=b''
while len(data)<n: data+=s.recv(n-len(data))
y=np.frombuffer(data,np.float32).reshape(256,4096).T
assert st==0 and np.corrcoef(y.ravel(),(x@B).ravel())[0,1]>0.999
print('op129 ok')
PY
echo '== fixtures =='; python3 make_test_graphs.py
echo '== graph matmul =='; python3 npu_graph.py testdata/graph64.onnx testdata/graph64_x.npy
echo '== graph conv =='; python3 npu_graph.py testdata/graph_conv2.onnx testdata/graph_conv2_x.npy
echo '== graph maxpool =='; python3 npu_graph.py testdata/graph_pool.onnx testdata/graph_pool_x.npy
echo '== graph fir =='; python3 npu_graph.py testdata/graph_fir.onnx testdata/graph_fir_x.npy
echo '== graph reduce =='; python3 npu_graph.py testdata/graph_reduce.onnx testdata/graph_reduce_x.npy
echo '== interposer =='; LD_PRELOAD=/home/radxa/npu-compute/libnpu_blas_cache.so NPU_PRELOAD_VERBOSE=1 /home/radxa/npu-compute/blas_small_app 2>&1 | tail -2
echo '== graph op coverage =='; python3 /home/radxa/npu-compute/npu_graph_test.py
echo '== shm transport =='; /home/radxa/npu-compute/npu_shm_bench
echo '== SR model =='; rm -rf /tmp/sr-smoke; mkdir -p /tmp/sr-smoke; python3 - <<'PY2'
from PIL import Image
import numpy as np
np.asarray(Image.open('/mnt/sdcard/npu-data/div2k/DIV2K_valid_HR/0886.png').convert('L').resize((64,64)),np.uint8).tofile('/tmp/sr-smoke/in.raw')
PY2
NPU_OUTDIR=/tmp/sr-smoke LD_LIBRARY_PATH=/home/radxa/ai-sdk/viplite-tina/lib/aarch64-none-linux-gnu/v2.0 /home/radxa/npu-compute/npu_stream /home/radxa/npu-compute/converted/espcn_div2k/gen_nbg_unify/network_binary.nb /tmp/sr-smoke/in.raw >/dev/null
test -s /tmp/sr-smoke/f000.bin
echo 'PASS'
