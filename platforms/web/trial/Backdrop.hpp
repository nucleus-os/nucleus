#pragma once
#include "backdrop.h"
#include "include/core/SkCanvas.h"
#include "include/core/SkRRect.h"
#include "include/effects/SkImageFilters.h"

extern "C" int paintUI(const void *, void *, double, double, double, int, double, double);
extern "C" void reportUI(double, double, double, double);
extern "C" int closeUI();

// The canvas belongs to this draw call. No references survive the restore.
extern "C" void trialBlur(void *raw, float x, float y, float w, float h, float radius,
                          float sigma) {
    auto *canvas = static_cast<SkCanvas *>(raw);
    SkAutoCanvasRestore restore(canvas, true);
    canvas->clipRRect(SkRRect::MakeRectXY(SkRect::MakeXYWH(x, y, w, h), radius, radius), true);
    auto filter = SkImageFilters::Blur(sigma, sigma, nullptr);
    canvas->saveLayer(SkCanvas::SaveLayerRec(nullptr, nullptr, filter.get(), 0));
}
