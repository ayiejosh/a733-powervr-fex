// Persistent VIPLite worker using dma-buf buffers instead of pipe copies.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <unistd.h>
#include <sys/socket.h>
#include <sys/uio.h>
#include <errno.h>
#include "vip_lite.h"

// read exactly n bytes from a file descriptor
static int readn(int fd, void *buf, size_t n) {
    size_t got = 0; char *p = buf;
    while (got < n) { ssize_t r = read(fd, p + got, n - got); if (r <= 0) return 0; got += r; }
    return 1;
}

// write exactly n bytes to a file descriptor
static void writen(int fd, const void *buf, size_t n) {
    const char *p = buf; size_t off = 0;
    while (off < n) { ssize_t r = write(fd, p + off, n - off); if (r <= 0) return; off += r; }
}

// receive up to max dma-buf file descriptors over a Unix socket
static int recv_fds(int sock, int *fds, int max) {
    char buf[1]; struct iovec io = {buf, 1};
    char cbuf[CMSG_SPACE(2 * sizeof(int))];
    struct msghdr msg = {0};
    msg.msg_iov = &io; msg.msg_iovlen = 1;
    msg.msg_control = cbuf; msg.msg_controllen = sizeof(cbuf);
    if (recvmsg(sock, &msg, 0) <= 0) return -1;
    struct cmsghdr *cm = CMSG_FIRSTHDR(&msg);
    if (!cm || cm->cmsg_level != SOL_SOCKET || cm->cmsg_type != SCM_RIGHTS) return -1;
    int n = (cm->cmsg_len - CMSG_LEN(0)) / sizeof(int);
    if (n > max) n = max;
    memcpy(fds, CMSG_DATA(cm), n * sizeof(int));
    return n;
}

// map a data format to bytes per element
static int fmt_bytes(int fmt) {
    switch (fmt) { case 0: return 4; case 1: return 2; case 2: return 1; case 5: return 2; case 8: return 4; default: return 1; }
}

// query one side's format and shape into a buffer-create parameter block
static void query(vip_network net, int output, vip_buffer_create_params_t *p, uint32_t *bytes) {
    memset(p, 0, sizeof(*p)); p->memory_type = VIP_BUFFER_MEMORY_TYPE_DEFAULT;
    if (output) {
        vip_query_output(net, 0, VIP_BUFFER_PROP_DATA_FORMAT, &p->data_format);
        vip_query_output(net, 0, VIP_BUFFER_PROP_NUM_OF_DIMENSION, &p->num_of_dims);
        vip_query_output(net, 0, VIP_BUFFER_PROP_SIZES_OF_DIMENSION, p->sizes);
        vip_query_output(net, 0, VIP_BUFFER_PROP_QUANT_FORMAT, &p->quant_format);
        vip_query_output(net, 0, VIP_BUFFER_PROP_FIXED_POINT_POS, &p->quant_data.dfp.fixed_point_pos);
    } else {
        vip_query_input(net, 0, VIP_BUFFER_PROP_DATA_FORMAT, &p->data_format);
        vip_query_input(net, 0, VIP_BUFFER_PROP_NUM_OF_DIMENSION, &p->num_of_dims);
        vip_query_input(net, 0, VIP_BUFFER_PROP_SIZES_OF_DIMENSION, p->sizes);
        vip_query_input(net, 0, VIP_BUFFER_PROP_QUANT_FORMAT, &p->quant_format);
        vip_query_input(net, 0, VIP_BUFFER_PROP_FIXED_POINT_POS, &p->quant_data.dfp.fixed_point_pos);
    }
    *bytes = fmt_bytes(p->data_format);
    for (int i = 0; i < p->num_of_dims; i++) *bytes *= p->sizes[i];
}

// write the IN/OUT header lines the broker parses
static void send_header(int ctrl, const char *tag, const vip_buffer_create_params_t *p, uint32_t bytes) {
    char b[512]; int n = snprintf(b, sizeof(b), "%s %d %d %d %u %d", tag,
        p->data_format, p->quant_format, p->quant_data.dfp.fixed_point_pos,
        bytes, p->num_of_dims);
    for (int i = 0; i < p->num_of_dims; i++) n += snprintf(b + n, sizeof(b) - n, " %d", p->sizes[i]);
    n += snprintf(b + n, sizeof(b) - n, "\n");
    writen(ctrl, b, n);
}

int main(int argc, char **argv) {
    int shm = (argc >= 4 && strcmp(argv[1], "--shm") == 0);
    const char *path = shm ? argv[2] : argv[1];
    int ctrl = shm ? atoi(argv[3]) : -1;
    if (vip_init() != VIP_SUCCESS) { fprintf(stderr, "vip_init failed\n"); return 1; }
    vip_network net;
    if (vip_create_network(path, 0, VIP_CREATE_NETWORK_FROM_FILE, &net) != VIP_SUCCESS) { fprintf(stderr, "create failed\n"); return 1; }

    // query both sides before any buffer exists
    vip_buffer_create_params_t pin, pout; uint32_t in_bytes, out_bytes;
    query(net, 0, &pin, &in_bytes); query(net, 1, &pout, &out_bytes);
    if (!shm) {
        printf("IN %d %d %d %u %d", pin.data_format, pin.quant_format, pin.quant_data.dfp.fixed_point_pos, in_bytes, pin.num_of_dims);
        for (int i = 0; i < pin.num_of_dims; i++) printf(" %d", pin.sizes[i]);
        printf("\nOUT %d %d %d %u %d", pout.data_format, pout.quant_format, pout.quant_data.dfp.fixed_point_pos, out_bytes, pout.num_of_dims);
        for (int i = 0; i < pout.num_of_dims; i++) printf(" %d", pout.sizes[i]);
        printf("\n"); fflush(stdout);
    } else {
        send_header(ctrl, "IN", &pin, in_bytes);
        send_header(ctrl, "OUT", &pout, out_bytes);
    }

    // shm mode imports the broker's dma-bufs and runs without CPU copies
    if (shm) {
        int fds[2];
        if (recv_fds(ctrl, fds, 2) != 2) { fprintf(stderr, "fd recv failed\n"); return 1; }
        vip_buffer in, out;
        if (vip_create_buffer_from_fd(&pin, fds[0], in_bytes, &in) != VIP_SUCCESS) { fprintf(stderr, "in from_fd failed\n"); return 1; }
        if (vip_create_buffer_from_fd(&pout, fds[1], out_bytes, &out) != VIP_SUCCESS) { fprintf(stderr, "out from_fd failed\n"); return 1; }
        vip_prepare_network(net);
        vip_set_input(net, 0, in);
        vip_set_output(net, 0, out);
        writen(ctrl, "READY\n", 6);
        for (;;) {
            char cmd;
            if (!readn(ctrl, &cmd, 1) || cmd != 'R') break;
            vip_run_network(net);
            writen(ctrl, &out_bytes, 4);
        }
        vip_destroy_buffer(in); vip_destroy_buffer(out);
        close(fds[0]); close(fds[1]);
        vip_destroy_network(net); vip_destroy();
        return 0;
    }

    // legacy path keeps the pipe protocol used by the old broker
    vip_buffer in, out;
    if (vip_create_buffer(&pin, sizeof(pin), &in) != VIP_SUCCESS) return 1;
    if (vip_create_buffer(&pout, sizeof(pout), &out) != VIP_SUCCESS) return 1;
    vip_prepare_network(net); vip_set_input(net, 0, in); vip_set_output(net, 0, out);
    unsigned char *ibuf = malloc(in_bytes), *obuf = malloc(out_bytes);
    for (;;) {
        uint32_t n = 0;
        if (!readn(0, &n, 4) || n == 0) break;
        if (n != in_bytes) break;
        if (!readn(0, ibuf, n)) break;
        memcpy(vip_map_buffer(in), ibuf, n); vip_unmap_buffer(in);
        vip_run_network(net);
        memcpy(obuf, vip_map_buffer(out), out_bytes); vip_unmap_buffer(out);
        writen(1, &out_bytes, 4); writen(1, obuf, out_bytes);
    }
    vip_destroy_buffer(in); vip_destroy_buffer(out); vip_destroy_network(net); vip_destroy();
    return 0;
}
