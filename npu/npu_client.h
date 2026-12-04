#ifndef NPU_CLIENT_H
#define NPU_CLIENT_H
typedef struct {
    int fd;
    void *map;
    unsigned int in_bytes, out_bytes, map_len;
} npu_shm_buf;
int npu_open(const char *sock_path);
int npu_run(int fd, unsigned char op, const float *in, unsigned int in_bytes, float *out, unsigned int out_bytes);
int npu_shm_alloc(npu_shm_buf *b, unsigned int in_bytes, unsigned int out_bytes);
void npu_shm_free(npu_shm_buf *b);
int npu_run_shm(int fd, unsigned char op, npu_shm_buf *b);
#endif
