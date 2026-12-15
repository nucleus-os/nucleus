// Inside the fixture's isolated Xvfb only. Real browser shortcuts and the
// browser-owned count and highlight are outside the page's DevTools target.
#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <X11/extensions/XTest.h>
#include <X11/keysym.h>
#include <png.h>
#include <stdlib.h>
#include <string.h>

static void key(Display *d, KeySym code, KeySym modifier) {
    if (modifier) XTestFakeKeyEvent(d, XKeysymToKeycode(d, modifier), True, 0);
    XTestFakeKeyEvent(d, XKeysymToKeycode(d, code), True, 10);
    XTestFakeKeyEvent(d, XKeysymToKeycode(d, code), False, 10);
    if (modifier) XTestFakeKeyEvent(d, XKeysymToKeycode(d, modifier), False, 0);
}

int main(int argc, char **argv) {
    if (argc != 2) return 1;
    Display *d = XOpenDisplay(NULL);
    if (!d) return 2;
    if (!strcmp(argv[1], "unicode")) {
        XTestFakeKeyEvent(d, XKeysymToKeycode(d, XK_Shift_L), True, 0);
        key(d, XK_u, XK_Control_L);
        XTestFakeKeyEvent(d, XKeysymToKeycode(d, XK_Shift_L), False, 0);
        for (char *c = "1f315"; *c; ++c) key(d, *c, 0);
    } else if (!strcmp(argv[1], "undo")) {
        key(d, XK_z, XK_Control_L);
    } else if (!strcmp(argv[1], "search")) {
        key(d, XK_f, XK_Control_L);
        key(d, XK_a, XK_Control_L);
        for (char *c = "coral"; *c; ++c) key(d, *c, 0);
    } else if (!strcmp(argv[1], "next")) {
        key(d, XK_Return, 0);
    } else if (!strcmp(argv[1], "previous")) {
        key(d, XK_Return, XK_Shift_L);
    } else if (!strcmp(argv[1], "escape")) {
        key(d, XK_Escape, 0);
    } else if (!strcmp(argv[1], "capture")) {
        XImage *img = XGetImage(d, DefaultRootWindow(d), 0, 0, 1600, 1200, AllPlanes, ZPixmap);
        if (!img || img->bits_per_pixel != 32 || img->bytes_per_line != 6400) return 3;
        png_image png = {0};
        png.version = PNG_IMAGE_VERSION;
        png.width = img->width;
        png.height = img->height;
        png.format = PNG_FORMAT_BGRA;
        for (int i = 3; i < img->bytes_per_line * img->height; i += 4) img->data[i] = 255;
        if (!png_image_write_to_stdio(&png, stdout, 0, img->data, 0, NULL)) return 4;
        XDestroyImage(img);
    } else return 5;
    XSync(d, False);
    XCloseDisplay(d);
    return 0;
}
