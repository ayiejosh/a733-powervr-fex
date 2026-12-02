// Minimal atomic DRM writeback capture: commits a test pattern, captures it.
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <poll.h>
#include <sys/mman.h>
#include <xf86drm.h>
#include <xf86drmMode.h>

// Returns the property id for an object property name, or 0.
static uint32_t prop_id(int fd, uint32_t obj, uint32_t id, const char *name) {
  drmModeObjectProperties *ps = drmModeObjectGetProperties(fd, id, obj);
  if (!ps) return 0;
  uint32_t out = 0;
  for (uint32_t i = 0; i < ps->count_props; i++) {
    drmModePropertyPtr p = drmModeGetProperty(fd, ps->props[i]);
    if (p && strcmp(p->name, name) == 0) out = p->prop_id;
    if (p) drmModeFreeProperty(p);
    if (out) break;
  }
  drmModeFreeObjectProperties(ps);
  return out;
}

// Adds one property to the atomic request.
static int add(int fd, drmModeAtomicReq *req, uint32_t obj, uint32_t id,
               const char *name, uint64_t val) {
  uint32_t pid = prop_id(fd, obj, id, name);
  if (!pid) { fprintf(stderr, "no prop %s\n", name); return -1; }
  return drmModeAtomicAddProperty(req, id, pid, val) < 0 ? -1 : 0;
}

// Creates a dumb buffer and framebuffer, returns fb id and mapping.
static uint32_t make_fb(int fd, int w, int h, uint32_t *fb, void **map,
                        size_t *size) {
  struct drm_mode_create_dumb c = { .width = w, .height = h, .bpp = 32 };
  if (drmIoctl(fd, DRM_IOCTL_MODE_CREATE_DUMB, &c)) return 0;
  uint32_t handles[4] = { c.handle }, pitches[4] = { c.pitch }, offsets[4] = { 0 };
  if (drmModeAddFB2(fd, w, h, 0x34325241 /* AR24 */, handles, pitches,
                    offsets, fb, 0)) return 0;
  struct drm_mode_map_dumb m = { .handle = c.handle };
  if (drmIoctl(fd, DRM_IOCTL_MODE_MAP_DUMB, &m)) return 0;
  *size = c.size;
  *map = mmap(0, c.size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, m.offset);
  return *map == MAP_FAILED ? 0 : c.handle;
}

// Fills an ARGB buffer with a visible gradient.
static void fill(uint32_t *p, int w, int h) {
  for (int y = 0; y < h; y++)
    for (int x = 0; x < w; x++)
      p[y * w + x] = 0xff000000u | ((uint32_t)(x * 255 / w) << 16) |
                     ((uint32_t)(y * 255 / h) << 8) | 0x40;
}

int main(int argc, char **argv) {
  const char *out = argc > 1 ? argv[1] : "/tmp/wb.ppm";
  int fd = open("/dev/dri/card0", O_RDWR);
  if (fd < 0) { perror("open"); return 1; }
  drmSetClientCap(fd, DRM_CLIENT_CAP_ATOMIC, 1);
  drmSetClientCap(fd, DRM_CLIENT_CAP_WRITEBACK_CONNECTORS, 1);
  if (drmSetMaster(fd)) { perror("drmSetMaster"); return 2; }
  drmModeRes *res = drmModeGetResources(fd);
  if (!res) { perror("resources"); return 2; }
  drmModeConnector *hdmi = NULL, *wb = NULL;
  for (int i = 0; i < res->count_connectors; i++) {
    drmModeConnector *c = drmModeGetConnector(fd, res->connectors[i]);
    if (!c) continue;
    if (c->connector_type == 18) wb = c;
    else if (c->connector_type == 11 && c->count_modes > 0) hdmi = c;
  }
  if (!hdmi || !wb) { fprintf(stderr, "missing connectors\n"); return 3; }
  drmModeEncoder *enc = drmModeGetEncoder(fd, hdmi->encoder_id);
  uint32_t crtc = enc && enc->crtc_id ? enc->crtc_id : res->crtcs[0];
  int crtc_idx = 0;
  for (int i = 0; i < res->count_crtcs; i++) if (res->crtcs[i] == crtc) crtc_idx = i;
  uint32_t plane = 0;
  drmModePlaneRes *pr = drmModeGetPlaneResources(fd);
  for (uint32_t i = 0; pr && i < pr->count_planes && !plane; i++) {
    drmModePlane *p = drmModeGetPlane(fd, pr->planes[i]);
    if (!p) continue;
    if ((p->possible_crtcs & (1u << crtc_idx)) && p->crtc_id == crtc) plane = p->plane_id;
    if (!plane && (p->possible_crtcs & (1u << crtc_idx))) plane = p->plane_id;
    drmModeFreePlane(p);
  }
  if (pr) drmModeFreePlaneResources(pr);
  if (!plane) { fprintf(stderr, "no plane for crtc\n"); return 3; }
  drmModeModeInfo mode = hdmi->modes[0];
  for (int i = 0; i < hdmi->count_modes; i++)
    if (hdmi->modes[i].hdisplay == 1280 && hdmi->modes[i].vdisplay == 1024)
      mode = hdmi->modes[i];
  int w = mode.hdisplay, h = mode.vdisplay;
  uint32_t src_fb = 0, wb_fb = 0; void *src = NULL, *dst = NULL;
  size_t src_sz = 0, wb_sz = 0;
  if (!make_fb(fd, w, h, &src_fb, &src, &src_sz) ||
      !make_fb(fd, w, h, &wb_fb, &dst, &wb_sz)) {
    fprintf(stderr, "fb creation failed\n"); return 4;
  }
  fill(src, w, h);
  uint32_t blob = 0;
  if (drmModeCreatePropertyBlob(fd, &mode, sizeof(mode), &blob)) {
    perror("mode blob"); return 4;
  }
  int fence_fd = -1;
  drmModeAtomicReq *req = drmModeAtomicAlloc();
  add(fd, req, DRM_MODE_OBJECT_CONNECTOR, hdmi->connector_id, "CRTC_ID", crtc);
  add(fd, req, DRM_MODE_OBJECT_CRTC, crtc, "ACTIVE", 1);
  add(fd, req, DRM_MODE_OBJECT_CRTC, crtc, "MODE_ID", blob);
  add(fd, req, DRM_MODE_OBJECT_PLANE, plane, "CRTC_ID", crtc);
  add(fd, req, DRM_MODE_OBJECT_PLANE, plane, "FB_ID", src_fb);
  add(fd, req, DRM_MODE_OBJECT_PLANE, plane, "SRC_X", 0);
  add(fd, req, DRM_MODE_OBJECT_PLANE, plane, "SRC_Y", 0);
  add(fd, req, DRM_MODE_OBJECT_PLANE, plane, "SRC_W", (uint64_t)w << 16);
  add(fd, req, DRM_MODE_OBJECT_PLANE, plane, "SRC_H", (uint64_t)h << 16);
  add(fd, req, DRM_MODE_OBJECT_PLANE, plane, "CRTC_X", 0);
  add(fd, req, DRM_MODE_OBJECT_PLANE, plane, "CRTC_Y", 0);
  add(fd, req, DRM_MODE_OBJECT_PLANE, plane, "CRTC_W", w);
  add(fd, req, DRM_MODE_OBJECT_PLANE, plane, "CRTC_H", h);
  add(fd, req, DRM_MODE_OBJECT_CONNECTOR, wb->connector_id, "CRTC_ID", crtc);
  add(fd, req, DRM_MODE_OBJECT_CONNECTOR, wb->connector_id, "WRITEBACK_FB_ID", wb_fb);
  add(fd, req, DRM_MODE_OBJECT_CONNECTOR, wb->connector_id,
      "WRITEBACK_OUT_FENCE_PTR", (uint64_t)(uintptr_t)&fence_fd);
  int ret = drmModeAtomicCommit(fd, req, DRM_MODE_ATOMIC_ALLOW_MODESET, NULL);
  if (ret) { perror("commit"); return 5; }
  if (fence_fd >= 0) {
    struct pollfd p = { .fd = fence_fd, .events = POLLIN };
    poll(&p, 1, 3000);
    close(fence_fd);
  }
  usleep(150000);
  int nonzero = 0;
  for (size_t i = 0; i < (size_t)w * h; i++) if (((uint32_t *)dst)[i]) nonzero++;
  FILE *f = fopen(out, "wb");
  if (f) {
    fprintf(f, "P6\n%d %d\n255\n", w, h);
    for (size_t i = 0; i < (size_t)w * h; i++) {
      uint32_t p = ((uint32_t *)dst)[i];
      fputc((p >> 16) & 255, f); fputc((p >> 8) & 255, f); fputc(p & 255, f);
    }
    fclose(f);
  }
  printf("captured %dx%d, nonzero=%d, %s\n", w, h, nonzero, out);
  drmModeAtomicReq *off = drmModeAtomicAlloc();
  add(fd, off, DRM_MODE_OBJECT_CONNECTOR, wb->connector_id, "WRITEBACK_FB_ID", 0);
  add(fd, off, DRM_MODE_OBJECT_PLANE, plane, "FB_ID", 0);
  add(fd, off, DRM_MODE_OBJECT_PLANE, plane, "CRTC_ID", 0);
  add(fd, off, DRM_MODE_OBJECT_CRTC, crtc, "ACTIVE", 0);
  drmModeAtomicCommit(fd, off, DRM_MODE_ATOMIC_ALLOW_MODESET, NULL);
  drmModeAtomicFree(off);
  drmModeAtomicFree(req);
  drmDropMaster(fd);
  return nonzero > 0 ? 0 : 6;
}
