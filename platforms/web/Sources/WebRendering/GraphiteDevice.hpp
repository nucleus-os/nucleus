#pragma once
#include "DrawingPriv.hpp"
#include <webgpu/webgpu.h>

// Graphite on the page's device. It draws paintings and nothing else, so a
// recording never touches the canvas.
namespace web {
// What paintings are recorded with, or null between devices.
std::shared_ptr<bitmeadow::skia::Recorder::Impl> currentRecorder();
// The WGPUDevice the recorder draws on, borrowed, or null between devices.
WGPUDevice currentDevice();
// Give the queue what was recorded since the last recording, or drop it.
bool submitRecording();
void discardRecording();
// Let go of what is kept for reuse.
void freeUnusedResources();
} // namespace web
