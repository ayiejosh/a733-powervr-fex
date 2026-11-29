#include <stdio.h>
#include <string.h>
#include <X11/Xlib.h>
#include <X11/Xutil.h>
/* 16x16 pointer mask rows, left to right. */
static const char *shape[16] = {
"X               ",
"XX              ",
"X.X             ",
"X..X            ",
"X...X           ",
"X....X          ",
"X.....X         ",
"X......X        ",
"X.......X       ",
"X........X      ",
"X.....XXXXX     ",
"X..X..X         ",
"X.X X..X        ",
"XX  X..X        ",
"X    X..X       ",
"     XX         ",
};
int main(int argc,char**argv){
    Display*d=XOpenDisplay(argc>1?argv[1]:":7"); if(!d)return 1;
    Window root=DefaultRootWindow(d);
    int w=16,h=16; char maskBits[16*2], srcBits[16*2];
    memset(maskBits,0,sizeof maskBits); memset(srcBits,0,sizeof srcBits);
    for(int y=0;y<h;y++) for(int x=0;x<w;x++){
        int inside = (x<16 && shape[y][x]!=' ');
        int on = (shape[y][x]=='X');
        if(inside) maskBits[y*2 + x/8] |= 1<<(x%8);
        if(on) srcBits[y*2 + x/8] |= 1<<(x%8);
    }
    Pixmap src=XCreateBitmapFromData(d,root,srcBits,w,h);
    Pixmap mask=XCreateBitmapFromData(d,root,maskBits,w,h);
    XColor fg,bg; Colormap cm=DefaultColormap(d,DefaultScreen(d));
    XAllocNamedColor(d,cm,"black",&fg,&fg); XAllocNamedColor(d,cm,"white",&bg,&bg);
    Cursor c=XCreatePixmapCursor(d,src,mask,&fg,&bg,0,0);
    XDefineCursor(d,root,c); XSync(d,False);
    printf("custom cursor set\n"); return 0;
}
