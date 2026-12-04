// Benchmark the dma-buf shared-memory client path for matmul256.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <math.h>
#include "npu_client.h"

// monotonic seconds for latency measurement
static double now(void) {
    struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}

int main(void) {
    int fd = npu_open("/run/npu-broker.sock");
    if (fd < 0) { puts("open fail"); return 1; }
    npu_shm_buf b;
    if (npu_shm_alloc(&b, 4096 * 256 * 4, 4096 * 256 * 4) < 0) { puts("shm alloc fail"); return 1; }
    float *in = b.map, *out = (float *)((char *)b.map + b.in_bytes);

    // fill the K-major input with a deterministic pseudo-random pattern
    unsigned seed = 1;
    for (int i = 0; i < 4096 * 256; i++) {
        seed = seed * 1103515245 + 12345;
        in[i] = ((seed >> 16) & 32767) / 32768.0f - 0.5f;
    }

    // warm up three calls before timing
    for (int i = 0; i < 3; i++) if (npu_run_shm(fd, 129, &b) < 0) { puts("run fail"); return 1; }
    double t = now(); int N = 10;
    for (int i = 0; i < N; i++) if (npu_run_shm(fd, 129, &b) < 0) { puts("run fail"); return 1; }
    printf("shm matmul256 %.3f ms/call\n", (now() - t) * 1e3 / N);

    // compare twenty output elements with a direct dot product
    float B[256 * 256]; FILE *f = fopen("/home/radxa/npu-compute/matmul256_B.f32", "rb");
    if (!f) { puts("no B"); return 1; }
    if (fread(B, 4, 256 * 256, f) != 256 * 256) { puts("short B"); return 1; }
    fclose(f);
    float maxe = 0;
    for (int s = 0; s < 20; s++) {
        int i = (s * 97) % 4096, j = (s * 193) % 256; float ref = 0;
        for (int k = 0; k < 256; k++) ref += in[k * 4096 + i] * B[k * 256 + j];
        float e = fabsf(out[j * 4096 + i] - ref);
        if (e > maxe) maxe = e;
    }
    printf("max error %.6g\n", maxe);
    npu_shm_free(&b);
    if (maxe > 1e-3f) { puts("FAIL"); return 1; }
    puts("PASS");
    return 0;
}
