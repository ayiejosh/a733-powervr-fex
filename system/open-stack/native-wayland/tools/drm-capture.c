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
#include <X11/extensions/XShm.h>
#include <sys/ipc.h>
#include <sys/shm.h>
#include <gbm.h>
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
static int drmfd; static Display *dpy; static Window root; static GC gc;
static EGLDisplay egld; static EGLContext ctx; static int W,H;
static GLuint prog, fbo, fbotex; static GLuint pbo[2]; static int pbo_ok, pbo_cur; static int pbo_have[2]; static GLint u_tex; static GLuint quad;
static double now_s(void){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec+t.tv_nsec/1e9;}

static GLuint mkshader(GLenum type, const char*src){
    GLuint s=glCreateShader(type); glShaderSource(s,1,&src,NULL); glCompileShader(s);
    GLint ok=0; glGetShaderiv(s,GL_COMPILE_STATUS,&ok); if(!ok){char b[512];glGetShaderInfoLog(s,512,NULL,b);fprintf(stderr,"shader: %s\n",b);return 0;} return s;
}
static int setup_gl(int w,int h){
    struct gbm_device *gbm=gbm_create_device(drmfd);
    if(!gbm){fprintf(stderr,"gbm fail\n");return -1;}
    egld=eglGetPlatformDisplay(EGL_PLATFORM_GBM_KHR,gbm,NULL);
    if(egld==EGL_NO_DISPLAY||!eglInitialize(egld,NULL,NULL)){fprintf(stderr,"egl init fail\n");return -1;}
    eglBindAPI(EGL_OPENGL_ES_API);
    EGLConfig cfgs[128];EGLint n=0;
    if(!eglGetConfigs(egld,cfgs,128,&n)||n<1){fprintf(stderr,"no cfg\n");return -1;}
    EGLConfig cfg=0;EGLSurface surf=EGL_NO_SURFACE;
    for(int i=0;i<n && surf==EGL_NO_SURFACE;i++){
        EGLint st=0,rt=0;eglGetConfigAttrib(egld,cfgs[i],EGL_SURFACE_TYPE,&st);eglGetConfigAttrib(egld,cfgs[i],EGL_RENDERABLE_TYPE,&rt);
        if(!(st&EGL_WINDOW_BIT)||!(rt&EGL_OPENGL_ES2_BIT))continue;
        for(int fi=0;fi<2 && surf==EGL_NO_SURFACE;fi++){
            struct gbm_surface *gs=gbm_surface_create(gbm,w,h,fi?GBM_FORMAT_ARGB8888:GBM_FORMAT_XRGB8888,GBM_BO_USE_RENDERING);
            if(!gs)continue;
            surf=eglCreateWindowSurface(egld,cfgs[i],(EGLNativeWindowType)gs,NULL);
            if(surf!=EGL_NO_SURFACE)cfg=cfgs[i];
        }
    }
    if(surf==EGL_NO_SURFACE){fprintf(stderr,"egl window surface fail 0x%x\n",eglGetError());return -1;}
    EGLint xa[]={EGL_CONTEXT_CLIENT_VERSION,2,EGL_NONE};
    ctx=eglCreateContext(egld,cfg,EGL_NO_CONTEXT,xa);
    if(ctx==EGL_NO_CONTEXT){fprintf(stderr,"ctx fail 0x%x\n",eglGetError());return -1;}
    if(!eglMakeCurrent(egld,surf,surf,ctx)){fprintf(stderr,"makecurrent fail 0x%x\n",eglGetError());return -1;}
    fprintf(stderr,"GL renderer: %s\n",glGetString(GL_RENDERER));
    const char*vs="attribute vec2 p;varying vec2 uv;void main(){uv=p*0.5+0.5;gl_Position=vec4(p,0.0,1.0);}";
    const char*fs="precision mediump float;varying vec2 uv;uniform sampler2D t;void main(){gl_FragColor=texture2D(t,uv);}";
    GLuint v=mkshader(GL_VERTEX_SHADER,vs), f=mkshader(GL_FRAGMENT_SHADER,fs);
    if(!v||!f)return -1;
    prog=glCreateProgram();glAttachShader(prog,v);glAttachShader(prog,f);glLinkProgram(prog);
    GLint ok=0;glGetProgramiv(prog,GL_LINK_STATUS,&ok);if(!ok){char b[512];glGetProgramInfoLog(prog,512,NULL,b);fprintf(stderr,"link: %s\n",b);return -1;}
    u_tex=glGetUniformLocation(prog,"t");
    glGenFramebuffers(1,&fbo);glBindFramebuffer(GL_FRAMEBUFFER,fbo);
    glGenTextures(1,&fbotex);glBindTexture(GL_TEXTURE_2D,fbotex);
    glTexImage2D(GL_TEXTURE_2D,0,GL_RGBA,w,h,0,GL_RGBA,GL_UNSIGNED_BYTE,NULL);
    glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MIN_FILTER,GL_NEAREST);
    glFramebufferTexture2D(GL_FRAMEBUFFER,GL_COLOR_ATTACHMENT0,GL_TEXTURE_2D,fbotex,0);
    GLenum st=glCheckFramebufferStatus(GL_FRAMEBUFFER);
    if(st!=GL_FRAMEBUFFER_COMPLETE){fprintf(stderr,"fbo incomplete 0x%x\n",st);return -1;}
    static const float verts[]={-1,-1, 1,-1, -1,1, 1,1};
    glGenBuffers(1,&quad);glBindBuffer(GL_ARRAY_BUFFER,quad);glBufferData(GL_ARRAY_BUFFER,sizeof(verts),verts,GL_STATIC_DRAW);
    glBindBuffer(GL_ARRAY_BUFFER,0);
    return 0;
}
static struct ent* get_ent(uint32_t fbid){
    for(int i=0;i<ncache;i++) if(cache[i].fb==fbid) return &cache[i];
    struct drm_mode_fb_cmd2 fb;memset(&fb,0,sizeof fb);fb.fb_id=fbid;fb.flags=DRM_MODE_FB_MODIFIERS;
    if(ioctl(drmfd,DRM_IOCTL_MODE_GETFB2,&fb)!=0) return NULL;
    int fd=-1;if(drmPrimeHandleToFD(drmfd,fb.handles[0],DRM_CLOEXEC|O_RDWR,&fd)!=0)return NULL;
    PFNEGLCREATEIMAGEKHRPROC ci=(void*)eglGetProcAddress("eglCreateImageKHR");
    EGLint at[]={EGL_WIDTH,(EGLint)fb.width,EGL_HEIGHT,(EGLint)fb.height,
        EGL_LINUX_DRM_FOURCC_EXT,(EGLint)fb.pixel_format,
        EGL_DMA_BUF_PLANE0_FD_EXT,fd,EGL_DMA_BUF_PLANE0_OFFSET_EXT,(EGLint)fb.offsets[0],
        EGL_DMA_BUF_PLANE0_PITCH_EXT,(EGLint)fb.pitches[0],EGL_NONE};
    EGLImageKHR img=ci(egld,EGL_NO_CONTEXT,EGL_LINUX_DMA_BUF_EXT,NULL,at);
    close(fd); if(img==EGL_NO_IMAGE_KHR)return NULL;
    struct ent*e=ncache<MAXC?&cache[ncache++]:&cache[0];
    if(e->tex)glDeleteTextures(1,&e->tex);
    GLuint tex;glGenTextures(1,&tex);glBindTexture(GL_TEXTURE_2D,tex);
    PFNGLEGLIMAGETARGETTEXTURE2DOESPROC gi=(void*)eglGetProcAddress("glEGLImageTargetTexture2DOES");
    gi(GL_TEXTURE_2D,img);
    glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MIN_FILTER,GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MAG_FILTER,GL_NEAREST);
    e->fb=fbid;e->tex=tex;e->img=img;return e;
}
int main(int argc,char**argv){
    const char*disp=argc>1?argv[1]:":9"; double dur=argc>2?atof(argv[2]):5.0;
    drmfd=open("/dev/dri/card0",O_RDWR);
    drmModeRes*res=drmModeGetResources(drmfd);uint32_t crtc=0,w=0,h=0;
    for(int i=0;res&&i<res->count_crtcs;i++){drmModeCrtc*c=drmModeGetCrtc(drmfd,res->crtcs[i]);if(c&&c->mode.hdisplay){crtc=c->crtc_id;w=c->mode.hdisplay;h=c->mode.vdisplay;drmModeFreeCrtc(c);break;}if(c)drmModeFreeCrtc(c);}
    if(!crtc){fprintf(stderr,"no crtc\n");return 1;}
    dpy=XOpenDisplay(disp);if(!dpy){fprintf(stderr,"no display\n");return 1;}
    root=DefaultRootWindow(dpy);XWindowAttributes wa;XGetWindowAttributes(dpy,root,&wa);W=wa.width;H=wa.height;
    gc=XCreateGC(dpy,root,0,NULL);
    if(setup_gl(w,h)!=0)return 1;
    int use_shm = XShmQueryExtension(dpy);
    XImage*xi=NULL; XShmSegmentInfo shm; memset(&shm,0,sizeof shm);
    if(use_shm){
        xi=XShmCreateImage(dpy,DefaultVisual(dpy,DefaultScreen(dpy)),(unsigned)DefaultDepth(dpy,DefaultScreen(dpy)),ZPixmap,NULL,&shm,W,H);
        if(xi){
            shm.shmid=shmget(IPC_PRIVATE,(size_t)xi->bytes_per_line*xi->height,IPC_CREAT|0600);
            shm.shmaddr=xi->data=shmat(shm.shmid,NULL,0);
            shm.readOnly=False;
            if(shm.shmid<0||!XShmAttach(dpy,&shm)){ use_shm=0; }
            else fprintf(stderr,"using XShm\n");
        } else use_shm=0;
    }
    if(!use_shm){
        fprintf(stderr,"using XPutImage\n");
        xi=XCreateImage(dpy,DefaultVisual(dpy,DefaultScreen(dpy)),(unsigned)DefaultDepth(dpy,DefaultScreen(dpy)),ZPixmap,0,malloc((size_t)W*H*4),W,H,32,0);
    }
    uint8_t*rgba=malloc((size_t)w*h*4);
    double t0=now_s();long frames=0;double tr=0,tc=0,tp=0; double tstat=t0;
    int paced = getenv("CAPTURE_PACED") ? atoi(getenv("CAPTURE_PACED")) : 0;
    int tick = getenv("CAPTURE_TICK") ? atoi(getenv("CAPTURE_TICK")) : 0;
    int edge = getenv("CAPTURE_EDGE") ? atoi(getenv("CAPTURE_EDGE")) : 0;
    int seqmode = getenv("CAPTURE_SEQ") ? atoi(getenv("CAPTURE_SEQ")) : 1;
    uint64_t last_seq = 0; int have_seq = 0; uint32_t last_cap_fb = 0;
    int always = getenv("CAPTURE_ALWAYS") ? atoi(getenv("CAPTURE_ALWAYS")) : 0;
    uint32_t seen_fb = 0;
    const long PERIOD_NS = 16647578L; /* 60.07 Hz */
    struct timespec next_tick; next_tick.tv_sec = 0; next_tick.tv_nsec = 0;
    if(tick){
        drmVBlank gv; memset(&gv,0,sizeof gv); gv.request.type=DRM_VBLANK_RELATIVE; gv.request.sequence=1;
        if(drmWaitVBlank(drmfd,&gv)==0){
            next_tick.tv_sec = gv.reply.tval_sec;
            next_tick.tv_nsec = (long)gv.reply.tval_usec * 1000L;
        } else { clock_gettime(CLOCK_MONOTONIC,&next_tick); }
        next_tick.tv_nsec += PERIOD_NS;
        if(next_tick.tv_nsec >= 1000000000L){ next_tick.tv_sec++; next_tick.tv_nsec -= 1000000000L; }
    }
    uint32_t next_vblank = 0;
    if(paced){ drmVBlank gv; memset(&gv,0,sizeof gv); gv.request.type=0; gv.request.sequence=0; if(drmWaitVBlank(drmfd,&gv)==0) next_vblank=gv.reply.sequence+1; }
    int flip_mode = getenv("CAPTURE_FLIP") ? 1 : 0;
    uint32_t last_fb = 0;
    fprintf(stderr, "paced=%d\n", paced);
    while(dur<=0.0 || now_s()-t0<dur){
        if(seqmode){
            uint64_t sq = 0;
            if(drmCrtcGetSequence(drmfd, crtc, &sq, NULL) == 0){
                if(have_seq && sq == last_seq){ struct timespec ss={0,300000}; nanosleep(&ss,NULL); continue; }
                last_seq = sq; have_seq = 1;
                drmModeCrtc *qc = drmModeGetCrtc(drmfd, crtc);
                uint32_t qf = qc ? qc->buffer_id : 0;
                if(qc) drmModeFreeCrtc(qc);
                if(!always && qf && qf == last_cap_fb) continue;
                last_cap_fb = qf;
            }
        }
        if(edge){
            for(;;){
                drmModeCrtc *ec = drmModeGetCrtc(drmfd, crtc);
                uint32_t ef = ec ? ec->buffer_id : 0;
                if(ec) drmModeFreeCrtc(ec);
                if(ef && ef != seen_fb){ seen_fb = ef; break; }
                struct timespec es = {0, 150000}; nanosleep(&es,NULL);
            }
        }
        if(tick){
            clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &next_tick, NULL);
            next_tick.tv_nsec += PERIOD_NS;
            if(next_tick.tv_nsec >= 1000000000L){ next_tick.tv_sec++; next_tick.tv_nsec -= 1000000000L; }
            struct timespec nw; clock_gettime(CLOCK_MONOTONIC,&nw);
            if(nw.tv_sec > next_tick.tv_sec || (nw.tv_sec == next_tick.tv_sec && nw.tv_nsec > next_tick.tv_nsec)) next_tick = nw;
        }
        if(paced && next_vblank){
            drmVBlank wv; memset(&wv,0,sizeof wv);
            wv.request.type=0; wv.request.sequence=next_vblank;
            if(drmWaitVBlank(drmfd,&wv)==0) next_vblank=wv.reply.sequence+1; else next_vblank++;
        }
        if(flip_mode){
            drmModeCrtc *pc = drmModeGetCrtc(drmfd, crtc);
            uint32_t pf = pc ? pc->buffer_id : 0;
            if(pc) drmModeFreeCrtc(pc);
            if(pf == last_fb) { usleep(300); continue; }
            last_fb = pf;
        }
        if(paced){ drmVBlank vb; memset(&vb,0,sizeof vb); vb.request.type=DRM_VBLANK_RELATIVE; vb.request.sequence=1; drmWaitVBlank(drmfd,&vb); }
        drmModeCrtc*c=drmModeGetCrtc(drmfd,crtc);if(!c)break;uint32_t fbid=c->buffer_id;drmModeFreeCrtc(c);
        struct ent*e=get_ent(fbid);if(!e){usleep(1000);continue;}
        glBindFramebuffer(GL_FRAMEBUFFER,fbo);glViewport(0,0,w,h);
        glUseProgram(prog);glActiveTexture(GL_TEXTURE0);glBindTexture(GL_TEXTURE_2D,e->tex);glUniform1i(u_tex,0);
        glBindBuffer(GL_ARRAY_BUFFER,quad);GLint loc=glGetAttribLocation(prog,"p");glEnableVertexAttribArray(loc);glVertexAttribPointer(loc,2,GL_FLOAT,GL_FALSE,0,0);
        glDrawArrays(GL_TRIANGLE_STRIP,0,4);
        double ta=now_s();
        static int bgra=-1;
        if(bgra<0){const char*e=(const char*)glGetString(GL_EXTENSIONS);bgra=e&&strstr(e,"GL_EXT_read_format_bgra")?1:0;fprintf(stderr,"read_format_bgra=%d\n",bgra);}
        GLenum rd_fmt = bgra?0x80E1:GL_RGBA;
        if(pbo_ok){
            int other=pbo_cur^1;
            glBindBuffer(0x88EB,pbo[pbo_cur]);
            glReadPixels(0,0,w,h,rd_fmt,GL_UNSIGNED_BYTE,0);
            if(pbo_have[other]){
                glBindBuffer(0x88EB,pbo[other]);
                void *ptr=glMapBufferRange(0x88EB,0,(GLsizeiptr)((size_t)w*h*4),GL_MAP_READ_BIT);
                if(ptr){
                    memcpy(xi->data,ptr,(size_t)xi->bytes_per_line*h);
                    glUnmapBuffer(0x88EB);
                }
            }
            glBindBuffer(0x88EB,0);
            pbo_have[pbo_cur]=1;
            pbo_cur=other;
        } else {
            glReadPixels(0,0,w,h,rd_fmt,GL_UNSIGNED_BYTE,xi->data);
        }
        double tb=now_s();
        if(!bgra && !pbo_ok){
            uint32_t*dst=(uint32_t*)xi->data;uint32_t stride=xi->bytes_per_line/4;
            for(uint32_t y=0;y<(uint32_t)h&&y<(uint32_t)H;y++)for(uint32_t x=0;x<(uint32_t)w&&x<(uint32_t)W;x++){
                uint8_t*p=&rgba[(y*w+x)*4];dst[y*stride+x]=0xff000000u|(p[0]<<16)|(p[1]<<8)|p[2];
            }
        }
        double tc1=now_s();
        if(use_shm) XShmPutImage(dpy,root,gc,xi,0,0,0,0,(unsigned)w,(unsigned)h,False);
        else XPutImage(dpy,root,gc,xi,0,0,0,0,(unsigned)w,(unsigned)h);
        XFlush(dpy);
        double td=now_s();
        tr+=tb-ta; tc+=tc1-tb; tp+=td-tc1; frames++;
        if(now_s()-tstat>=5.0){ double el=now_s()-tstat; fprintf(stderr,"drmcore: %.1f fps (read %.2fms put %.2fms)\n", frames/ (now_s()-t0) , tr/frames*1000, tp/frames*1000); tstat=now_s(); }
    }
    double dt=now_s()-t0;printf("gpucap2: %ld frames in %.2fs = %.1f fps read=%.2fms conv=%.2fms put=%.2fms\n",frames,dt,frames/dt,tr/frames*1000,tc/frames*1000,tp/frames*1000);
    return 0;
}
