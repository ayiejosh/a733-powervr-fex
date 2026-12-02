// Measures offscreen GLES fill rate for 8-bit and 10-bit color configs.
#include <stdio.h>
#include <stdlib.h>
#include <fcntl.h>
#include <unistd.h>
#include <time.h>
#include <gbm.h>
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>

// Returns monotonic seconds.
static double now(void) {
  struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec + t.tv_nsec / 1e9;
}

// Runs a clear-only fill loop on a pbuffer with the requested RGB depths.
static double bench(int r, int g, int b, int w, int h, int frames) {
  EGLDisplay dpy = eglGetPlatformDisplay(EGL_PLATFORM_SURFACELESS_MESA,
                                         EGL_DEFAULT_DISPLAY, NULL);
  if (!eglInitialize(dpy, NULL, NULL)) { printf("egl init failed\n"); return -1; }
  eglBindAPI(EGL_OPENGL_ES_API);
  EGLint attrs[] = { EGL_SURFACE_TYPE, EGL_PBUFFER_BIT, EGL_RENDERABLE_TYPE,
    EGL_OPENGL_ES2_BIT, EGL_RED_SIZE, r, EGL_GREEN_SIZE, g, EGL_BLUE_SIZE, b,
    EGL_ALPHA_SIZE, 0, EGL_NONE };
  EGLConfig cfg; EGLint n = 0;
  if (!eglChooseConfig(dpy, attrs, &cfg, 1, &n) || n < 1) { printf("no config %d/%d/%d\n", r,g,b); return -1; }
  EGLint pb[] = { EGL_WIDTH, w, EGL_HEIGHT, h, EGL_NONE };
  EGLSurface s = eglCreatePbufferSurface(dpy, cfg, pb);
  EGLint ca[] = { EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE };
  EGLContext ctx = eglCreateContext(dpy, cfg, EGL_NO_CONTEXT, ca);
  if (s == EGL_NO_SURFACE || ctx == EGL_NO_CONTEXT) return -1;
  eglMakeCurrent(dpy, s, s, ctx);
  glViewport(0, 0, w, h);
  double t0 = now();
  for (int i = 0; i < frames; i++) {
    glClearColor((i & 255) / 255.0f, 0.25f, 0.5f, 1.0f);
    glClear(GL_COLOR_BUFFER_BIT);
  }
  glFinish();
  double dt = now() - t0;
  eglMakeCurrent(dpy, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
  eglTerminate(dpy);
  return frames / dt;
}

int main(void) {
  int w = 1280, h = 1024, frames = 2000;
  double a = bench(8, 8, 8, w, h, frames);
  double b = bench(10, 10, 10, w, h, frames);
  printf("8-bit %.1f fps | 10-bit %.1f fps | ratio %.2f\n", a, b, b / a);
  return 0;
}
