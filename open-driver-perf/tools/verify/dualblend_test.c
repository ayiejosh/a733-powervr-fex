/* dualblend_test: does GL_ARB_blend_func_extended work end to end?
 *
 * Renders a full-screen triangle whose fragment shader writes the normal colour
 * (out0) and a secondary colour (out1, bound with glBindFragDataLocationIndexed(prog, 0, 1)).
 * With glBlendFunc(GL_SRC1_COLOR, GL_ZERO) the framebuffer must get the secondary colour, and
 * with glBlendFunc(GL_SRC_COLOR, GL_ZERO) the normal one. Readback is compared with those values.
 * Run on the open stack (EGL surfaceless, desktop GL): prints PASS/FAIL lines and the identity.
 */
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GL/gl.h>
#include <GL/glext.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef PFNGLREADPIXELSPROC
typedef void (APIENTRYP PFNGLREADPIXELSPROC)(GLint x, GLint y, GLsizei width, GLsizei height,
                                             GLenum format, GLenum type, void *pixels);
#endif

static PFNGLBINDFRAGDATALOCATIONINDEXEDPROC pglBindFragDataLocationIndexed;
static PFNGLBINDFRAGDATALOCATIONPROC pglBindFragDataLocation;
static PFNGLGENFRAMEBUFFERSPROC pglGenFramebuffers;
static PFNGLBINDFRAMEBUFFERPROC pglBindFramebuffer;
static PFNGLFRAMEBUFFERTEXTURE2DPROC pglFramebufferTexture2D;
static PFNGLCHECKFRAMEBUFFERSTATUSPROC pglCheckFramebufferStatus;
static PFNGLCREATESHADERPROC pglCreateShader;
static PFNGLSHADERSOURCEPROC pglShaderSource;
static PFNGLCOMPILESHADERPROC pglCompileShader;
static PFNGLCREATEPROGRAMPROC pglCreateProgram;
static PFNGLATTACHSHADERPROC pglAttachShader;
static PFNGLLINKPROGRAMPROC pglLinkProgram;
static PFNGLUSEPROGRAMPROC pglUseProgram;
static PFNGLGETSHADERIVPROC pglGetShaderiv;
static PFNGLGETSHADERINFOLOGPROC pglGetShaderInfoLog;
static PFNGLGETPROGRAMIVPROC pglGetProgramiv;
static PFNGLGETPROGRAMINFOLOGPROC pglGetProgramInfoLog;
static PFNGLGENVERTEXARRAYSPROC pglGenVertexArrays;
static PFNGLBINDVERTEXARRAYPROC pglBindVertexArray;
static PFNGLGENBUFFERSPROC pglGenBuffers;
static PFNGLBINDBUFFERPROC pglBindBuffer;
static PFNGLBUFFERDATAPROC pglBufferData;
static PFNGLVERTEXATTRIBPOINTERPROC pglVertexAttribPointer;
static PFNGLENABLEVERTEXATTRIBARRAYPROC pglEnableVertexAttribArray;
static PFNGLREADPIXELSPROC pglReadPixels;
extern void glBindFragDataLocation(GLuint program, GLuint color, const char *name);

extern void glBindFragDataLocationIndexed(GLuint program, GLuint colorNumber, GLuint index, const char *name);

#define LOAD(sym) do { sym = (void *)eglGetProcAddress(#sym); \
   if (!sym) { printf("FAIL: missing entry point %s\n", #sym); return 1; } } while (0)

static GLuint
mkprog(const char *vs, const char *fs, const char *out0, const char *out1)
{
   GLuint v = glCreateShader(GL_VERTEX_SHADER), f = glCreateShader(GL_FRAGMENT_SHADER);
   glShaderSource(v, 1, &vs, NULL); glCompileShader(v);
   glShaderSource(f, 1, &fs, NULL); glCompileShader(f);
   GLint ok = 0; glGetShaderiv(v, GL_COMPILE_STATUS, &ok);
   if (!ok) { char l[1024]; glGetShaderInfoLog(v, sizeof l, NULL, l); printf("FAIL vs: %s\n", l); return 0; }
   glGetShaderiv(f, GL_COMPILE_STATUS, &ok);
   if (!ok) { char l[1024]; glGetShaderInfoLog(f, sizeof l, NULL, l); printf("FAIL fs: %s\n", l); return 0; }
   GLuint p = glCreateProgram();
   glAttachShader(p, v); glAttachShader(p, f);
   /* GL requires the fragment data bindings before the link that consumes them. */
   glBindFragDataLocation(p, 0, out0);
   if (out1)
      glBindFragDataLocationIndexed(p, 0, 1, out1);
   glLinkProgram(p);
   glGetProgramiv(p, GL_LINK_STATUS, &ok);
   if (!ok) { char l[1024]; glGetProgramInfoLog(p, sizeof l, NULL, l); printf("FAIL link: %s\n", l); return 0; }
   printf("stage: after-link out0 loc %d index %d, out1 loc %d index %d\n",
          glGetFragDataLocation(p, out0), glGetFragDataIndex(p, out0),
          glGetFragDataLocation(p, out1), glGetFragDataIndex(p, out1));
   glUseProgram(p);
   return p;
}

static int
check_px(const char *what, const unsigned char got[4], const int want[4])
{
   int ok = 1;
   for (int i = 0; i < 4; i++) if (abs(got[i] - want[i]) > 1) ok = 0;
   printf("%s: %s got=(%d %d %d %d) want=(%d %d %d %d)\n", what, ok ? "PASS" : "FAIL",
          got[0], got[1], got[2], got[3], want[0], want[1], want[2], want[3]);
   return ok ? 0 : 1;
}

int
main(void)
{
   setvbuf(stdout, NULL, _IONBF, 0);
   PFNEGLGETPLATFORMDISPLAYEXTPROC gpd = (void *)eglGetProcAddress("eglGetPlatformDisplayEXT");
   EGLDisplay dpy = gpd ? gpd(EGL_PLATFORM_SURFACELESS_MESA, EGL_DEFAULT_DISPLAY, NULL)
                        : eglGetDisplay(EGL_DEFAULT_DISPLAY);
   EGLint maj, min;
   if (!eglInitialize(dpy, &maj, &min)) { printf("FAIL: eglInitialize\n"); return 1; }
   if (!eglBindAPI(EGL_OPENGL_API)) { printf("FAIL: eglBindAPI(GL)\n"); return 1; }
   EGLint a[] = { EGL_RENDERABLE_TYPE, EGL_OPENGL_BIT, EGL_NONE };
   EGLConfig cfg = EGL_NO_CONFIG_KHR; EGLint n = 0;
   eglChooseConfig(dpy, a, &cfg, 1, &n);
   EGLint ca[] = { EGL_CONTEXT_MAJOR_VERSION, 3, EGL_CONTEXT_MINOR_VERSION, 2,
                   EGL_CONTEXT_OPENGL_PROFILE_MASK, EGL_CONTEXT_OPENGL_CORE_PROFILE_BIT, EGL_NONE };
   EGLContext ctx = eglCreateContext(dpy, cfg, EGL_NO_CONTEXT, ca);
   if (ctx == EGL_NO_CONTEXT) { printf("FAIL: no GL 3.2 core context\n"); return 1; }
   if (!eglMakeCurrent(dpy, EGL_NO_SURFACE, EGL_NO_SURFACE, ctx)) { printf("FAIL: make current\n"); return 1; }

   printf("renderer: %s\nversion: %s\n", glGetString(GL_RENDERER), glGetString(GL_VERSION));
   const char *core_ext = NULL;
   GLint next = 0; glGetIntegerv(GL_NUM_EXTENSIONS, &next);
   for (GLint i = 0; i < next; i++) {
      const char *e = (const char *)glGetStringi(GL_EXTENSIONS, i);
      if (e && !strcmp(e, "GL_ARB_blend_func_extended")) core_ext = e;
   }
   printf("GL_ARB_blend_func_extended: %s\n", core_ext ? "present" : "MISSING");
   printf("stage: extensions enumerated\n");

   
   
   
   
   
   
   
   

   const char *vs = "#version 150 core\nin vec2 pos; void main(){ gl_Position = vec4(pos, 0.0, 1.0); }\n";
   const char *fs = "#version 150 core\nout vec4 out0; out vec4 out1;\n"
                    "void main(){ out0 = vec4(0.9, 0.9, 0.9, 1.0); out1 = vec4(0.25, 0.5, 0.75, 1.0); }\n";

   GLuint tex; glGenTextures(1, &tex); glBindTexture(GL_TEXTURE_2D, tex);
   glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 64, 64, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL);
   glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
   GLuint fbo; glGenFramebuffers(1, &fbo); glBindFramebuffer(GL_FRAMEBUFFER, fbo);
   glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex, 0);
   if (glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) {
      printf("FAIL: fbo incomplete\n"); return 1; }
   printf("stage: fbo complete\n");

   GLuint vao; glGenVertexArrays(1, &vao); glBindVertexArray(vao);
   GLuint vbo; glGenBuffers(1, &vbo); glBindBuffer(GL_ARRAY_BUFFER, vbo);
   float verts[] = { -1, -1,  3, -1,  -1, 3 };
   glBufferData(GL_ARRAY_BUFFER, sizeof verts, verts, GL_STATIC_DRAW);
   glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, NULL);
   glEnableVertexAttribArray(0);

   printf("stage: vao/vbo ready\n");
   int fails = 0;
   GLuint p = mkprog(vs, fs, "out0", "out1");
   if (!p) return 1;
   printf("stage: program linked\n");
   glUseProgram(p);

   /* 0: blending off -> out0 must appear (proves the dual-output shader renders). */
   glViewport(0, 0, 64, 64);
   glClearColor(1.0f, 0.0f, 0.0f, 1.0f);
   glClear(GL_COLOR_BUFFER_BIT);
   glDisable(GL_BLEND);
   {
      unsigned char c[4] = { 0 };
      glReadPixels(32, 32, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, c);
      printf("after clear: got=(%d %d %d %d) want=(255 0 0 255)\n", c[0], c[1], c[2], c[3]);
   }
   glDrawArrays(GL_TRIANGLES, 0, 3);
   glFinish();
   {
      unsigned char q[4] = { 0 };
      glReadPixels(32, 32, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, q);
      printf("blend off (out0): got=(%d %d %d %d) want=(230 230 230 255)\n", q[0], q[1], q[2], q[3]);
      if (abs(q[0] - 230) > 1) fails++;
   }

   /* 1: src factor SRC1_COLOR, dst ZERO -> the secondary colour. */
   glViewport(0, 0, 64, 64);
   glClearColor(1.0f, 0.0f, 0.0f, 1.0f);
   glClear(GL_COLOR_BUFFER_BIT);
   glEnable(GL_BLEND); glBlendEquation(GL_FUNC_ADD); glBlendFunc(GL_SRC1_COLOR, GL_ZERO);
   glDrawArrays(GL_TRIANGLES, 0, 3);
   glFinish();
   printf("stage: glGetError after draw1 = 0x%x\n", glGetError());
   unsigned char px[4] = { 0 }; glReadPixels(32, 32, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, px);
   int want1[4] = { 57, 115, 172, 255 };  /* GL spec: SRC1_COLOR factor multiplies src0 -> out0*out1 = 0.225,0.45,0.675 */
   fails += check_px("blend SRC1_COLOR", px, want1);
   printf("stage: first draw done\n");

   /* 2: src factor SRC_COLOR, dst ZERO -> the normal colour. */
   int want0[4] = { 207, 207, 207, 255 }; /* SRC_COLOR factor multiplies src0 -> out0^2 = 0.81 */
   glBlendFunc(GL_SRC_COLOR, GL_ZERO);
   glDrawArrays(GL_TRIANGLES, 0, 3);
   glFinish();
   printf("stage: glGetError after draw2 = 0x%x\n", glGetError());
   memset(px, 0, sizeof px); glReadPixels(32, 32, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, px);
   fails += check_px("blend SRC_COLOR", px, want0);
   glDisable(GL_BLEND);

   printf("%s\n", fails == 0 && core_ext ? "RESULT: PASS" : "RESULT: FAIL");
   return fails == 0 && core_ext ? 0 : 1;
}
