#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <stdint.h>
#include <linux/dma-heap.h>
#include "npu_client.h"

// connect to the UDS broker
int npu_open(const char *path) {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    struct sockaddr_un a = {0}; a.sun_family = AF_UNIX;
    strncpy(a.sun_path, path, sizeof(a.sun_path) - 1);
    if (connect(fd, (struct sockaddr *)&a, sizeof(a)) < 0) { close(fd); return -1; }
    return fd;
}

// send exact bytes
static int sendn(int fd, const void *b, size_t n) {
    const char *p = b; size_t off = 0;
    while (off < n) { ssize_t r = send(fd, p + off, n - off, 0); if (r <= 0) return -1; off += r; }
    return 0;
}

// receive exact bytes
static int recvn(int fd, void *b, size_t n) {
    char *p = b; size_t off = 0;
    while (off < n) { ssize_t r = recv(fd, p + off, n - off, 0); if (r <= 0) return -1; off += r; }
    return 0;
}

// run one op; returns backend (1 npu, 0 cpu) or -1 on error
int npu_run(int fd, unsigned char op, const float *in, unsigned int in_bytes, float *out, unsigned int out_bytes) {
    unsigned char hdr[5]; hdr[0] = op; memcpy(hdr + 1, &in_bytes, 4);
    if (sendn(fd, hdr, 5) < 0 || sendn(fd, in, in_bytes) < 0) return -1;
    unsigned char st, backend; uint32_t n;
    if (recvn(fd, &st, 1) < 0 || recvn(fd, &backend, 1) < 0 || recvn(fd, &n, 4) < 0) return -1;
    if (st != 0 || n > out_bytes) return -1;
    if (recvn(fd, out, n) < 0) return -1;
    return backend;
}

// allocate a dma-buf holding input and output regions for shared-memory calls
int npu_shm_alloc(npu_shm_buf *b, unsigned int in_bytes, unsigned int out_bytes) {
    memset(b, 0, sizeof(*b)); b->fd = -1;
    size_t need = (size_t)in_bytes + out_bytes;
    size_t len = (need + 4095) & ~(size_t)4095;
    int h = open("/dev/dma_heap/system", O_RDWR);
    if (h < 0) return -1;
    struct dma_heap_allocation_data d = {0};
    d.len = len; d.fd_flags = O_RDWR | O_CLOEXEC;
    if (ioctl(h, DMA_HEAP_IOCTL_ALLOC, &d) < 0) { close(h); return -1; }
    close(h);
    void *p = mmap(NULL, len, PROT_READ | PROT_WRITE, MAP_SHARED, d.fd, 0);
    if (p == MAP_FAILED) { close(d.fd); return -1; }
    b->fd = d.fd; b->map = p; b->in_bytes = in_bytes; b->out_bytes = out_bytes; b->map_len = len;
    return 0;
}

// release a shared-memory client buffer
void npu_shm_free(npu_shm_buf *b) {
    if (b->map && b->map != MAP_FAILED) munmap(b->map, b->map_len);
    if (b->fd >= 0) close(b->fd);
    memset(b, 0, sizeof(*b)); b->fd = -1;
}

// run one op with input and output already in the shared dma-buf
int npu_run_shm(int sock, unsigned char op, npu_shm_buf *b) {
    unsigned char hdr[5]; hdr[0] = 0xF0; memcpy(hdr + 1, &b->in_bytes, 4);
    if (sendn(sock, hdr, 5) < 0) return -1;
    char ctrl[5]; ctrl[0] = op; memcpy(ctrl + 1, &b->out_bytes, 4);
    struct iovec io = {ctrl, 5};
    char cbuf[CMSG_SPACE(sizeof(int))] = {0};
    struct msghdr msg = {0};
    msg.msg_iov = &io; msg.msg_iovlen = 1;
    msg.msg_control = cbuf; msg.msg_controllen = sizeof(cbuf);
    struct cmsghdr *cm = CMSG_FIRSTHDR(&msg);
    cm->cmsg_level = SOL_SOCKET; cm->cmsg_type = SCM_RIGHTS; cm->cmsg_len = CMSG_LEN(sizeof(int));
    memcpy(CMSG_DATA(cm), &b->fd, sizeof(int));
    if (sendmsg(sock, &msg, 0) < 0) return -1;
    unsigned char st, backend; uint32_t n;
    if (recvn(sock, &st, 1) < 0 || recvn(sock, &backend, 1) < 0 || recvn(sock, &n, 4) < 0) return -1;
    if (st != 0 || n != 0) return -1;
    return backend;
}
