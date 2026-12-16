#include "ApplicationFrame.hpp"
#include <emscripten.h>

extern "C" EMSCRIPTEN_KEEPALIVE int uiFrame(double width, double height, double time) {
    return web::drawFrame(width, height, web::applicationPaint(width, height, time));
}
