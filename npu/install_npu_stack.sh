#!/bin/sh
set -e
cd /home/radxa/npu-compute
gcc -O2 -I/home/radxa/ai-sdk/viplite-tina/lib/aarch64-none-linux-gnu/v2.0/inc -o npu_worker_shm npu_worker_shm.c -L/home/radxa/ai-sdk/viplite-tina/lib/aarch64-none-linux-gnu/v2.0 -lNBGlinker -Wl,-rpath,/home/radxa/ai-sdk/viplite-tina/lib/aarch64-none-linux-gnu/v2.0
gcc -O2 -o npu_broker_shm npu_broker_shm.c
gcc -O2 -I. -o npu_shm_bench npu_shm_bench.c npu_client.c -lm
gcc -O2 -I/home/radxa/ai-sdk/viplite-tina/lib/aarch64-none-linux-gnu/v2.0/inc -o npu_stream npu_stream.c -L/home/radxa/ai-sdk/viplite-tina/lib/aarch64-none-linux-gnu/v2.0 -lNBGlinker -Wl,-rpath,/home/radxa/ai-sdk/viplite-tina/lib/aarch64-none-linux-gnu/v2.0
python3 npu_cache.py export-index
python3 npu_cache.py export >/dev/null
sudo cp npu-broker-c.service /etc/systemd/system/
sudo cp npu-broker.service /etc/systemd/system/
gcc -O2 -shared -fPIC -o libnpuclient.so npu_client.c
sudo cp libnpuclient.so /usr/local/lib/
sudo cp libnpu_blas.so /usr/local/lib/ 2>/dev/null || true
sudo cp libnpu_blas_cache.so /usr/local/lib/ 2>/dev/null || true
sudo cp npu_client.h /usr/local/include/
sudo ldconfig
sudo systemctl daemon-reload
sudo systemctl disable --now npu-uds.service 2>/dev/null || true
sudo systemctl enable --now npu-broker-c.service
sudo systemctl enable --now npu-broker.service
systemctl is-active npu-broker-c.service npu-broker.service
