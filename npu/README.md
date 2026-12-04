# A733 NPU (VIP9000) shared-memory stack

Source-only recipe for using the Allwinner A733's **VIP9000** NPU from Linux: a
dma-buf shared-memory transport, a small ONNX graph partitioner, a 2x super-resolution
model, and a set of fixed-shape conv/matmul kernels.

Tested on a **Radxa Cubie A7A**, Debian 13 (trixie), kernel `6.6.98-7-aw2511`,
VIPLite userspace `2.0.3.2`, Acuity Toolkit `6.30.22`. The paths below assume the
working tree is deployed at `/home/radxa/npu-compute`; adjust the scripts if not.

This is a source-only contribution: **no NBG/ONNX/`.pt`/calibration files, model
weights, rootfs, or vendor blobs are committed.** The `.gitignore` in the parent repo
and the build instructions below are the delivery model.

## Why this exists

The board's NPU can run fixed graphs quickly, but the original path moved every tensor
through pipes and Unix sockets. For a 256x256 transform that was ~70 ms end-to-end
while the kernel itself was ~1.4 ms. This recipe moves the tensor payloads through
**dma-buf** instead:

- `npu_worker_shm` imports the buffers with `vip_create_buffer_from_fd` and runs
  without pipe copies.
- `npu_broker_shm` passes two dma-bufs to each worker with `SCM_RIGHTS` and uses
  `DMA_BUF_IOCTL_SYNC` for cache coherency.
- `npu_run_shm` (C) sends only a header and the client buffer fd; input and output
  share one mapping.

Measured matmul256 end-to-end: **~70 ms -> 5-6 ms**, full output correlation
`0.999999996`, max abs error `7.4e-5`.

## Files

| File | Purpose |
|------|---------|
| `npu_broker_shm.c` | Native broker: fixed ops, dynamic kernel-cache index, shared memory |
| `npu_worker_shm.c` | Persistent VIPLite worker, dma-buf mode and legacy pipe mode |
| `npu_client.c` / `.h` | C client: `npu_open`, `npu_run`, `npu_shm_alloc`, `npu_run_shm` |
| `npu_shm_bench.c` | matmul256 shared-memory regression/benchmark |
| `npu_stream.c` | 64x64 -> 128x128 SR frame runner |
| `npu_graph.py` | Small ONNX partitioner (NPU nodes + CPU fallback) |
| `npu_cache.py` | Weight/shape content cache and lazy conv/matmul compilation |
| `npu_autotune.py` / `npu_dispatch.py` | Measured CPU/NPU crossover table and dispatcher |
| `npu-build.sh` | Acuity ONNX -> NBG wrapper used by the recipes |
| `build_nbg_ide.sh` | Builds an exported `gen/` when `makefile.linux.def` is absent |
| `install_npu_stack.sh` / `test_npu_stack.sh` | Build/install and end-to-end checks |
| `npu_video_sr.sh` / `post_sr.py` | Video SR demo pipeline |
| `train_espcn_div2k.py` / `eval_espcn_div2k.py` / `verify_espcn_div2k.py` | SR training, PSNR evaluation, NPU-vs-torch verification |
| `npu-broker-c.service` | systemd unit for the broker |

## Prerequisites

- VIPLite 2.0.x userspace and kernel driver.
- The Acuity/Pegasus rootfs used by `npu-build.sh` (path inside the script).
- `gcc`, Python 3, NumPy, ONNX, Pillow; PyTorch only for training/evaluation.
- `/dev/dma_heap/system` readable by the service user.
- For SR training: DIV2K/BSD100/Set5/Sintel images; the scripts use
  `/mnt/sdcard/npu-data`.

## Build and run

```sh
# from this npu/ directory (or copy it to /home/radxa/npu-compute)
./install_npu_stack.sh
./test_npu_stack.sh
```

`install_npu_stack.sh` builds the worker, broker, C client, benchmark, and SR runner,
disables the old Python `npu-uds.service` (it binds the same socket), and starts
`npu-broker-c.service`.

The NBGs and models are intentionally not in the repo. To regenerate the SR model:

```sh
python3 train_espcn_div2k.py          # writes espcn_div2k.pt/.onnx/_calib.npy
npu-build.sh espcn_div2k espcn_div2k.onnx espcn_div2k_calib.npy 4096 \
  dynamic_fixed_point int16
# if step 5 reports "makefile.linux.def" missing:
build_nbg_ide.sh converted/espcn_div2k/gen \
  converted/espcn_div2k/gen/input_1_0.tensor
```

For the 32x32 and 512x512 matmul NBGs, run `make_matmul_onnx.py` and the same
`npu-build.sh`/`build_nbg_ide.sh` sequence; the measured table is in `RESULTS.md`.

## Usage

C, no payload copies:

```c
int fd = npu_open("/run/npu-broker.sock");
npu_shm_buf b;
npu_shm_alloc(&b, in_floats * 4, out_floats * 4);
memcpy(b.map, input, in_floats * 4);
npu_run_shm(fd, 6, &b);                 /* 6 = matmul256; op 128+n = cache entry n */
float *out = (float *)((char *)b.map + b.in_bytes);
npu_shm_free(&b);
```

Python:

```python
from npu_dispatch import run
y, backend, why = run("matmul", x)      # uses measured per-shape choice
```

SR frame (64x64 grayscale raw in, 4x64x64 int16 out):

```sh
mkdir -p /tmp/sr
NPU_OUTDIR=/tmp/sr \
  LD_LIBRARY_PATH=/home/radxa/ai-sdk/viplite-tina/lib/aarch64-none-linux-gnu/v2.0 \
  ./npu_stream converted/espcn_div2k/gen_nbg_unify/network_binary.nb frame.raw
```

## Results

Full numbers and reproduction commands are in [`RESULTS.md`](RESULTS.md). Highlights:

- Shared-memory matmul256: **5.4 ms** (was ~70 ms over sockets), `PASS`.
- 128x128: 3.5 ms vs 12.6 ms CPU; 512x512: 8.4 ms vs 154 ms CPU.
- DIV2K ESPCN 2x, held-out PSNR **31.096 dB** vs **30.105 dB** bicubic; NPU output
  matches PyTorch exactly (`corr 1.0`).
- `test_npu_stack.sh`: broker, cache, graph fixtures, interposer, shared-memory
  transport, and SR smoke test all `PASS`.

## Limits

- Fixed-shape graphs; one prepared model per worker process.
- int16 for conv/matmul; int8 is not accurate enough for the tested kernels.
- The ONNX runner is a custom partitioner, not an onnxruntime execution provider.
- Shared-memory client API is C; Python still uses the socket protocol.
- The SR model is grayscale 2x only.
- The broker socket is mode `0666`; rely on local-user trust or tighten it.
- Long Acuity conversions are slow under box64; `build_nbg_ide.sh` is the reliable
  fallback when `makefile.linux.def` is absent.

## Verification

```sh
./test_npu_stack.sh
./npu_shm_bench
python3 npu_graph_test.py
python3 npu_autotune.py
python3 npu_dispatch.py
python3 verify_espcn_div2k.py     # needs the SR NBG + PyTorch model
```
