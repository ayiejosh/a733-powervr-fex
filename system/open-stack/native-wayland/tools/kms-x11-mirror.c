#define _GNU_SOURCE
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <time.h>
#include <sys/ioctl.h>
#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES3/gl3.h>
#include <GLES2/gl2ext.h>
#include <xf86drm.h>
#include <xf86drmMode.h>
#include <drm_fourcc.h>

#define MAXC 8
struct ent { uint32_t fb; GLuint tex; EGLImageKHR img; };
static struct ent cache[MAXC]; static int ncache;
static int drmfd;
static EGLDisplay egld; static EGLContext ctx; static EGLSurface surf;
static GLuint prog, quad; static GLint u_tex;
static int W, H;
static int win_x, win_y;
static int borderless;
static Window win;

static double now_s(void) {
    struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}
static GLuint mkshader(GLenum type, const char *src) {
    GLuint s = glCreateShader(type); glShaderSource(s, 1, &src, NULL); glCompileShader(s);
    GLint ok = 0; glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
    if (!ok) { char b[512]; glGetShaderInfoLog(s, 512, NULL, b); fprintf(stderr, "shader: %s\n", b); return 0; }
    return s;
}
static int setup_gl(Display *dpy, Window w, int vsync) {
    egld = eglGetPlatformDisplay(EGL_PLATFORM_X11_KHR, dpy, NULL);
    if (egld == EGL_NO_DISPLAY || !eglInitialize(egld, NULL, NULL)) {
        fprintf(stderr, "egl init fail 0x%x\n", eglGetError()); return -1;
    }
    eglBindAPI(EGL_OPENGL_ES_API);
    EGLint at[] = { EGL_SURFACE_TYPE, EGL_WINDOW_BIT, EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT,
                    EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_NONE };
    EGLConfig cfg; EGLint n = 0;
    if (!eglChooseConfig(egld, at, &cfg, 1, &n) || n < 1) {
        fprintf(stderr, "no config 0x%x\n", eglGetError()); return -1;
    }
    surf = eglCreateWindowSurface(egld, cfg, (EGLNativeWindowType)w, NULL);
    if (surf == EGL_NO_SURFACE) { fprintf(stderr, "surface fail 0x%x\n", eglGetError()); return -1; }
    EGLint xa[] = { EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE };
    ctx = eglCreateContext(egld, cfg, EGL_NO_CONTEXT, xa);
    if (ctx == EGL_NO_CONTEXT) { fprintf(stderr, "ctx fail 0x%x\n", eglGetError()); return -1; }
    if (!eglMakeCurrent(egld, surf, surf, ctx)) { fprintf(stderr, "makecurrent fail 0x%x\n", eglGetError()); return -1; }
    fprintf(stderr, "GL renderer: %s\n", glGetString(GL_RENDERER));
    const char *vs = "attribute vec2 p;varying vec2 uv;void main(){uv=p*0.5+0.5;gl_Position=vec4(p,0.0,1.0);}";
    const char *fs = "precision mediump float;varying vec2 uv;uniform sampler2D t;void main(){gl_FragColor=texture2D(t,vec2(uv.x,1.0-uv.y));}";
    GLuint v = mkshader(GL_VERTEX_SHADER, vs), f = mkshader(GL_FRAGMENT_SHADER, fs);
    if (!v || !f) return -1;
    prog = glCreateProgram(); glAttachShader(prog, v); glAttachShader(prog, f); glLinkProgram(prog);
    GLint ok = 0; glGetProgramiv(prog, GL_LINK_STATUS, &ok);
    if (!ok) { char b[512]; glGetProgramInfoLog(prog, 512, NULL, b); fprintf(stderr, "link: %s\n", b); return -1; }
    u_tex = glGetUniformLocation(prog, "t");
    static const float verts[] = { -1,-1, 1,-1, -1,1, 1,1 };
    glGenBuffers(1, &quad); glBindBuffer(GL_ARRAY_BUFFER, quad);
    glBufferData(GL_ARRAY_BUFFER, sizeof(verts), verts, GL_STATIC_DRAW);
    glBindBuffer(GL_ARRAY_BUFFER, 0);
    eglSwapInterval(egld, vsync ? 1 : 0);
    return 0;
}
static struct ent *get_ent(uint32_t fbid) {
    for (int i = 0; i < ncache; i++) if (cache[i].fb == fbid) return &cache[i];
    struct drm_mode_fb_cmd2 fb; memset(&fb, 0, sizeof fb);
    fb.fb_id = fbid; fb.flags = DRM_MODE_FB_MODIFIERS;
    if (ioctl(drmfd, DRM_IOCTL_MODE_GETFB2, &fb) != 0) { if (getenv("MIRROR_DEBUG")) perror("GETFB2"); return NULL; }
    int fd = -1;
    if (drmPrimeHandleToFD(drmfd, fb.handles[0], DRM_CLOEXEC | O_RDWR, &fd) != 0) { if (getenv("MIRROR_DEBUG")) perror("PRIME"); return NULL; }
    PFNEGLCREATEIMAGEKHRPROC ci = (void *)eglGetProcAddress("eglCreateImageKHR");
    EGLint at[] = { EGL_WIDTH, (EGLint)fb.width, EGL_HEIGHT, (EGLint)fb.height,
        EGL_LINUX_DRM_FOURCC_EXT, (EGLint)fb.pixel_format,
        EGL_DMA_BUF_PLANE0_FD_EXT, fd, EGL_DMA_BUF_PLANE0_OFFSET_EXT, (EGLint)fb.offsets[0],
        EGL_DMA_BUF_PLANE0_PITCH_EXT, (EGLint)fb.pitches[0], EGL_NONE };
    EGLImageKHR img = ci(egld, EGL_NO_CONTEXT, EGL_LINUX_DMA_BUF_EXT, NULL, at);
    close(fd);
    if (img == EGL_NO_IMAGE_KHR) { if (getenv("MIRROR_DEBUG")) fprintf(stderr, "eglCreateImage 0x%x fb=%u fmt=%s\n", eglGetError(), fb.fb_id, (const char*)&fb.pixel_format); return NULL; }
    struct ent *e = ncache < MAXC ? &cache[ncache++] : &cache[0];
    if (e->tex) glDeleteTextures(1, &e->tex);
    GLuint tex; glGenTextures(1, &tex); glBindTexture(GL_TEXTURE_2D, tex);
    PFNGLEGLIMAGETARGETTEXTURE2DOESPROC gi = (void *)eglGetProcAddress("glEGLImageTargetTexture2DOES");
    gi(GL_TEXTURE_2D, img);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    e->fb = fbid; e->tex = tex; e->img = img;
    return e;
}
int main(int argc, char **argv) {
    const char *disp = ":8";
    int vsync = 1, fps_cap = 0; double duration = 0.0, stats = 5.0;
    int i = 1;
    if (i < argc && argv[i][0] != '-') disp = argv[i++];
    for (; i < argc; i++) {
        if (!strcmp(argv[i], "--vsync") && i + 1 < argc) vsync = strcmp(argv[++i], "off") != 0;
        else if (!strcmp(argv[i], "--fps") && i + 1 < argc) fps_cap = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--duration") && i + 1 < argc) duration = atof(argv[++i]);
        else if (!strcmp(argv[i], "--stats") && i + 1 < argc) stats = atof(argv[++i]);
        else if (!strcmp(argv[i], "--borderless")) borderless = 1;
        else if (!strcmp(argv[i], "--x") && i + 1 < argc) win_x = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--y") && i + 1 < argc) win_y = atoi(argv[++i]);
        else { fprintf(stderr, "usage: %s [DISPLAY] [--vsync on|off] [--fps N] [--duration S] [--stats S]\n", argv[0]); return 2; }
    }
    (void)borderless;
    drmfd = open("/dev/dri/card0", O_RDWR);
    if (drmfd < 0) { perror("card0"); return 1; }
    drmModeRes *res = drmModeGetResources(drmfd);
    uint32_t crtc = 0, sw = 0, sh = 0;
    for (int k = 0; res && k < res->count_crtcs; k++) {
        drmModeCrtc *c = drmModeGetCrtc(drmfd, res->crtcs[k]);
        if (c && c->mode.hdisplay) { crtc = c->crtc_id; sw = c->mode.hdisplay; sh = c->mode.vdisplay; drmModeFreeCrtc(c); break; }
        if (c) drmModeFreeCrtc(c);
    }
    if (!crtc) { fprintf(stderr, "no crtc\n"); return 1; }
    Display *dpy = XOpenDisplay(disp);
    if (!dpy) { fprintf(stderr, "no display %s\n", disp); return 1; }
    int screen = DefaultScreen(dpy);
    Window root = RootWindow(dpy, screen);
    XWindowAttributes wa; XGetWindowAttributes(dpy, root, &wa);
    W = wa.width; H = wa.height;
    win = XCreateSimpleWindow(dpy, root, win_x, win_y, W, H, 0, 0, 0);
    XStoreName(dpy, win, "A733 KMS mirror");
    XSelectInput(dpy, win, ExposureMask | StructureNotifyMask);
    XMapWindow(dpy, win);
    XFlush(dpy);
    if (setup_gl(dpy, win, vsync) != 0) return 1;
    fprintf(stderr, "mirror %s: kms=%ux%u x11=%dx%d vsync=%s\n", disp, sw, sh, W, H, vsync ? "on" : "off");
    long frames = 0; double t0 = now_s(), tstat = t0;
    while (1) {
        drmModeCrtc *c = drmModeGetCrtc(drmfd, crtc);
        if (!c) break;
        uint32_t fbid = c->buffer_id; drmModeFreeCrtc(c);
        struct ent *e = get_ent(fbid);
        if (!e) { usleep(1000); continue; }
        glBindFramebuffer(GL_FRAMEBUFFER, 0);
        glViewport(0, 0, W, H);
        glUseProgram(prog);
        glActiveTexture(GL_TEXTURE0);
        glBindTexture(GL_TEXTURE_2D, e->tex);
        glUniform1i(u_tex, 0);
        glBindBuffer(GL_ARRAY_BUFFER, quad);
        GLint loc = glGetAttribLocation(prog, "p");
        glEnableVertexAttribArray(loc);
        glVertexAttribPointer(loc, 2, GL_FLOAT, GL_FALSE, 0, 0);
        glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
        glBindBuffer(GL_ARRAY_BUFFER, 0);
        eglSwapBuffers(egld, surf);
        frames++;
        double now = now_s();
        if (now - tstat >= stats) {
            fprintf(stderr, "mirror: %.1f fps\n", frames / (now - t0));
            tstat = now;
        }
        if (duration > 0 && now - t0 >= duration) break;
        if (fps_cap > 0) {
            double target = t0 + frames / (double)fps_cap;
            double wait = target - now;
            if (wait > 0) usleep((useconds_t)(wait * 1e6));
        }
    }
    fprintf(stderr, "mirror: done %ld frames in %.2fs (%.1f fps)\n", frames, now_s() - t0, frames / (now_s() - t0));
    return 0;
}
