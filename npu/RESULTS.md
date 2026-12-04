# NPU measurements (2026-12-04)

Board: Radxa Cubie A7A, Debian 13 (trixie), kernel `6.6.98-7-aw2511`,
VIPLite `2.0.3.2`, Acuity Toolkit `6.30.22`. Single-board numbers are indicative;
the box was otherwise idle during each measurement.

## Shared-memory transport

`npu_shm_bench` (matmul256, 4096x256 @ 256x256, 268M MAC):

| Path | Time | Correctness |
|------|------|-------------|
| legacy socket/pipe | ~70 ms | corr 1.0 |
| dma-buf shared memory | **5.4 ms** | corr 0.999999996, max abs 7.4e-5 |

## Matmul CPU/NPU crossover

`npu_autotune.py`, median of 5 calls after 2 warmups. CPU is NumPy `einsum`;
NPU is the native broker over its socket path.

| shape (K,H,W) | MAC | CPU ms | NPU ms | choice |
|---|---:|---:|---:|---|
| 32x64x64 | 4.2M | 1.30 | 4.79 | CPU |
| 64x32x32 | 4.2M | 1.10 | 2.05 | CPU |
| 128x45x45 | 33.2M | 12.64 | 3.54 | NPU |
| 256x64x64 | 268M | 211.83 | 18.24 | NPU |
| 512x32x32 | 268M | 153.86 | 8.39 | NPU |

`npu_thresholds.json` records an 18.7M-MAC fallback plus per-shape choices. The
32x32 kernel needs NCHW-flat input; larger point-based cases use K-major.

## DIV2K ESPCN 2x

Trained on 198 images (80 DIV2K valid, 80 BSD100, 38 Sintel); validation held out
20 DIV2K, 20 BSD100, 10 Sintel, and all 5 Set5. 500 steps + 600 fine-tune steps
(lr 1e-4).

| set | model PSNR | bicubic PSNR |
|---|---:|---:|
| DIV2K | 29.987 | 29.298 |
| BSD100 | 26.949 | 26.189 |
| Sintel | 33.653 | 31.339 |
| Set5 | 33.795 | 33.596 |
| **overall** | **31.096** | **30.105** |

NPU vs PyTorch: corr `1.000000`, PSNR `29.9869` both, `out_dfp` 15. SR kernel
~3 ms per 64x64 tile, so 720p (~60 tiles) is ~0.18 s/frame — batch, not real-time.

## ONNX graph coverage

`npu_graph_test.py` passes three graphs: elementwise/pool/Gemm/Softmax,
reshape/concat/transpose/reduce, and BatchNorm/MaxPool/GlobalAveragePool.
`test_npu_stack.sh` also runs cached MatMul, Conv, MaxPool, FIR, and ReduceSum
graphs plus the interposer and SR smoke test.

## Reproduction

```sh
./test_npu_stack.sh
./npu_shm_bench
python3 npu_autotune.py
python3 npu_dispatch.py
python3 verify_espcn_div2k.py
```
