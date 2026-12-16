#include "WebFrame.hpp"
#include <emscripten.h>

extern "C" int paintUI(const void *, void *, double, double, double, int, double, double);

extern "C" EMSCRIPTEN_KEEPALIVE int uiFrame(double width, double height, double time,
                                           int action, double x, double y) {
    return web::drawFrame(width, height, [=](const void *canvas, SkCanvas *raw) {
        return paintUI(canvas, raw, width, height, time, action, x, y);
    });
}
