#include "GraphiteDevice.hpp"
#include "include/core/SkString.h"
#include "include/gpu/graphite/Context.h"
#include "include/gpu/graphite/ContextOptions.h"
#include "include/gpu/graphite/Recorder.h"
#include "include/gpu/graphite/Recording.h"
#include "include/gpu/graphite/dawn/DawnBackendContext.h"
#include "include/private/SkLog.h"
#include <emscripten.h>
#include <emscripten/console.h>

// Supply Skia's platform log sink. Its default stderr sink synchronously
// proxies fd_write to the document, including during device loss.
void SkLogVAList(SkLogPriority priority, const char format[], va_list args) {
    SkString message;
    message.printVAList(format, args);
    switch (priority) {
    case SkLogPriority::kError:
        return emscripten_console_error(message.c_str());
    case SkLogPriority::kWarning:
        return emscripten_console_warn(message.c_str());
    default:
        return emscripten_console_log(message.c_str());
    }
}

// One owner per Wasm instance. Only the drawing thread may access this state.
namespace web {
using namespace skgpu::graphite;
static std::unique_ptr<Context> context;
static std::shared_ptr<bitmeadow::skia::Recorder::Impl> recorder;
static wgpu::Device device;

extern "C" EMSCRIPTEN_KEEPALIVE unsigned recorderBytes(unsigned limit) {
    if (!recorder)
        return 0;
    if (limit)
        recorder->recorder->setMaxBudgetedBytes(limit);
    return recorder->recorder->currentBudgetedBytes();
}
extern "C" EMSCRIPTEN_KEEPALIVE unsigned contextBytes(unsigned limit) {
    if (!context)
        return 0;
    if (limit)
        context->setMaxBudgetedBytes(limit);
    return context->currentBudgetedBytes();
}

// emscripten_webgpu_get_device caches the first device for the module's
// lifetime. Import a reference per context so the Swift scene can survive loss.
EM_JS(WGPUDevice, acquireDevice, (), { return WebGPU.importJsDevice(Module['preinitializedWebGPUDevice']); });

extern "C" EMSCRIPTEN_KEEPALIVE int startDrawing() {
    if (context)
        return false;
    DawnBackendContext backend;
    backend.fDevice = wgpu::Device::Acquire(acquireDevice());
    backend.fQueue = backend.fDevice.GetQueue();
    // Graphite needs depth and MSAA for tessellation. Forcing analytic
    // coverage rasterizes animated paths into CPU masks on every frame.
    ContextOptions options;
    context = ContextFactory::MakeDawn(backend, options);
    if (!context)
        return false;
    auto made = std::make_shared<bitmeadow::skia::Recorder::Impl>();
    made->recorder = context->makeRecorder();
    if (!made->recorder) {
        context.reset();
        return false;
    }
    recorder = std::move(made);
    device = backend.fDevice;
    return true;
}

// Whether the queue has finished everything. `close` then retires the device,
// whose images the page has released.
extern "C" EMSCRIPTEN_KEEPALIVE int pollDrawing(int close) {
    if (!context)
        return 1;
    context->checkAsyncWorkCompletion();
    if (context->hasUnfinishedGpuWork())
        return 0;
    if (close) {
        // An image that outlived its frame still holds what it was made with.
        recorder->recorder.reset();
        recorder.reset();
        context.reset();
        device = nullptr;
    }
    return 1;
}

std::shared_ptr<bitmeadow::skia::Recorder::Impl> currentRecorder() { return recorder; }

WGPUDevice currentDevice() { return device.Get(); }

bool submitRecording() {
    if (!context)
        return false;
    auto recording = recorder->recorder->snap();
    if (!recording)
        return false;
    InsertRecordingInfo info;
    info.fRecording = recording.get();
    return context->insertRecording(info) == InsertStatus::kSuccess && context->submit();
}

void discardRecording() {
    if (recorder)
        recorder->recorder->snap();
}

void freeUnusedResources() {
    if (!context)
        return;
    recorder->recorder->freeGpuResources();
    context->freeGpuResources();
}
} // namespace web
