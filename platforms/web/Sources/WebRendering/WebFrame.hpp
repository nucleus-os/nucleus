#pragma once
#include "DrawingPriv.hpp"
#include "GraphiteDevice.hpp"
#include "include/core/SkPictureRecorder.h"
#include <algorithm>

namespace web {
template <class Paint>
int paintFrame(SkCanvas *target, sk_sp<SkSurface> surface, Paint paint) {
    // Swift may use the wrapper and raw canvas only during this call.
    auto local = std::make_shared<nucleus::skia::Canvas::Impl>();
    if (surface) {
        local->surface = std::make_shared<nucleus::skia::Surface::Impl>();
        local->surface->surface = std::move(surface);
    }
    local->canvas = target;
    auto canvas = nucleus::skia::Canvas(local);
    return paint(&canvas, target);
}

template <class Paint>
int drawFrame(double width, double height, Paint paint) {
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
    int result = paintFrame(canvas, surface, paint);
    if (result < 0)
        return result;
    // Balance the strips so 4K reuses 1080p attachments with no tail strip.
    const int rows = (surface->height() + 1079) / 1080;
    const int strip = (surface->height() + rows - 1) / rows;
    bool recorded = tiled ? playRegions(surface.get(), group, strip) : insert();
    return recorded && submit() ? result : -5;
}
} // namespace web
