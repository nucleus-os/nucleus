#include "GraphiteDevice.hpp"
#include "include/core/SkCanvas.h"
#include "include/core/SkPicture.h"
#include "include/core/SkPictureRecorder.h"
#include "include/core/SkSurface.h"
#include "include/gpu/graphite/BackendTexture.h"
#include "include/gpu/graphite/Context.h"
#include "include/gpu/graphite/ContextOptions.h"
#include "include/gpu/graphite/Recorder.h"
#include "include/gpu/graphite/Recording.h"
#include "include/gpu/graphite/Surface.h"
#include "include/gpu/graphite/dawn/DawnBackendContext.h"
#include "include/gpu/graphite/dawn/DawnGraphiteTypes.h"
#include <emscripten.h>

// One device generation per single-threaded Wasm instance. The application
// and the rendering controls each link exactly one device owner.
namespace web {
using namespace skgpu::graphite;
static std::unique_ptr<Context> context;
static std::unique_ptr<Recorder> recorder;
static wgpu::Device device;
static int tileWidth;

extern "C" EMSCRIPTEN_KEEPALIVE unsigned recorderBytes(unsigned limit) {
    if (!recorder)
        return 0;
    if (limit)
        recorder->setMaxBudgetedBytes(limit);
    return recorder->currentBudgetedBytes();
}
extern "C" EMSCRIPTEN_KEEPALIVE unsigned contextBytes(unsigned limit) {
    if (!context)
        return 0;
    if (limit)
        context->setMaxBudgetedBytes(limit);
    return context->currentBudgetedBytes();
}

EM_JS(WGPUTexture, acquireTexture, (), { return WebGPU.importJsTexture(Module['target']); });
// emscripten_webgpu_get_device caches the first device for the module's
// lifetime. Import a reference per context so the Swift scene can survive loss.
EM_JS(WGPUDevice, acquireDevice, (), { return WebGPU.importJsDevice(Module['preinitializedWebGPUDevice']); });

bool openDevice(bool analytic, int width) {
    if (context || width < 0)
        return false;
    DawnBackendContext backend;
    backend.fDevice = wgpu::Device::Acquire(acquireDevice());
    backend.fQueue = backend.fDevice.GetQueue();
    ContextOptions options;
    options.fAvoidDepthMode = analytic;
    context = ContextFactory::MakeDawn(backend, options);
    if (!context)
        return false;
    recorder = context->makeRecorder();
    if (!recorder) {
        context.reset();
        return false;
    }
    device = backend.fDevice;
    tileWidth = width;
    return true;
}

Recorder *currentRecorder() { return recorder.get(); }

WGPUDevice currentDevice() { return device.Get(); }

bool tilingEnabled() { return tileWidth > 0; }

sk_sp<SkSurface> wrapTarget() {
    auto texture = wgpu::Texture::Acquire(acquireTexture());
    if (!texture || !recorder)
        return nullptr;
    auto target = BackendTextures::MakeDawn(texture.Get());
    return SkSurfaces::WrapBackendTexture(recorder.get(), target, nullptr, nullptr);
}

bool submit() { return context->submit(); }

bool insert() {
    auto recording = recorder->snap();
    if (!recording)
        return false;
    InsertRecordingInfo info;
    info.fRecording = recording.get();
    return context->insertRecording(info) == InsertStatus::kSuccess;
}

// Replay a single pointwise recording under disjoint device clips. Snap
// between regions so Graphite can reuse smaller multisample attachments.
bool playRegions(SkSurface *surface, SkPictureRecorder &group, int tileHeight) {
    if (!tileWidth || tileHeight <= 0)
        return false;
    auto c = surface->getCanvas();
    auto matrix = c->getLocalToDevice();
    auto picture = group.finishRecordingAsPicture();
    if (!picture || !picture->approximateOpCount())
        return false;
    if (!insert())
        return false;
    for (int y = 0; y < surface->height(); y += tileHeight) {
        for (int x = 0; x < surface->width(); x += tileWidth) {
            c->save();
            c->resetMatrix();
            c->clipIRect(SkIRect::MakeXYWH(x, y, tileWidth, tileHeight));
            c->setMatrix(matrix);
            picture->playback(c);
            c->restore();
            if (!insert())
                return false;
        }
    }
    return true;
}

int pollDevice(bool close, void (*release)()) {
    if (!context)
        return 1;
    context->checkAsyncWorkCompletion();
    if (context->hasUnfinishedGpuWork())
        return 0;
    if (close) {
        if (release)
            release();
        recorder.reset();
        context.reset();
        device = nullptr;
    }
    return 1;
}
} // namespace web
