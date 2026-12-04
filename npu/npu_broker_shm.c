// Native NPU broker using dma-buf shared memory for tensor transport.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <signal.h>
#include <errno.h>
#include <linux/dma-heap.h>
#include <linux/dma-buf.h>

#define MAXF 1048576
#define WORKER "/home/radxa/npu-compute/npu_worker_shm"

typedef struct {
    int ctrl; int in_fd, out_fd; void *in_map, *out_map; size_t in_len, out_len;
    int in_fmt, in_dfp, out_fmt, out_dfp; uint32_t in_bytes, out_bytes;
    int in_dims, out_dims; uint32_t isz[8], osz[8]; int ok;
} Child;
typedef struct { int k, n, m; char nbg[512]; Child ch; } Ent;

static const char *PATHS[] = {
 "/home/radxa/npu-compute/converted/matmul64i16/gen_nbg_unify/network_binary.nb",
 "/home/radxa/npu-compute/converted/reducesum_big/gen_nbg_unify/network_binary.nb",
 "/home/radxa/npu-compute/converted/softmax/gen_nbg_unify/network_binary.nb",
 "/home/radxa/npu-compute/converted/maxpool/gen_nbg_unify/network_binary.nb",
 "/home/radxa/npu-compute/converted/mips/gen_nbg_unify/network_binary.nb",
 "/home/radxa/npu-compute/converted/espcn_div2k/gen_nbg_unify/network_binary.nb",
 "/home/radxa/npu-compute/converted/matmul256/gen_nbg_unify/network_binary.nb",
 "/home/radxa/npu-compute/converted/matmul128/gen_nbg_unify/network_binary.nb",
 "/home/radxa/npu-compute/converted/matmul32/gen_nbg_unify/network_binary.nb",
 "/home/radxa/npu-compute/converted/matmul512/gen_nbg_unify/network_binary.nb" };
static const int INF[] = {65536,1048576,4096,65536,64,4096,1048576,259200,131072,524288};
static const int OUTF[] = {65536,4096,4096,16384,1024,16384,1048576,259200,131072,524288};

// read exactly n bytes from a descriptor
static int readn(int fd, void *b, size_t n) { char *p = b; size_t o = 0; while (o < n) { ssize_t r = read(fd, p + o, n - o); if (r <= 0) return -1; o += r; } return 0; }
// write exactly n bytes to a descriptor
static int writen(int fd, const void *b, size_t n) { const char *p = b; size_t o = 0; while (o < n) { ssize_t r = write(fd, p + o, n - o); if (r <= 0) return -1; o += r; } return 0; }
// read one newline-terminated line
static int line(int fd, char *b, int n) { int i = 0; for (;;) { char c; if (read(fd, &c, 1) != 1) return -1; if (c == '\n') { b[i] = 0; return 0; } if (i < n - 1) b[i++] = c; } }
// send exactly n bytes over a socket
static int sendn(int fd, const void *b, size_t n) { const char *p = b; size_t o = 0; while (o < n) { ssize_t r = send(fd, p + o, n - o, 0); if (r <= 0) return -1; o += r; } return 0; }
// receive exactly n bytes over a socket
static int recvn(int fd, void *b, size_t n) { char *p = b; size_t o = 0; while (o < n) { ssize_t r = recv(fd, p + o, n - o, 0); if (r <= 0) return -1; o += r; } return 0; }

// encode a float as IEEE half
static uint16_t f2h(float f) { uint32_t x; memcpy(&x,&f,4); uint32_t s=(x>>16)&0x8000; int e=((x>>23)&0xff)-127+15; uint32_t m=x&0x7fffff; if(e<=0) return s; if(e>=31) return s|0x7c00; return s|(e<<10)|(m>>13); }
// decode IEEE half to float
static float h2f(uint16_t h) { uint32_t s=(h&0x8000)<<16,e=(h>>10)&0x1f,m=h&0x3ff,x; if(e==0)x=s; else if(e==31)x=s|0x7f800000; else x=s|((e+112)<<23)|(m<<13); float f; memcpy(&f,&x,4); return f; }

// allocate a dma-buf and map it for CPU access
static int alloc_dmabuf(size_t len, int *fd_out, void **map_out, size_t *len_out) {
    size_t rounded = (len + 4095) & ~(size_t)4095;
    int h = open("/dev/dma_heap/system", O_RDWR);
    if (h < 0) return -1;
    struct dma_heap_allocation_data d = {0};
    d.len = rounded; d.fd_flags = O_RDWR | O_CLOEXEC;
    if (ioctl(h, DMA_HEAP_IOCTL_ALLOC, &d) < 0) { close(h); return -1; }
    close(h);
    void *p = mmap(NULL, rounded, PROT_READ | PROT_WRITE, MAP_SHARED, d.fd, 0);
    if (p == MAP_FAILED) { close(d.fd); return -1; }
    *fd_out = d.fd; *map_out = p; *len_out = rounded; return 0;
}

// synchronize CPU cache with the device for a dma-buf
static void db_sync(int fd, unsigned flags) {
    struct dma_buf_sync s = {0}; s.flags = flags;
    if (ioctl(fd, DMA_BUF_IOCTL_SYNC, &s) < 0) perror("dma sync");
}

// pass dma-buf descriptors to the worker over its control socket
static int send_fds(int sock, const int *fds, int n) {
    char b = 'F'; struct iovec io = {&b, 1};
    char cbuf[CMSG_SPACE(2 * sizeof(int))] = {0};
    struct msghdr msg = {0};
    msg.msg_iov = &io; msg.msg_iovlen = 1;
    msg.msg_control = cbuf; msg.msg_controllen = CMSG_SPACE(n * sizeof(int));
    struct cmsghdr *cm = CMSG_FIRSTHDR(&msg);
    cm->cmsg_level = SOL_SOCKET; cm->cmsg_type = SCM_RIGHTS;
    cm->cmsg_len = CMSG_LEN(n * sizeof(int));
    memcpy(CMSG_DATA(cm), fds, n * sizeof(int));
    return sendmsg(sock, &msg, 0);
}

// spawn one worker and attach its dma-buf input and output
static int spawn(Child *c, const char *path) {
    int sv[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, sv) < 0) return -1;
    pid_t p = fork();
    if (p < 0) { close(sv[0]); close(sv[1]); return -1; }
    if (p == 0) {
        close(sv[0]);
        char fb[16]; snprintf(fb, sizeof(fb), "%d", sv[1]);
        execl(WORKER, "npu_worker_shm", "--shm", path, fb, NULL);
        _exit(1);
    }
    close(sv[1]); c->ctrl = sv[0];
    char b[512];
    do { if (line(c->ctrl, b, sizeof(b)) < 0) return -1; } while (strncmp(b, "IN ", 3));
    int iq; sscanf(b, "IN %d %d %d %u %d %u %u %u %u", &c->in_fmt, &iq, &c->in_dfp, &c->in_bytes, &c->in_dims, &c->isz[0], &c->isz[1], &c->isz[2], &c->isz[3]);
    do { if (line(c->ctrl, b, sizeof(b)) < 0) return -1; } while (strncmp(b, "OUT ", 4));
    int oq; sscanf(b, "OUT %d %d %d %u %d %u", &c->out_fmt, &oq, &c->out_dfp, &c->out_bytes, &c->out_dims, &c->osz[0]);
    if (alloc_dmabuf(c->in_bytes, &c->in_fd, &c->in_map, &c->in_len) < 0) return -1;
    if (alloc_dmabuf(c->out_bytes, &c->out_fd, &c->out_map, &c->out_len) < 0) return -1;
    int fds[2] = {c->in_fd, c->out_fd};
    if (send_fds(c->ctrl, fds, 2) < 0) return -1;
    do { if (line(c->ctrl, b, sizeof(b)) < 0) return -1; } while (strncmp(b, "READY", 5));
    c->ok = 1; return 0;
}

// convert float input into the worker's model bytes
static void enc(Child *c, const float *in, void *rawv) {
    unsigned char *raw = rawv;
    uint32_t n = c->in_bytes / (c->in_fmt == 0 ? 4 : 2);
    if (c->in_fmt == 5) { int16_t *q=(int16_t*)raw; for(uint32_t i=0;i<n;i++){ float v=in[i]*(float)(1<<c->in_dfp); q[i]=(int16_t)(v>32767?32767:v<-32768?-32768:v); } }
    else if (c->in_fmt == 1) { uint16_t *q=(uint16_t*)raw; for(uint32_t i=0;i<n;i++) q[i]=f2h(in[i]); }
    else memcpy(raw, in, c->in_bytes);
}
// convert model bytes into float output
static uint32_t dec(Child *c, const void *rawv, float *out) {
    const unsigned char *raw = rawv;
    uint32_t n = c->out_bytes / (c->out_fmt == 0 ? 4 : 2);
    if (c->out_fmt == 5) { const int16_t *q=(const int16_t*)raw; for(uint32_t i=0;i<n;i++) out[i]=q[i]/(float)(1<<c->out_dfp); }
    else if (c->out_fmt == 1) { const uint16_t *q=(const uint16_t*)raw; for(uint32_t i=0;i<n;i++) out[i]=h2f(q[i]); }
    else memcpy(out, raw, c->out_bytes);
    return n;
}

static Ent ENT[16]; static int NENT = 0;
// reload the kernel cache index without respawning live entries
static void load_index(void) {
    Ent fresh[16]; int n = 0;
    memset(fresh, 0, sizeof(fresh));
    FILE *ix = fopen("/mnt/sdcard/npu-cache/index.txt", "r");
    while (ix && n < 16 && fscanf(ix, "%d %d %d %511s", &fresh[n].k, &fresh[n].n, &fresh[n].m, fresh[n].nbg) == 4) n++;
    if (ix) fclose(ix);
    for (int i = 0; i < n; i++) {
        if (i < NENT && ENT[i].ch.ok && strcmp(ENT[i].nbg, fresh[i].nbg) == 0) fresh[i].ch = ENT[i].ch;
    }
    memcpy(ENT, fresh, sizeof(fresh)); NENT = n;
}
static volatile sig_atomic_t RELOAD = 0;
static void on_hup(int sig) { (void)sig; RELOAD = 1; }

// receive the real op, output capacity, and client dma-buf fd
static int recv_op_fd(int sock, unsigned char *op, uint32_t *out_bytes, int *fdp) {
    char buf[5]; struct iovec io = {buf, 5};
    char cbuf[CMSG_SPACE(sizeof(int))] = {0};
    struct msghdr msg = {0};
    msg.msg_iov = &io; msg.msg_iovlen = 1;
    msg.msg_control = cbuf; msg.msg_controllen = sizeof(cbuf);
    if (recvmsg(sock, &msg, MSG_CMSG_CLOEXEC) != 5) return -1;
    struct cmsghdr *cm = CMSG_FIRSTHDR(&msg);
    if (!cm || cm->cmsg_level != SOL_SOCKET || cm->cmsg_type != SCM_RIGHTS) return -1;
    *op = buf[0]; memcpy(out_bytes, buf + 1, 4);
    memcpy(fdp, CMSG_DATA(cm), sizeof(int)); return 0;
}

// release a client shared mapping and its descriptor
static void drop_shm(void **m, size_t *len, int *fd) {
    if (*m && *m != MAP_FAILED) munmap(*m, *len);
    if (*fd >= 0) close(*fd);
    *m = NULL; *fd = -1;
}

int main(void) {
    load_index(); signal(SIGHUP, on_hup);
    Child ch[10]; memset(ch,0,sizeof(ch));
    for (int i=0;i<10;i++) if (spawn(&ch[i], PATHS[i]) < 0) { fprintf(stderr,"spawn %d failed\n",i); return 1; }
    int s=socket(AF_UNIX,SOCK_STREAM,0); struct sockaddr_un a={0}; a.sun_family=AF_UNIX; strcpy(a.sun_path,"/run/npu-broker.sock");
    unlink(a.sun_path); if(bind(s,(struct sockaddr*)&a,sizeof(a))<0||listen(s,8)<0){perror("bind");return 1;} chmod(a.sun_path,0666);
    printf("C4 broker ready\n"); fflush(stdout);
    float *in=malloc(MAXF*4),*out=malloc(MAXF*4);
    for(;;){int cfd=accept(s,NULL,NULL);if(cfd<0){if(RELOAD){load_index();RELOAD=0;fprintf(stderr,"reloaded %d entries\n",NENT);}continue;}
      for(;;){
        if(RELOAD){load_index();RELOAD=0;fprintf(stderr,"reloaded %d entries\n",NENT);}
        unsigned char op; uint32_t len;
        if(recvn(cfd,&op,1)<0||recvn(cfd,&len,4)<0) break;
        int use_shm=0, shm_fd=-1; void *shm_map=NULL; size_t shm_len=0; uint32_t out_cap=0;
        float *src=in, *dst=out;
        if (op == 0xF0) {
            unsigned char real; uint32_t ob;
            if (recv_op_fd(cfd, &real, &ob, &shm_fd) < 0) break;
            size_t need = (size_t)len + ob; shm_len = (need + 4095) & ~(size_t)4095;
            shm_map = mmap(NULL, shm_len, PROT_READ|PROT_WRITE, MAP_SHARED, shm_fd, 0);
            if (shm_map == MAP_FAILED) { close(shm_fd); break; }
            src = (float*)shm_map; dst = (float*)((char*)shm_map + len);
            out_cap = ob; op = real; use_shm = 1;
        }
        if (op<128 && (op>9 || len!=(uint32_t)INF[op]*4)) { drop_shm(&shm_map,&shm_len,&shm_fd); break; }
        if (!use_shm && recvn(cfd,in,len)<0) break;
        if(op==4){float q[64];memcpy(q,src,256);for(int i=0;i<64;i++)for(int j=0;j<1024;j++)src[i*1024+j]=q[i];}
        Child *c;
        if (op >= 128) {
            int ei = op - 128;
            if (ei >= NENT || len != (uint32_t)ENT[ei].k * ENT[ei].m * 4) { drop_shm(&shm_map,&shm_len,&shm_fd); break; }
            c = &ENT[ei].ch;
            if (!c->ok && spawn(c, ENT[ei].nbg) < 0) { drop_shm(&shm_map,&shm_len,&shm_fd); break; }
        } else {
            c = &ch[op];
        }
        db_sync(c->in_fd, DMA_BUF_SYNC_START | DMA_BUF_SYNC_WRITE);
        enc(c, src, c->in_map);
        db_sync(c->in_fd, DMA_BUF_SYNC_END | DMA_BUF_SYNC_WRITE);
        if (writen(c->ctrl, "R", 1) < 0) { drop_shm(&shm_map,&shm_len,&shm_fd); break; }
        uint32_t n; if (readn(c->ctrl, &n, 4) < 0 || n != c->out_bytes) { drop_shm(&shm_map,&shm_len,&shm_fd); break; }
        db_sync(c->out_fd, DMA_BUF_SYNC_START | DMA_BUF_SYNC_READ);
        uint32_t cnt = dec(c, c->out_map, dst);
        db_sync(c->out_fd, DMA_BUF_SYNC_END | DMA_BUF_SYNC_READ);
        if(op==4){for(int k=0;k<1024;k++)dst[k]=dst[k*1024];cnt=1024;}
        if(op==5){float rec[16384];for(int cc=0;cc<4;cc++)for(int i=0;i<64;i++)for(int j=0;j<64;j++)rec[(i*2+cc/2)*128+j*2+cc%2]=dst[cc*4096+i*64+j];memcpy(dst,rec,sizeof(rec));cnt=16384;}
        if(cnt> (uint32_t)(op>=128 ? 1048576 : OUTF[op])) { drop_shm(&shm_map,&shm_len,&shm_fd); break; }
        if(use_shm && cnt*4 > out_cap) { drop_shm(&shm_map,&shm_len,&shm_fd); break; }
        uint32_t bytes=cnt*4;
        if(use_shm){unsigned char h[6]={0,1,0,0,0,0};if(sendn(cfd,h,6)<0){drop_shm(&shm_map,&shm_len,&shm_fd);break;}drop_shm(&shm_map,&shm_len,&shm_fd);continue;}
        unsigned char h[6]={0,1};memcpy(h+2,&bytes,4);
        if(sendn(cfd,h,6)<0||sendn(cfd,out,bytes)<0)break;
      } close(cfd);
    }
}
