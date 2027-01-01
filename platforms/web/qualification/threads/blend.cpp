#include "GraphiteDevice.hpp"
#include "include/core/SkPaint.h"
#include "include/gpu/graphite/Surface.h"
#include "include/gpu/graphite/dawn/DawnGraphiteTypes.h"
#include <emscripten.h>
#include <emscripten/threading.h>

EM_JS(WGPUTexture, importTexture, (), { return WebGPU.importJsTexture(Module['target']()); });

// Blend over a texture already written by the worker's WebGPU queue.
extern "C" EMSCRIPTEN_KEEPALIVE int blend() {
    if (emscripten_is_main_browser_thread() || !web::currentDevice())
        return 0;
    auto texture = wgpu::Texture::Acquire(importTexture());
    auto surface = SkSurfaces::WrapBackendTexture(
        web::currentRecorder()->recorder.get(),
        skgpu::graphite::BackendTextures::MakeDawn(texture.Get()), nullptr, nullptr);
    if (!surface)
        return 0;
    SkPaint paint;
    paint.setARGB(128, 0, 0, 255);
    const float width = surface->width();
    surface->getCanvas()->drawRect(SkRect::MakeLTRB(width / 2, 0, width, surface->height()), paint);
    return web::submitRecording();
}
