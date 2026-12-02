// Read-only probe for DRM writeback connectors and their pixel formats.
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <xf86drm.h>
#include <xf86drmMode.h>

// Prints the fourcc formats advertised by a writeback connector.
static void print_formats(int fd, drmModeConnector *conn) {
  for (int i = 0; i < conn->count_props; i++) {
    drmModePropertyPtr prop = drmModeGetProperty(fd, conn->props[i]);
    if (!prop) continue;
    if (strcmp(prop->name, "WRITEBACK_PIXEL_FORMATS") == 0) {
      drmModePropertyBlobPtr blob =
          drmModeGetPropertyBlob(fd, conn->prop_values[i]);
      if (blob) {
        const uint32_t *f = blob->data;
        int n = blob->length / sizeof(uint32_t);
        printf("  formats (%d):", n);
        for (int k = 0; k < n; k++) printf(" %c%c%c%c", f[k] & 0xff,
            (f[k] >> 8) & 0xff, (f[k] >> 16) & 0xff, (f[k] >> 24) & 0xff);
        printf("\n");
        drmModeFreePropertyBlob(blob);
      }
    }
    drmModeFreeProperty(prop);
  }
}

// Iterates connectors and reports writeback devices and current FB binding.
int main(void) {
  int fd = open("/dev/dri/card0", O_RDWR);
  if (fd < 0) { perror("open card0"); return 1; }
  printf("atomic cap rc=%d writeback cap rc=%d\n",
      drmSetClientCap(fd, DRM_CLIENT_CAP_ATOMIC, 1),
      drmSetClientCap(fd, DRM_CLIENT_CAP_WRITEBACK_CONNECTORS, 1));
  drmModeRes *res = drmModeGetResources(fd);
  if (!res) { fprintf(stderr, "no resources\n"); return 1; }
  int found = 0;
  for (int i = 0; i < res->count_connectors; i++) {
    drmModeConnector *c = drmModeGetConnector(fd, res->connectors[i]);
    if (!c) continue;
    printf("connector %u type=%d type_id=%d status=%d\n", c->connector_id,
        c->connector_type, c->connector_type_id, c->connection);
    if (c->connector_type == DRM_MODE_CONNECTOR_WRITEBACK) {
      found++;
      printf("writeback connector %u: status=%d\n", c->connector_id,
          c->connection);
      print_formats(fd, c);
    }
    drmModeFreeConnector(c);
  }
  drmModeFreeResources(res);
  close(fd);
  if (!found) { printf("no writeback connectors\n"); return 2; }
  return 0;
}
