#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ipc.h>
#include <sys/mman.h>
#include <sys/shm.h>
#include <time.h>
#include <unistd.h>

#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <X11/extensions/XShm.h>
#include <X11/extensions/Xdamage.h>
#include <X11/extensions/XTest.h>
#include <wayland-client.h>

#include "xdg-shell-client-protocol.h"

struct buffer {
    struct wl_buffer *wl;
    void *data;
    int busy;
};

struct app {
    struct wl_display *display;
    struct wl_registry *registry;
    struct wl_compositor *compositor;
    struct wl_shm *shm;
    struct xdg_wm_base *wm;
    struct wl_seat *seat;
    struct wl_surface *surface;
    struct xdg_surface *xdg_surface;
    struct xdg_toplevel *toplevel;
    struct wl_pointer *pointer;
    struct wl_keyboard *keyboard;
    struct buffer buffers[2];
    int width;
    int height;
    int configured;
    int interval_ms;
    int fullscreen;

    Display *x;
    Window root;
    XImage *ximg;
    XShmSegmentInfo shm_info;
    int shm_ok;
    int xtest_ok;
    int use_damage;
    int damage_event;
    Damage root_damage;
    Damage damages[256];
    int n_damage;
    int dirty;
};

static void buffer_release(void *data, struct wl_buffer *buffer) {
    struct buffer *b = data;
    (void)buffer;
    b->busy = 0;
}

static const struct wl_buffer_listener buffer_listener = {
    .release = buffer_release,
};

static void wm_ping(void *data, struct xdg_wm_base *wm, uint32_t serial) {
    (void)data;
    xdg_wm_base_pong(wm, serial);
}

static const struct xdg_wm_base_listener wm_listener = {
    .ping = wm_ping,
};

static void surface_configure(void *data, struct xdg_surface *s, uint32_t serial) {
    struct app *a = data;
    xdg_surface_ack_configure(s, serial);
    a->configured = 1;
}

static const struct xdg_surface_listener surface_listener = {
    .configure = surface_configure,
};

static void toplevel_configure(void *data, struct xdg_toplevel *t, int32_t w, int32_t h,
                               struct wl_array *states) {
    (void)data;
    (void)t;
    (void)w;
    (void)h;
    (void)states;
}

static void toplevel_close(void *data, struct xdg_toplevel *t) {
    (void)data;
    (void)t;
    exit(0);
}

static const struct xdg_toplevel_listener toplevel_listener = {
    .configure = toplevel_configure,
    .close = toplevel_close,
};

static void pointer_enter(void *data, struct wl_pointer *p, uint32_t serial,
                          struct wl_surface *s, wl_fixed_t x, wl_fixed_t y) {
    (void)data;
    (void)p;
    (void)serial;
    (void)s;
    (void)x;
    (void)y;
}

static void pointer_leave(void *data, struct wl_pointer *p, uint32_t serial,
                          struct wl_surface *s) {
    (void)data;
    (void)p;
    (void)serial;
    (void)s;
}

static void pointer_motion(void *data, struct wl_pointer *p, uint32_t time,
                           wl_fixed_t x, wl_fixed_t y) {
    struct app *a = data;
    int px = wl_fixed_to_int(x);
    int py = wl_fixed_to_int(y);
    (void)p;
    (void)time;
    if (px < 0) px = 0;
    if (py < 0) py = 0;
    if (px >= a->width) px = a->width - 1;
    if (py >= a->height) py = a->height - 1;
    if (a->xtest_ok) {
        XTestFakeMotionEvent(a->x, -1, px, py, CurrentTime);
        XFlush(a->x);
    }
}

static void pointer_button(void *data, struct wl_pointer *p, uint32_t serial,
                           uint32_t time, uint32_t button, uint32_t state) {
    struct app *a = data;
    int b = button == 0x110 ? 1 : button == 0x111 ? 3 : button == 0x112 ? 2 : 0;
    (void)p;
    (void)serial;
    (void)time;
    if (!b || !a->xtest_ok) return;
    XTestFakeButtonEvent(a->x, b, state == WL_POINTER_BUTTON_STATE_PRESSED, CurrentTime);
    XFlush(a->x);
}

static void pointer_axis(void *data, struct wl_pointer *p, uint32_t time,
                         uint32_t axis, wl_fixed_t value) {
    struct app *a = data;
    double v = wl_fixed_to_double(value);
    int b = axis == WL_POINTER_AXIS_VERTICAL_SCROLL ? (v < 0 ? 4 : 5) : 0;
    (void)p;
    (void)time;
    if (!b || !a->xtest_ok) return;
    XTestFakeButtonEvent(a->x, b, True, CurrentTime);
    XTestFakeButtonEvent(a->x, b, False, CurrentTime);
    XFlush(a->x);
}

static void pointer_frame(void *data, struct wl_pointer *p) { (void)data; (void)p; }
static void pointer_axis_source(void *data, struct wl_pointer *p, uint32_t s) {
    (void)data; (void)p; (void)s;
}
static void pointer_axis_stop(void *data, struct wl_pointer *p, uint32_t t, uint32_t a) {
    (void)data; (void)p; (void)t; (void)a;
}
static void pointer_axis_discrete(void *data, struct wl_pointer *p, uint32_t a, int32_t d) {
    (void)data; (void)p; (void)a; (void)d;
}

static const struct wl_pointer_listener pointer_listener = {
    .enter = pointer_enter,
    .leave = pointer_leave,
    .motion = pointer_motion,
    .button = pointer_button,
    .axis = pointer_axis,
    .frame = pointer_frame,
    .axis_source = pointer_axis_source,
    .axis_stop = pointer_axis_stop,
    .axis_discrete = pointer_axis_discrete,
};

static void keyboard_keymap(void *data, struct wl_keyboard *k, uint32_t format,
                            int32_t fd, uint32_t size) {
    (void)data; (void)k; (void)format; (void)size;
    if (fd >= 0) close(fd);
}
static void keyboard_enter(void *data, struct wl_keyboard *k, uint32_t serial,
                           struct wl_surface *s, struct wl_array *keys) {
    (void)data; (void)k; (void)serial; (void)s; (void)keys;
}
static void keyboard_leave(void *data, struct wl_keyboard *k, uint32_t serial,
                           struct wl_surface *s) {
    (void)data; (void)k; (void)serial; (void)s;
}
static void keyboard_key(void *data, struct wl_keyboard *k, uint32_t serial,
                         uint32_t time, uint32_t key, uint32_t state) {
    struct app *a = data;
    (void)k; (void)serial; (void)time;
    if (!a->xtest_ok) return;
    XTestFakeKeyEvent(a->x, (unsigned)(key + 8),
                      state == WL_KEYBOARD_KEY_STATE_PRESSED, CurrentTime);
    XFlush(a->x);
}
static void keyboard_modifiers(void *data, struct wl_keyboard *k, uint32_t serial,
                               uint32_t dep, uint32_t lat, uint32_t lock,
                               uint32_t group) {
    (void)data; (void)k; (void)serial; (void)dep; (void)lat; (void)lock; (void)group;
}
static void keyboard_repeat_info(void *data, struct wl_keyboard *k, int32_t rate,
                                 int32_t delay) {
    (void)data; (void)k; (void)rate; (void)delay;
}

static const struct wl_keyboard_listener keyboard_listener = {
    .keymap = keyboard_keymap,
    .enter = keyboard_enter,
    .leave = keyboard_leave,
    .key = keyboard_key,
    .modifiers = keyboard_modifiers,
    .repeat_info = keyboard_repeat_info,
};

static void seat_capabilities(void *data, struct wl_seat *seat, uint32_t caps) {
    struct app *a = data;
    if ((caps & WL_SEAT_CAPABILITY_POINTER) && !a->pointer) {
        a->pointer = wl_seat_get_pointer(seat);
        wl_pointer_add_listener(a->pointer, &pointer_listener, a);
    }
    if ((caps & WL_SEAT_CAPABILITY_KEYBOARD) && !a->keyboard) {
        a->keyboard = wl_seat_get_keyboard(seat);
        wl_keyboard_add_listener(a->keyboard, &keyboard_listener, a);
    }
}

static void seat_name(void *data, struct wl_seat *seat, const char *name) {
    (void)data; (void)seat; (void)name;
}

static const struct wl_seat_listener seat_listener = {
    .capabilities = seat_capabilities,
    .name = seat_name,
};

static void registry_global(void *data, struct wl_registry *registry, uint32_t name,
                            const char *interface, uint32_t version) {
    struct app *a = data;
    if (strcmp(interface, wl_compositor_interface.name) == 0) {
        a->compositor = wl_registry_bind(registry, name, &wl_compositor_interface,
                                         version < 4 ? version : 4);
    } else if (strcmp(interface, wl_shm_interface.name) == 0) {
        a->shm = wl_registry_bind(registry, name, &wl_shm_interface, 1);
    } else if (strcmp(interface, xdg_wm_base_interface.name) == 0) {
        a->wm = wl_registry_bind(registry, name, &xdg_wm_base_interface, 1);
        xdg_wm_base_add_listener(a->wm, &wm_listener, a);
    } else if (strcmp(interface, wl_seat_interface.name) == 0) {
        a->seat = wl_registry_bind(registry, name, &wl_seat_interface, version < 5 ? version : 5);
        wl_seat_add_listener(a->seat, &seat_listener, a);
    }
}

static void registry_remove(void *data, struct wl_registry *registry, uint32_t name) {
    (void)data; (void)registry; (void)name;
}

static const struct wl_registry_listener registry_listener = {
    .global = registry_global,
    .global_remove = registry_remove,
};

static int64_t now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static int create_buffer(struct app *a, struct buffer *b) {
    size_t size = (size_t)a->width * (size_t)a->height * 4;
    int fd = memfd_create("x11-screen-view", MFD_CLOEXEC);
    if (fd < 0) return -1;
    if (ftruncate(fd, (off_t)size) < 0) { close(fd); return -1; }
    b->data = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (b->data == MAP_FAILED) { close(fd); return -1; }
    struct wl_shm_pool *pool = wl_shm_create_pool(a->shm, fd, (int32_t)size);
    b->wl = wl_shm_pool_create_buffer(pool, 0, a->width, a->height, a->width * 4,
                                      WL_SHM_FORMAT_XRGB8888);
    wl_shm_pool_destroy(pool);
    close(fd);
    if (!b->wl) return -1;
    b->busy = 0;
    wl_buffer_add_listener(b->wl, &buffer_listener, b);
    return 0;
}

static void watch_window(struct app *a, Window w) {
    if (a->n_damage >= (int)(sizeof(a->damages) / sizeof(a->damages[0]))) return;
    Damage d = XDamageCreate(a->x, w, XDamageReportRawRectangles);
    if (d) a->damages[a->n_damage++] = d;
    Window root, parent, *children = NULL;
    unsigned int n = 0;
    if (XQueryTree(a->x, w, &root, &parent, &children, &n) && children) {
        for (unsigned int i = 0; i < n; i++) watch_window(a, children[i]);
        XFree(children);
    }
}


static int init_x11(struct app *a, const char *display) {
    a->x = XOpenDisplay(display);
    if (!a->x) {
        fprintf(stderr, "cannot open X display %s\n", display);
        return -1;
    }
    int screen = DefaultScreen(a->x);
    a->root = RootWindow(a->x, screen);
    XWindowAttributes wa;
    if (!XGetWindowAttributes(a->x, a->root, &wa)) return -1;
    a->width = wa.width;
    a->height = wa.height;
    int event_base, error_base, major, minor;
    a->xtest_ok = XTestQueryExtension(a->x, &event_base, &error_base, &major, &minor);
    if (!a->xtest_ok) fprintf(stderr, "XTEST unavailable; display-only mode\n");
    int dmg_base = 0, dmg_error = 0;
    if (XDamageQueryExtension(a->x, &dmg_base, &dmg_error)) {
        a->damage_event = dmg_base;
        a->use_damage = 1;
        XSelectInput(a->x, a->root, SubstructureNotifyMask);
        watch_window(a, a->root);
        a->dirty = 1;
        XSync(a->x, False);
    }
    if (XShmQueryExtension(a->x)) {
        a->ximg = XShmCreateImage(a->x, DefaultVisual(a->x, screen),
                                 (unsigned)DefaultDepth(a->x, screen), ZPixmap,
                                 NULL, &a->shm_info, a->width, a->height);
        if (a->ximg) {
            a->shm_info.shmid = shmget(IPC_PRIVATE,
                (size_t)a->ximg->bytes_per_line * a->ximg->height, IPC_CREAT | 0600);
            if (a->shm_info.shmid >= 0) {
                a->shm_info.shmaddr = a->ximg->data = shmat(a->shm_info.shmid, NULL, 0);
                a->shm_info.readOnly = False;
                if (a->shm_info.shmaddr != (char *)-1 && XShmAttach(a->x, &a->shm_info)) {
                    a->shm_ok = 1;
                }
            }
        }
    }
    if (!a->shm_ok) {
        fprintf(stderr, "XShm unavailable\n");
        return -1;
    }
    return 0;
}

static int init_wayland(struct app *a, const char *title) {
    a->display = wl_display_connect(NULL);
    if (!a->display) {
        fprintf(stderr, "cannot connect to Wayland display\n");
        return -1;
    }
    a->registry = wl_display_get_registry(a->display);
    wl_registry_add_listener(a->registry, &registry_listener, a);
    wl_display_roundtrip(a->display);
    if (!a->compositor || !a->shm || !a->wm) {
        fprintf(stderr, "missing Wayland compositor/shm/xdg-shell\n");
        return -1;
    }
    a->surface = wl_compositor_create_surface(a->compositor);
    a->xdg_surface = xdg_wm_base_get_xdg_surface(a->wm, a->surface);
    xdg_surface_add_listener(a->xdg_surface, &surface_listener, a);
    a->toplevel = xdg_surface_get_toplevel(a->xdg_surface);
    xdg_toplevel_add_listener(a->toplevel, &toplevel_listener, a);
    xdg_toplevel_set_title(a->toplevel, title);
    xdg_toplevel_set_app_id(a->toplevel, "a733-x11-screen");
    if (a->fullscreen) xdg_toplevel_set_fullscreen(a->toplevel, NULL);
    wl_surface_commit(a->surface);
    wl_display_roundtrip(a->display);
    if (!a->configured) {
        fprintf(stderr, "xdg surface not configured\n");
        return -1;
    }
    return 0;
}

int main(int argc, char **argv) {
    struct app a;
    memset(&a, 0, sizeof(a));
    a.interval_ms = 33;
    a.fullscreen = 1;
    const char *xdisplay = ":8";
    const char *title = "A733 X11 screen";
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--display") == 0 && i + 1 < argc) xdisplay = argv[++i];
        else if (strcmp(argv[i], "--fps") == 0 && i + 1 < argc) {
            int fps = atoi(argv[++i]);
            if (fps < 1) fps = 1;
            a.interval_ms = 1000 / fps;
        } else if (strcmp(argv[i], "--windowed") == 0) a.fullscreen = 0;
        else if (strcmp(argv[i], "--no-damage") == 0) a.use_damage = 0;
        else if (strcmp(argv[i], "--title") == 0 && i + 1 < argc) title = argv[++i];
        else { fprintf(stderr, "usage: %s [--display :8] [--fps N] [--windowed]\n", argv[0]); return 2; }
    }
    if (init_x11(&a, xdisplay) < 0) return 1;
    if (init_wayland(&a, title) < 0) return 1;
    if (create_buffer(&a, &a.buffers[0]) < 0 || create_buffer(&a, &a.buffers[1]) < 0) {
        fprintf(stderr, "cannot create Wayland buffers\n");
        return 1;
    }
    int wfd = wl_display_get_fd(a.display);
    int xfd = ConnectionNumber(a.x);
    int64_t last = 0;
    int buf = 0;
    for (;;) {
        while (wl_display_prepare_read(a.display) != 0) {
            if (wl_display_dispatch_pending(a.display) < 0) return 0;
        }
        wl_display_flush(a.display);
        int64_t now = now_ms();
        int wait;
        if (!a.use_damage || a.dirty) {
            wait = (int)((int64_t)a.interval_ms - (now - last));
            if (wait < 0) wait = 0;
        } else {
            wait = 100;
        }
        struct pollfd pfd[2] = {
            { .fd = wfd, .events = POLLIN },
            { .fd = xfd, .events = POLLIN },
        };
        int pr = poll(pfd, 2, wait);
        if (pr > 0 && (pfd[0].revents & POLLIN)) {
            if (wl_display_read_events(a.display) < 0) return 0;
            if (wl_display_dispatch_pending(a.display) < 0) return 0;
        } else {
            wl_display_cancel_read(a.display);
        }
        {
            while (XPending(a.x)) {
                XEvent ev;
                XNextEvent(a.x, &ev);
                if (a.use_damage) {
                    if (ev.type == a.damage_event + XDamageNotify) {
                        XDamageSubtract(a.x, ((XDamageNotifyEvent *)&ev)->damage, None, None);
                        a.dirty = 1;
                    } else if (ev.type == CreateNotify || ev.type == MapNotify) {
                        watch_window(&a, ev.xcreatewindow.window);
                        a.dirty = 1;
                    } else if (ev.type == UnmapNotify || ev.type == DestroyNotify ||
                               ev.type == ConfigureNotify || ev.type == ReparentNotify) {
                        a.dirty = 1;
                    }
                }
            }
        }
        if (pr < 0 && errno != EINTR) break;
        now = now_ms();
        if (a.use_damage && !a.dirty) {
            if (now - last < 1000) continue;
            a.dirty = 1;
        }
        if (now - last < a.interval_ms) continue;
        struct buffer *b = &a.buffers[buf];
        if (b->busy) {
            buf ^= 1;
            b = &a.buffers[buf];
            if (b->busy) continue;
        }
        if (!XShmGetImage(a.x, a.root, a.ximg, 0, 0, AllPlanes)) continue;
        size_t line = (size_t)a.width * 4;
        if ((size_t)a.ximg->bytes_per_line == line) {
            memcpy(b->data, a.ximg->data, line * (size_t)a.height);
        } else {
            for (int y = 0; y < a.height; y++)
                memcpy((char *)b->data + line * (size_t)y,
                       a.ximg->data + (size_t)a.ximg->bytes_per_line * (size_t)y, line);
        }
        wl_surface_attach(a.surface, b->wl, 0, 0);
        wl_surface_damage(a.surface, 0, 0, a.width, a.height);
        wl_surface_commit(a.surface);
        b->busy = 1;
        buf ^= 1;
        last = now;
        a.dirty = 0;
    }
    return 0;
}
