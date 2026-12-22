#pragma once
#include "WebFrame.hpp"

extern "C" int paintUI(const void *, double, double, double, double);

namespace web {
inline auto applicationPaint(double width, double height, double time, double scale) {
    return [=](const void *canvas) {
        return paintUI(canvas, width, height, time, scale);
    };
}
} // namespace web
