#include "GraphiteDevice.hpp"
#include <emscripten.h>

namespace web {
extern "C" EMSCRIPTEN_KEEPALIVE int startDrawing(int analytic, int width) {
    return openDevice(analytic, width);
}

extern "C" EMSCRIPTEN_KEEPALIVE int pollDrawing(int close) {
    return pollDevice(close);
}
} // namespace web
