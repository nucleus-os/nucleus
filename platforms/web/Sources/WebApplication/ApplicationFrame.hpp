#pragma once
#include "WebFrame.hpp"

extern "C" int paintUI(const void *, double, double, double);

namespace web {
inline auto applicationPaint(double width, double height, double time) {
    return [=](const void *canvas, SkCanvas *) {
        return paintUI(canvas, width, height, time);
    };
}
} // namespace web
