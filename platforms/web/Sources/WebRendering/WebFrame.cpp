#include "GraphiteDevice.hpp"
#include <emscripten.h>

namespace web {
extern "C" EMSCRIPTEN_KEEPALIVE int startDrawing() {
    return openDevice();
}

extern "C" EMSCRIPTEN_KEEPALIVE int pollDrawing(int close) {
    return pollDevice(close);
}
} // namespace web
