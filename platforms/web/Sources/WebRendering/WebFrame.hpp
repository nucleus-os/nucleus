#pragma once
#include "DrawingPriv.hpp"

extern "C" int paintUI(const void *, void *, double, double, double, int, double, double);

namespace web {
inline int paintFrame(SkCanvas *target, sk_sp<SkSurface> surface, double width, double height,
                      double time, int action, double x, double y) {
    // Swift may use the wrapper and raw canvas only during this call.
    auto local = std::make_shared<nucleus::skia::Canvas::Impl>();
    if (surface) {
        local->surface = std::make_shared<nucleus::skia::Surface::Impl>();
        local->surface->surface = std::move(surface);
    }
    local->canvas = target;
    auto canvas = nucleus::skia::Canvas(local);
    return paintUI(&canvas, target, width, height, time, action, x, y);
}
} // namespace web
