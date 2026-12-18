#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <time.h>
#include <X11/Xlib.h>
#include <GL/gl.h>
#include <GL/glx.h>

static double now_s(void) {
    struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}
int main(int argc, char **argv) {
    if (argc < 4) { fprintf(stderr, "usage: %s DISPLAY W H [seconds] [fullscreen]\n", argv[0]); return 2; }
    const char *disp = argv[1];
    int w = atoi(argv[2]), h = atoi(argv[3]);
    double dur = argc > 4 ? atof(argv[4]) : 2.0;
    int fs = argc > 5 && atoi(argv[5]);
    Display *dpy = XOpenDisplay(disp);
    if (!dpy) { perror("XOpenDisplay"); return 1; }
    int screen = DefaultScreen(dpy);
    Window root = RootWindow(dpy, screen);
    int attribs[] = { GLX_RGBA, GLX_DEPTH_SIZE, 24, GLX_DOUBLEBUFFER, None };
    XVisualInfo *vi = glXChooseVisual(dpy, screen, attribs);
    if (!vi) { fprintf(stderr, "no visual\n"); return 1; }
    Colormap cm = XCreateColormap(dpy, root, vi->visual, AllocNone);
    XSetWindowAttributes swa; memset(&swa, 0, sizeof swa);
    swa.colormap = cm;
    swa.event_mask = ExposureMask | StructureNotifyMask;
    swa.override_redirect = fs ? True : False;
    swa.border_pixel = 0;
    int x = 0, y = 0;
    Window win = XCreateWindow(dpy, root, x, y, w, h, 0, vi->depth, InputOutput, vi->visual,
                               CWColormap | CWEventMask | CWOverrideRedirect | CWBorderPixel, &swa);
    XStoreName(dpy, win, "x11-swap-bench");
    XMapWindow(dpy, win);
    XFlush(dpy);
    GLXContext ctx = glXCreateContext(dpy, vi, NULL, True);
    if (!ctx) { fprintf(stderr, "no ctx\n"); return 1; }
    glXMakeCurrent(dpy, win, ctx);
    fprintf(stderr, "renderer=%s\n", (const char *)glGetString(GL_RENDERER));
    long frames = 0; double t0 = now_s();
    while (now_s() - t0 < dur) {
        glClearColor((frames & 1) ? 0.2f : 0.8f, 0.2f, 0.4f, 1.0f);
        glClear(GL_COLOR_BUFFER_BIT);
        glXSwapBuffers(dpy, win);
        frames++;
    }
    double dt = now_s() - t0;
    printf("swap: %ld frames in %.2fs = %.1f fps (%s)\n", frames, dt, frames / dt, disp);
    glXDestroyContext(dpy, ctx);
    XCloseDisplay(dpy);
    return 0;
}
