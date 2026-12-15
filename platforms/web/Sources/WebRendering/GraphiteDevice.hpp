#pragma once
#include "include/core/SkSurface.h"

class SkPictureRecorder;
namespace skgpu::graphite {
class Recorder;
}

namespace web {
bool openDevice(bool analytic, int width);
// Borrowed until retirement. A recording-only host has no device.
skgpu::graphite::Recorder *currentRecorder();
bool tilingEnabled();
sk_sp<SkSurface> wrapTarget();
bool insert();
bool playRegions(SkSurface *, SkPictureRecorder &, int tileHeight = 1024);
bool submit();
// Release caller-owned GPU resources after completion and before device teardown.
int pollDevice(bool close, void (*release)() = nullptr);
} // namespace web
