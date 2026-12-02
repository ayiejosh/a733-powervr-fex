// LD_PRELOAD shim that presents standard HDR connector properties to KWin.
#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <xf86drm.h>
#include <xf86drmMode.h>

#define FAKE_HDR 0x7f000001u
#define FAKE_BPC 0x7f000002u
#define FAKE_CS  0x7f000003u

static int (*real_add)(drmModeAtomicReqPtr, uint32_t, uint32_t, uint64_t);
static drmModeObjectProperties *(*real_obj_props)(int, uint32_t, uint32_t);
static void (*real_free_obj)(drmModeObjectProperties *);
static int (*real_commit)(int, drmModeAtomicReqPtr, uint32_t, void *);

typedef struct { drmModeAtomicReqPtr req; uint32_t obj; uint32_t kind; uint64_t val; } pending_t;
static pending_t pending[256];
static uint64_t fake_val[3] = {0, 8, 0};
static int npending;

// Returns nonzero when the current process is the KWin DRM compositor.
static int is_kwin(void) {
  char buf[32] = {0};
  FILE *f = fopen("/proc/self/comm", "r");
  if (!f) return 0;
  int n = fread(buf, 1, sizeof(buf) - 1, f);
  fclose(f);
  return n > 0 && strncmp(buf, "kwin_wayland", 12) == 0;
}

// Initializes the real libdrm entry points once.
static void init(void) {
  if (real_add) return;
  real_add = dlsym(RTLD_NEXT, "drmModeAtomicAddProperty");
  real_obj_props = dlsym(RTLD_NEXT, "drmModeObjectGetProperties");
  real_free_obj = dlsym(RTLD_NEXT, "drmModeFreeObjectProperties");
  real_commit = dlsym(RTLD_NEXT, "drmModeAtomicCommit");
}

// Builds a fake property descriptor for the requested virtual property.
static drmModePropertyPtr fake_prop(uint32_t id) {
  drmModePropertyPtr p = calloc(1, sizeof(*p));
  if (!p) return NULL;
  p->prop_id = id;
  if (id == FAKE_HDR) {
    p->flags = DRM_MODE_PROP_ATOMIC | DRM_MODE_PROP_BLOB;
    strcpy(p->name, "HDR_OUTPUT_METADATA");
  } else if (id == FAKE_BPC) {
    p->flags = DRM_MODE_PROP_ATOMIC | DRM_MODE_PROP_RANGE;
    strcpy(p->name, "max bpc");
    p->count_values = 2;
    p->values = calloc(2, sizeof(uint64_t));
    p->values[0] = 8; p->values[1] = 16;
  } else {
    static const char *names[] = {"Default","BT709_YCC","XVYCC_601","XVYCC_709",
      "SYCC_601","opYCC_601","opRGB","BT2020_CYCC","BT2020_RGB","BT2020_YCC",
      "DCI-P3_RGB_D65"};
    p->flags = DRM_MODE_PROP_ATOMIC | DRM_MODE_PROP_ENUM;
    strcpy(p->name, "Colorspace");
    p->count_enums = sizeof(names)/sizeof(names[0]);
    p->enums = calloc(p->count_enums, sizeof(struct drm_mode_property_enum));
    for (int i = 0; i < p->count_enums; i++) {
      strncpy(p->enums[i].name, names[i], 31);
      p->enums[i].value = i;
    }
  }
  return p;
}

// Returns a fake property when KWin asks for one of the virtual ids.
drmModePropertyPtr drmModeGetProperty(int fd, uint32_t id) {
  init();
  if (is_kwin() && (id == FAKE_HDR || id == FAKE_BPC || id == FAKE_CS)) {
    return fake_prop(id);
  }
  drmModePropertyPtr (*real)(int, uint32_t) = dlsym(RTLD_NEXT, "drmModeGetProperty");
  return real(fd, id);
}

// Appends the virtual properties to a real connector property list.
drmModeObjectProperties *drmModeObjectGetProperties(int fd, uint32_t obj, uint32_t type) {
  init();
  drmModeObjectProperties *orig = real_obj_props(fd, obj, type);
  if (!orig || !is_kwin() || type != DRM_MODE_OBJECT_CONNECTOR) return orig;
  int has_dr = 0, has_pf = 0;
  for (uint32_t i = 0; i < orig->count_props; i++) {
    drmModePropertyPtr p = drmModeGetProperty(fd, orig->props[i]);
    if (!p) continue;
    if (!strcmp(p->name, "dynamicrange")) has_dr = 1;
    if (!strcmp(p->name, "pixelformat")) has_pf = 1;
    drmModeFreeProperty(p);
  }
  if (!has_dr || !has_pf) { real_free_obj(orig); return NULL; }
  drmModeObjectProperties *n = calloc(1, sizeof(*n));
  n->count_props = orig->count_props + 3;
  n->props = calloc(n->count_props, sizeof(uint32_t));
  n->prop_values = calloc(n->count_props, sizeof(uint64_t));
  memcpy(n->props, orig->props, orig->count_props * sizeof(uint32_t));
  memcpy(n->prop_values, orig->prop_values, orig->count_props * sizeof(uint64_t));
  n->props[orig->count_props] = FAKE_HDR;
  n->props[orig->count_props + 1] = FAKE_BPC;
  n->props[orig->count_props + 2] = FAKE_CS;
  n->prop_values[orig->count_props] = fake_val[0];
  n->prop_values[orig->count_props + 1] = fake_val[1];
  n->prop_values[orig->count_props + 2] = fake_val[2];
  real_free_obj(orig);
  return n;
}

// Finds a real property id by name on one object.
static uint32_t real_prop(int fd, uint32_t obj, const char *name) {
  drmModeObjectProperties *ps = real_obj_props(fd, obj, DRM_MODE_OBJECT_CONNECTOR);
  uint32_t out = 0;
  for (uint32_t i = 0; ps && i < ps->count_props; i++) {
    drmModePropertyPtr p = dlsym(RTLD_NEXT, "drmModeGetProperty");
    drmModePropertyPtr (*gp)(int, uint32_t) = (void *)p;
    drmModePropertyPtr pr = gp(fd, ps->props[i]);
    if (pr && !strcmp(pr->name, name)) out = pr->prop_id;
    if (pr) drmModeFreeProperty(pr);
    if (out) break;
  }
  if (ps) real_free_obj(ps);
  return out;
}

// Records virtual property writes instead of forwarding them.
int drmModeAtomicAddProperty(drmModeAtomicReqPtr req, uint32_t obj, uint32_t id, uint64_t val) {
  init();
  if (is_kwin() && (id == FAKE_HDR || id == FAKE_BPC || id == FAKE_CS)) {
    if (npending < (int)(sizeof(pending)/sizeof(pending[0]))) {
      pending[npending++] = (pending_t){req, obj, id, val};
    }
    if (id == FAKE_HDR) fake_val[0] = val;
    if (id == FAKE_BPC) fake_val[1] = val;
    if (id == FAKE_CS) fake_val[2] = val;
    return 0;
  }
  return real_add(req, obj, id, val);
}

// Translates pending virtual properties into driver properties before commit.
int drmModeAtomicCommit(int fd, drmModeAtomicReqPtr req, uint32_t flags, void *ud) {
  init();
  if (!is_kwin()) return real_commit(fd, req, flags, ud);
  uint32_t dr_val = 0, pf_val = 0;
  int have_dr = 0, have_pf = 0;
  for (int i = 0; i < npending; i++) {
    if (pending[i].req != req) continue;
    if (pending[i].kind == FAKE_HDR) {
      dr_val = pending[i].val ? 2 : 1; have_dr = 1;
      if (pending[i].val) { pf_val = 4; have_pf = 1; }
    }
    uint32_t obj = pending[i].obj;
    if (have_dr) real_add(req, obj, real_prop(fd, obj, "dynamicrange"), dr_val);
    if (have_pf) real_add(req, obj, real_prop(fd, obj, "pixelformat"), pf_val);
  }
  npending = 0;
  return real_commit(fd, req, flags, ud);
}
