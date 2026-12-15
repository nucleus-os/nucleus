#include "GraphiteDevice.hpp"
#include "WebFrame.hpp"
#include "include/core/SkPictureRecorder.h"
#include <algorithm>
#include <emscripten.h>

namespace web {
extern "C" EMSCRIPTEN_KEEPALIVE int startDrawing(int analytic, int width) {
    return openDevice(analytic, width);
}

extern "C" EMSCRIPTEN_KEEPALIVE int pollDrawing(int close) {
    return pollDevice(close);
}

extern "C" EMSCRIPTEN_KEEPALIVE int uiFrame(double width, double height, double time,
                                           int action, double x, double y) {
    auto surface = wrapTarget();
    if (!surface)
        return -4;
    auto targetCanvas = surface->getCanvas();
    targetCanvas->clear(0xff101014);
    targetCanvas->scale(surface->width() / width, surface->height() / height);
    // Only independent regions may tile. Backdrops require their source neighborhood.
    const bool tiled = tilingEnabled() && std::max(surface->width(), surface->height()) > 2048;
    SkPictureRecorder group;
    auto canvas = tiled ? group.beginRecording(width, height) : targetCanvas;
    int result = paintFrame(canvas, surface, width, height, time, action, x, y);
    if (result < 0)
        return result;
    // Balance the strips so 4K reuses 1080p attachments with no tail strip.
    const int rows = (surface->height() + 1079) / 1080;
    const int strip = (surface->height() + rows - 1) / rows;
    bool recorded = tiled ? playRegions(surface.get(), group, strip) : insert();
    return recorded && submit() ? result : -5;
}
} // namespace web
