// Graphite device, recorder, submission, image decoding and readback.

#include "DrawingPriv.hpp"
#include "PipelineStorage.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <atomic>
#include <cstdlib>
#include <cstring>
#include <limits>
#include <memory>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

#if !defined(__APPLE__)
#include <vulkan/vulkan_core.h>
#endif

#include "include/codec/SkCodec.h"
#include "include/codec/SkEncodedImageFormat.h"

#include "modules/svg/include/SkSVGDOM.h"
#include "modules/svg/include/SkSVGSVG.h"
#if defined(__APPLE__)
#include "include/ports/SkFontMgr_mac_ct.h"
#elif defined(__ANDROID__)
#include "include/ports/SkFontMgr_android.h"
#include "include/ports/SkFontScanner_FreeType.h"
#elif defined(_WIN32)
#include "include/ports/SkTypeface_win.h"
#else
#include "include/ports/SkFontMgr_fontconfig.h"
#include "include/ports/SkFontScanner_FreeType.h"
#endif
#include "include/core/SkFont.h"
#include "include/core/SkFontMgr.h"
#include "include/core/SkFontStyle.h"
#include "include/core/SkStream.h"

#include "include/core/SkBitmap.h"
#include "include/core/SkCanvas.h"
#include "include/core/SkColor.h"
#include "include/core/SkColorSpace.h"
#include "include/core/SkData.h"
#include "include/core/SkImage.h"
#include "include/core/SkImageInfo.h"
#include "include/core/SkPaint.h"
#include "include/core/SkPixmap.h"
#include "include/core/SkRect.h"
#include "include/core/SkRefCnt.h"
#include "include/core/SkSamplingOptions.h"
#include "include/core/SkSize.h"
#include "include/core/SkString.h"
#include "include/core/SkSurface.h"
#include "include/gpu/graphite/BackendSemaphore.h"
#include "include/gpu/graphite/BackendTexture.h"
#include "include/gpu/graphite/Image.h"
#include "include/gpu/MutableTextureState.h"
#if !defined(__APPLE__)
#include "include/gpu/vk/VulkanMutableTextureState.h"
#endif
#include "include/private/SkGainmapInfo.h"
#include "include/private/SkJpegMetadataDecoder.h"
#include "include/gpu/graphite/Context.h"
#include "include/gpu/graphite/ContextOptions.h"
#include "include/gpu/graphite/Recorder.h"
#include "include/gpu/graphite/Recording.h"
#include "include/gpu/graphite/Surface.h"
#include "src/gpu/GpuTypesPriv.h"
#include "src/gpu/graphite/Image_Graphite.h"
#include "src/image/SkImage_Base.h"
#if defined(__linux__) && !defined(__ANDROID__)
#include "src/gpu/graphite/Caps.h"
#include "src/gpu/graphite/ContextPriv.h"
#include "src/gpu/graphite/RecorderPriv.h"
#include "src/gpu/graphite/RenderPassDesc.h"
#include "src/gpu/graphite/Texture.h"
#endif
#if defined(__APPLE__)
// The C++ half of Skia's Metal types: Metal objects cross as `CFTypeRef`, so
// this translation unit stays C++ rather than Objective-C++.
#include "include/gpu/graphite/mtl/MtlBackendContext.h"
#include "include/gpu/graphite/mtl/MtlGraphiteTypes_cpp.h"
#include "src/gpu/graphite/Caps.h"
#include "src/gpu/graphite/RecorderPriv.h"
#else
#include "include/gpu/graphite/vk/VulkanGraphiteContext.h"
#include "include/gpu/graphite/vk/VulkanGraphiteTypes.h"
#include "include/gpu/vk/VulkanBackendContext.h"
#include "include/gpu/vk/VulkanExtensions.h"
#include "include/gpu/vk/VulkanMemoryAllocator.h"
#include "include/gpu/vk/VulkanTypes.h"
#include "src/gpu/graphite/Surface_Graphite.h"
#include "src/gpu/graphite/vk/VulkanTexture.h"
#include "src/gpu/vk/VulkanInterface.h"
#include "src/gpu/vk/vulkanmemoryallocator/VulkanAMDMemoryAllocator.h"
#include "MemoryAccess.hpp"
#include "PassTimer.hpp"
#endif
#if defined(_WIN32)
#include "DawnPriv.hpp"
#include "include/gpu/graphite/dawn/DawnBackendContext.h"
#endif

namespace nucleus::skia {

namespace {

struct SubmissionCompletionState {
    struct TimingSample {
        uint64_t serial = 0;
        uint64_t elapsedNs = 0;
        SubmissionCallbackResult result = SubmissionCallbackResult::failed;
        bool valid = false;
        std::vector<RenderPassTime> passes;
    };

    static constexpr size_t kTimingCapacity = 256;
    std::atomic<uint64_t> completedSerial{0};
    std::atomic<uint64_t> callbackCount{0};
    std::atomic<uint64_t> successfulCallbackCount{0};
    std::atomic<uint64_t> failedCallbackCount{0};
    std::mutex mutex;
    std::array<TimingSample, kTimingCapacity> timings{};
    size_t nextTimingIndex = 0;
    size_t timingCount = 0;
    uint64_t droppedTimingCount = 0;
#if !defined(__APPLE__)
    // Set once, on the context's thread, before the submissions it times.
    std::shared_ptr<PassTimer> passTimer;
#endif
};

struct SubmissionCompletionToken {
    std::shared_ptr<SubmissionCompletionState> state;
    uint64_t serial;
    bool requestGpuTiming;
#if !defined(__APPLE__)
    /// Where the submission's passes are timed, while they are. The token
    /// keeps the timer until the GPU is done with it.
    std::shared_ptr<PassTimer> passTimer;
    uint32_t passSlot = 0;
#endif
};

void finishSubmission(
    std::unique_ptr<SubmissionCompletionToken> token,
    skgpu::CallbackResult result,
    uint64_t elapsedNs) {
    token->state->callbackCount.fetch_add(1, std::memory_order_relaxed);
    if (result == skgpu::CallbackResult::kSuccess) {
        token->state->successfulCallbackCount.fetch_add(
            1, std::memory_order_relaxed);
    } else {
        token->state->failedCallbackCount.fetch_add(
            1, std::memory_order_relaxed);
    }
    if (token->requestGpuTiming) {
        std::vector<RenderPassTime> passes;
#if !defined(__APPLE__)
        if (token->passTimer) {
            if (result == skgpu::CallbackResult::kSuccess) {
                passes = token->passTimer->take(token->passSlot);
            } else {
                token->passTimer->drop(token->passSlot);
            }
        }
#endif
        std::lock_guard<std::mutex> lock(token->state->mutex);
        auto &slot = token->state->timings[token->state->nextTimingIndex];
        if (slot.valid) {
            ++token->state->droppedTimingCount;
        } else {
            ++token->state->timingCount;
        }
        slot = {
            token->serial,
            elapsedNs,
            result == skgpu::CallbackResult::kSuccess
                ? SubmissionCallbackResult::success
                : SubmissionCallbackResult::failed,
            true,
            std::move(passes),
        };
        token->state->nextTimingIndex =
            (token->state->nextTimingIndex + 1)
            % SubmissionCompletionState::kTimingCapacity;
    }
    if (result != skgpu::CallbackResult::kSuccess) return;
    uint64_t completed =
        token->state->completedSerial.load(std::memory_order_relaxed);
    while (completed < token->serial &&
           !token->state->completedSerial.compare_exchange_weak(
               completed, token->serial,
               std::memory_order_release, std::memory_order_relaxed)) {}
}

void attachSubmissionCompletion(
    skgpu::graphite::InsertRecordingInfo &info,
    const std::shared_ptr<SubmissionCompletionState> &state,
    uint64_t serial,
    bool requestGpuTiming) {
    if (serial == 0) return;
    auto *token = new SubmissionCompletionToken{state, serial, requestGpuTiming};
    info.fFinishedContext = token;
#if !defined(__APPLE__)
    if (requestGpuTiming && state->passTimer) {
        if (const auto slot = state->passTimer->claim()) {
            token->passTimer = state->passTimer;
            token->passSlot = *slot;
        }
    }
#endif
    if (requestGpuTiming) {
        info.fGpuStatsFlags = skgpu::GpuStatsFlags::kElapsedTime;
        info.fFinishedWithStatsProc = [](
            skgpu::graphite::GpuFinishedContext context,
            skgpu::CallbackResult result, const skgpu::GpuStats &stats) noexcept {
            interopVoid([&] {
                finishSubmission(
                    std::unique_ptr<SubmissionCompletionToken>(
                        static_cast<SubmissionCompletionToken *>(context)),
                    result,
                    stats.elapsedTime);
            });
        };
    } else {
        info.fFinishedProc = [](
            skgpu::graphite::GpuFinishedContext context,
            skgpu::CallbackResult result) noexcept {
            interopVoid([&] {
                finishSubmission(
                    std::unique_ptr<SubmissionCompletionToken>(
                        static_cast<SubmissionCompletionToken *>(context)),
                    result,
                    0);
            });
        };
    }
}

RecordingInsertStatus recordingInsertStatus(
    skgpu::graphite::InsertStatus status) {
    switch (static_cast<skgpu::graphite::InsertStatus::V>(status)) {
        case skgpu::graphite::InsertStatus::kSuccess:
            return RecordingInsertStatus::success;
        case skgpu::graphite::InsertStatus::kInvalidRecording:
            return RecordingInsertStatus::invalidRecording;
        case skgpu::graphite::InsertStatus::kPromiseImageInstantiationFailed:
            return RecordingInsertStatus::promiseImageInstantiationFailed;
        case skgpu::graphite::InsertStatus::kAddCommandsFailed:
            return RecordingInsertStatus::addCommandsFailed;
        case skgpu::graphite::InsertStatus::kAsyncShaderCompilesFailed:
            return RecordingInsertStatus::asyncShaderCompilesFailed;
        case skgpu::graphite::InsertStatus::kOutOfOrderRecording:
            return RecordingInsertStatus::outOfOrderRecording;
    }
    return RecordingInsertStatus::notAttempted;
}

skgpu::graphite::InsertStatus::V graphiteInsertStatus(
    RecordingInsertStatus status) {
    switch (status) {
        case RecordingInsertStatus::success:
            return skgpu::graphite::InsertStatus::kSuccess;
        case RecordingInsertStatus::invalidRecording:
            return skgpu::graphite::InsertStatus::kInvalidRecording;
        case RecordingInsertStatus::promiseImageInstantiationFailed:
            return skgpu::graphite::InsertStatus::kPromiseImageInstantiationFailed;
        case RecordingInsertStatus::addCommandsFailed:
            return skgpu::graphite::InsertStatus::kAddCommandsFailed;
        case RecordingInsertStatus::asyncShaderCompilesFailed:
            return skgpu::graphite::InsertStatus::kAsyncShaderCompilesFailed;
        case RecordingInsertStatus::outOfOrderRecording:
            return skgpu::graphite::InsertStatus::kOutOfOrderRecording;
        case RecordingInsertStatus::notAttempted:
            return skgpu::graphite::InsertStatus::kSuccess;
    }
    return skgpu::graphite::InsertStatus::kSuccess;
}

SubmissionResult insertionResult(
    const skgpu::graphite::InsertStatus &status) {
    const auto mapped = recordingInsertStatus(status);
    const bool contextUsable =
        mapped == RecordingInsertStatus::success
        || mapped == RecordingInsertStatus::invalidRecording
        || mapped == RecordingInsertStatus::promiseImageInstantiationFailed;
    std::string diagnostic = status.message();
    if (diagnostic.empty() && mapped != RecordingInsertStatus::success) {
        switch (mapped) {
            case RecordingInsertStatus::invalidRecording:
                diagnostic = "Graphite rejected an invalid recording";
                break;
            case RecordingInsertStatus::promiseImageInstantiationFailed:
                diagnostic = "Graphite promise-image instantiation failed";
                break;
            case RecordingInsertStatus::addCommandsFailed:
                diagnostic = "Graphite command-buffer insertion failed";
                break;
            case RecordingInsertStatus::asyncShaderCompilesFailed:
                diagnostic = "Graphite asynchronous shader compilation failed";
                break;
            case RecordingInsertStatus::outOfOrderRecording:
                diagnostic = "Graphite rejected an out-of-order recording";
                break;
            case RecordingInsertStatus::notAttempted:
            case RecordingInsertStatus::success:
                break;
        }
    }
    return {
        mapped == RecordingInsertStatus::success
            ? Status::ok
            : Status::recordingFailed,
        mapped,
        contextUsable,
        std::move(diagnostic),
    };
}

SubmissionResult invalidSubmission(Status status, const char *diagnostic) {
    return {
        status,
        RecordingInsertStatus::notAttempted,
        true,
        diagnostic,
    };
}

#if !defined(__APPLE__)
skgpu::VulkanGetProc makeVulkanGetProc() {
    return [](const char *name, VkInstance instance, VkDevice device) -> PFN_vkVoidFunction {
        if (device != VK_NULL_HANDLE) {
            if (const auto timed = PassTimer::replacement(name)) return timed;
            if (const auto guarded = MemoryAccess::replacement(name)) return guarded;
            return vkGetDeviceProcAddr(device, name);
        }
        return vkGetInstanceProcAddr(instance, name);
    };
}
#endif

}  // namespace

// MARK: - Impl definitions

struct GraphiteContext::Impl {
    // Names the context in captures and submission reports.
    static inline std::atomic<uint64_t> nextID{1};
    const uint64_t id = nextID.fetch_add(1, std::memory_order_relaxed);
#if defined(_WIN32)
    // Declared first, so it is destroyed last: the Dawn device outlives the
    // context.
    std::shared_ptr<DawnDevice::Impl> dawn;
#endif
#if !defined(__APPLE__)
    // Declared first, so it is destroyed last: the device outlives the
    // context, its allocator, and its interface.
    std::shared_ptr<void> deviceOwner;
    skgpu::VulkanExtensions extensions;
    sk_sp<skgpu::VulkanInterface> interface;
    sk_sp<skgpu::VulkanMemoryAllocator> allocator;
#endif
    // Declared before the context, so they outlive the callback that counts
    // into them.
    struct OnDemandPipelines {
        std::atomic<uint64_t> count{0};
        std::atomic<uint64_t> warmed{0};
        std::mutex lock;
        std::vector<std::string> labels;
    } onDemandPipelines;
    // Declared before the context, which reads and writes it while it lives.
    std::unique_ptr<FilePipelineStorage> pipelineStorage;
    // Set by the driver's report to Skia or by a fault fixture, and never
    // cleared. Declared before the context, whose device-lost callback sets
    // it.
    std::atomic<bool> deviceLost{false};
    // Declared before the context: an insertion that fails halfway leaves the
    // context holding commands that write into the pass timer's queries.
    std::shared_ptr<SubmissionCompletionState> submissionCompletion =
        std::make_shared<SubmissionCompletionState>();
    std::unique_ptr<skgpu::graphite::Context> context;
    // The status an insertion fails with, armed by a fault fixture;
    // `notAttempted` while none is. `passingInsertions` succeed before it.
    std::atomic<int32_t> failingInsertion{
        static_cast<int32_t>(RecordingInsertStatus::notAttempted)};
    std::atomic<uint32_t> passingInsertions{0};
#if !defined(__APPLE__)
    // What the context was made on, for the pass timer. Null for a context
    // that is not on Vulkan.
    PassTimer::Context passes{id};
    VkInstance instance = VK_NULL_HANDLE;
    VkPhysicalDevice physicalDevice = VK_NULL_HANDLE;
    VkDevice device = VK_NULL_HANDLE;
    uint32_t queueFamily = 0;
    // Images the foreign queue family lends, each returned by every
    // submission whose recording acquired it. Only the thread that records
    // and submits reaches it.
    std::vector<std::weak_ptr<Image::Impl>> lentImages;
#endif
};

struct Recording::Impl {
    // Keep the recorder and its device alive past the recording.
    std::shared_ptr<Recorder::Impl> recorder;
    std::unique_ptr<skgpu::graphite::Recording> recording;
#if !defined(__APPLE__)
    std::unique_ptr<PassTimer::Bindings> bindings;
    // The borrowed images its submission leaves as fragment shaders sample
    // them.
    std::vector<skgpu::graphite::BackendTexture> sampledNext;
#endif
};

#if !defined(__APPLE__)
namespace {

/// Return every lent image to the foreign queue family in GENERAL layout,
/// after the commands just inserted and before they are submitted. Graphite
/// records a barrier only for an image the recording acquired.
void returnLentImages(GraphiteContext::Impl &impl) {
    std::erase_if(impl.lentImages, [&](const std::weak_ptr<Image::Impl> &lent) {
        const auto image = lent.lock();
        if (!image) return true;
        impl.context->setMutableState(
            image->lentTexture, skgpu::MutableTextureStates::MakeVulkan(
                VK_IMAGE_LAYOUT_GENERAL, image->lender));
        return false;
    });
}

/// Leave every image `recording` names as fragment shaders sample it, after
/// the commands just inserted and before they are submitted. The barrier
/// holds for every later submission to the queue. Returns false where one
/// could not be recorded.
bool leaveSampled(GraphiteContext::Impl &impl, const Recording::Impl &recording) {
    const auto sampled = skgpu::MutableTextureStates::MakeVulkan(
        VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, impl.queueFamily);
    return std::ranges::all_of(recording.sampledNext, [&](const auto &texture) {
        return impl.context->setMutableState(texture, sampled);
    });
}

/// The commands just inserted can be neither completed nor taken back.
SubmissionResult unfinishedSubmission() {
    return {
        Status::submitFailed,
        RecordingInsertStatus::success,
        false,
        "Graphite could not hand over an image the recording drew",
    };
}

}  // namespace
#endif

namespace {

bool isLost(const GraphiteContext::Impl &impl) {
#if defined(_WIN32)
    // Dawn accepts and drops what a lost device is given, so Graphite never
    // learns of the loss.
    if (impl.dawn && impl.dawn->lost.load(std::memory_order_relaxed)) return true;
#endif
    return impl.deviceLost.load(std::memory_order_relaxed) || impl.context->isDeviceLost();
}

SubmissionResult lostSubmission() {
    return {
        Status::deviceLost,
        RecordingInsertStatus::notAttempted,
        false,
        "the render device is lost",
    };
}

/// Insert `info`'s recording, unless the device is lost or a fault fixture
/// armed this insertion to fail: Skia's simulated status then fails it on
/// its real path. Skia does not simulate an out-of-order recording, so that
/// failure happens here and finishes the attached completion once, as Skia
/// would.
SubmissionResult insert(
    GraphiteContext::Impl &impl, skgpu::graphite::InsertRecordingInfo &info,
    const Recording::Impl &recording) {
    // A recording that is never inserted finishes its completion here, once,
    // as Skia finishes one it refuses.
    auto finishFailed = [&] {
        if (info.fFinishedWithStatsProc != nullptr) {
            info.fFinishedWithStatsProc(
                info.fFinishedContext, skgpu::CallbackResult::kFailed, skgpu::GpuStats{});
        } else if (info.fFinishedProc != nullptr) {
            info.fFinishedProc(info.fFinishedContext, skgpu::CallbackResult::kFailed);
        }
    };
    if (isLost(impl)) {
        finishFailed();
        return lostSubmission();
    }
    // Only the context's thread inserts, so the count needs no exchange.
    auto armed = RecordingInsertStatus::notAttempted;
    if (const uint32_t passing = impl.passingInsertions.load(std::memory_order_relaxed)) {
        impl.passingInsertions.store(passing - 1, std::memory_order_relaxed);
    } else {
        armed = static_cast<RecordingInsertStatus>(impl.failingInsertion.exchange(
            static_cast<int32_t>(RecordingInsertStatus::notAttempted),
            std::memory_order_relaxed));
    }
    if (armed == RecordingInsertStatus::outOfOrderRecording) {
        finishFailed();
        return insertionResult(skgpu::graphite::InsertStatus(
            skgpu::graphite::InsertStatus::kOutOfOrderRecording,
            "Simulating out-of-order recording failure"));
    }
    if (armed != RecordingInsertStatus::notAttempted) {
        info.fSimulatedStatus = graphiteInsertStatus(armed);
    }
#if !defined(__APPLE__)
    // The insertion records the passes, and a failed one frees the token.
    std::optional<PassTimer::Recording> timing;
    const auto *token = static_cast<SubmissionCompletionToken *>(info.fFinishedContext);
    if (impl.passes.begin || (token && token->passTimer)) {
        timing.emplace(impl.passes, token ? token->serial : 0,
                       token ? token->passTimer.get() : nullptr, token ? token->passSlot : 0,
                       impl.device, recording.bindings.get());
    }
#endif
    return insertionResult(impl.context->insertRecording(info));
}

/// Submit what `inserted` put on the queue. A failed submission on a lost
/// device reports the loss.
SubmissionResult submitInserted(
    GraphiteContext::Impl &impl, SubmissionResult inserted, const char *diagnostic) {
    if (impl.context->submit(skgpu::graphite::SyncToCpu::kNo)) return inserted;
    if (isLost(impl)) return lostSubmission();
    return invalidSubmission(Status::submitFailed, diagnostic);
}

/// Set while a warm-up recorder snaps on this thread: its compiles warm the
/// cache rather than hold up a frame.
thread_local bool warmingPipelines = false;

/// Count every pipeline Graphite compiles for a recording other than a
/// warm-up: each one is a compile a frame waited on.
void countOnDemandPipelines(
    skgpu::graphite::ContextOptions &options, GraphiteContext::Impl &impl) {
    options.fPipelineCallbackContext = &impl.onDemandPipelines;
    options.fPipelineCachingCallback =
        [](void *context, skgpu::graphite::ContextOptions::PipelineCacheOp op,
           const std::string &label, uint32_t, bool, sk_sp<SkData>) {
            if (op != skgpu::graphite::ContextOptions::PipelineCacheOp::kAddingPipeline) return;
            auto &pipelines = *static_cast<GraphiteContext::Impl::OnDemandPipelines *>(context);
            if (warmingPipelines) {
                pipelines.warmed.fetch_add(1, std::memory_order_relaxed);
                return;
            }
            pipelines.count.fetch_add(1, std::memory_order_relaxed);
            std::lock_guard<std::mutex> guard(pipelines.lock);
            // A bounded backlog: the reader takes them each frame.
            if (pipelines.labels.size() < 256) pipelines.labels.push_back(label);
        };
}

}  // namespace

#if defined(_WIN32)
std::shared_ptr<DawnDevice::Impl> Recorder::Impl::dawn() const { return context->dawn; }
#endif

struct ColorSpace::Impl {
    sk_sp<SkColorSpace> space;
};

// MARK: - Image

bool RasterImage::readPixelsRGBA(
    std::span<uint8_t> destination [[clang::noescape]],
    int32_t rowBytes) const noexcept {
    return interopOr(false, [&] {
        if (!isValid() || destination.empty()) return false;
        SkImageInfo info = SkImageInfo::Make(
            impl_->image->width(), impl_->image->height(),
            kRGBA_8888_SkColorType, kPremul_SkAlphaType, workingColorSpace());
        const size_t stride =
            rowBytes > 0 ? static_cast<size_t>(rowBytes) : info.minRowBytes();
        if (destination.size() < stride * static_cast<size_t>(info.height())) return false;
        return impl_->image->readPixels(
            nullptr, info, destination.data(), stride, 0, 0);
    });
}

bool RasterImage::hasGainmap() const noexcept {
    return isValid() && impl_->gainmap != nullptr;
}

uint64_t RasterImage::pixelStorageBytes() const noexcept {
    return interopOr(uint64_t{0}, [&]() -> uint64_t {
        SkPixmap pixels;
        if (!isValid() || !impl_->image->peekPixels(&pixels)) return 0;
        const auto base = pixels.computeByteSize();
        if (base == SIZE_MAX) return 0;
        if (!impl_->gainmap) return base;
        if (!impl_->gainmap->peekPixels(&pixels)) return 0;
        const auto gain = pixels.computeByteSize();
        return gain > SIZE_MAX - base ? 0 : base + gain;
    });
}

bool RasterImage::readPixelsExtendedSRGB(
    std::span<float> destination [[clang::noescape]],
    int32_t rowFloats) const noexcept {
    return interopOr(false, [&] {
        if (!isValid() || destination.empty()) return false;
        const SkImageInfo info = SkImageInfo::Make(
            impl_->image->width(), impl_->image->height(),
            kRGBA_F32_SkColorType, kUnpremul_SkAlphaType, workingColorSpace());
        const size_t stride = sizeof(float) *
            (rowFloats > 0 ? static_cast<size_t>(rowFloats)
                           : static_cast<size_t>(info.width()) * 4);
        if (destination.size() * sizeof(float) < stride * static_cast<size_t>(info.height())) {
            return false;
        }
        return impl_->image->readPixels(nullptr, info, destination.data(), stride, 0, 0);
    });
}

Image Image::withColorSpace(const ColorSpace &space) const noexcept {
    return interopOr(Image(nullptr), [&] {
        if (!isValid() || !space.isValid()) return Image(nullptr);
        auto impl = std::make_shared<Impl>();
        impl->owner = impl_->owner;
        impl->image = impl_->image->reinterpretColorSpace(
            GraphiteInternalAccess::get(space)->space);
        if (!impl->image) return Image(nullptr);
        impl->alpha = impl_->alpha;
        return Image(std::move(impl));
    });
}

Image Image::withAlpha(ImageAlpha alpha) const noexcept {
    return interopOr(Image(nullptr), [&] {
        if (!isValid()) return Image(nullptr);
        if (alpha == impl_->alpha || impl_->image->isOpaque()
            || as_IB(impl_->image)->type() != SkImage_Base::Type::kGraphite) {
            return Image(impl_);
        }
        // Skia offers a view in another color space but none with another
        // alpha type.
        const auto *source =
            static_cast<const skgpu::graphite::Image *>(impl_->image.get());
        auto impl = std::make_shared<Impl>();
        impl->owner = impl_->owner;
        skgpu::graphite::TextureProxyView view = source->textureProxyView();
        SkAlphaType type = kUnpremul_SkAlphaType;
        if (alpha == ImageAlpha::premultiplied) type = kPremul_SkAlphaType;
        if (alpha == ImageAlpha::ignored) {
            // As Skia wraps a texture of unknown alpha.
            type = kOpaque_SkAlphaType;
            view = view.makeSwizzle(skgpu::Swizzle::RGB1());
        }
        impl->image = sk_make_sp<skgpu::graphite::Image>(
            std::move(view), source->imageInfo().colorInfo().makeAlphaType(type));
        impl->alpha = alpha;
        return Image(std::move(impl));
    });
}

// MARK: - ColorSpace

ColorSpace::ColorSpace() noexcept = default;
ColorSpace::ColorSpace(std::shared_ptr<Impl> impl) noexcept : impl_(std::move(impl)) {}
bool ColorSpace::isValid() const noexcept { return impl_ && impl_->space != nullptr; }

namespace {
ColorSpace wrapColorSpace(sk_sp<SkColorSpace> space) {
    if (!space) return ColorSpace();
    auto impl = std::make_shared<ColorSpace::Impl>();
    impl->space = std::move(space);
    return ColorSpace(std::move(impl));
}
}  // namespace

ColorSpace makeColorSpace(
    TransferKind transfer, std::span<const float> parameters [[clang::noescape]],
    std::span<const float> primaries [[clang::noescape]]) noexcept {
    return interopOr(ColorSpace(), [&] {
        if (primaries.size() != 8) return ColorSpace();
        skcms_TransferFunction function{};
        switch (transfer) {
            case TransferKind::parametric:
                if (parameters.size() != 7) return ColorSpace();
                function = {parameters[0], parameters[1], parameters[2], parameters[3],
                            parameters[4], parameters[5], parameters[6]};
                if (!skcms_TransferFunction_isSRGBish(&function)) return ColorSpace();
                break;
            case TransferKind::perceptualQuantizer:
                if (parameters.size() != 1 || !(parameters[0] > 0)) return ColorSpace();
                skcms_TransferFunction_makePQ(&function, parameters[0]);
                break;
            case TransferKind::hybridLogGamma:
                if (parameters.size() != 3 || !(parameters[0] > 0) || !(parameters[1] > 0) ||
                    !(parameters[2] > 0)) {
                    return ColorSpace();
                }
                skcms_TransferFunction_makeHLG(
                    &function, parameters[0], parameters[1], parameters[2]);
                break;
            default:
                return ColorSpace();
        }
        const SkColorSpacePrimaries xy{primaries[0], primaries[1], primaries[2], primaries[3],
                                       primaries[4], primaries[5], primaries[6], primaries[7]};
        skcms_Matrix3x3 toXYZD50;
        if (!xy.toXYZD50(&toXYZD50)) return ColorSpace();
        return wrapColorSpace(SkColorSpace::MakeRGB(function, toXYZD50));
    });
}

bool ColorSpace::copyCalibration(std::span<float> values [[clang::noescape]]) const noexcept {
    return interopOr(false, [&] {
        skcms_Matrix3x3 matrix;
        if (values.size() != 16 || !isValid() || !impl_->space->toXYZD50(&matrix)) return false;
        skcms_TransferFunction fn;
        impl_->space->transferFn(&fn);
        const float coefficients[] = {fn.g, fn.a, fn.b, fn.c, fn.d, fn.e, fn.f};
        for (int i = 0; i < 7; ++i) values[i] = coefficients[i];
        for (int i = 0; i < 9; ++i) values[i + 7] = matrix.vals[i / 3][i % 3];
        return true;
    });
}

ColorSpace makeCalibratedRGB(std::span<const float> values [[clang::noescape]]) noexcept {
    return interopOr(ColorSpace(), [&] {
        if (values.size() != 16) return ColorSpace();
        const skcms_TransferFunction fn = {
            values[0], values[1], values[2], values[3], values[4], values[5], values[6]};
        skcms_Matrix3x3 matrix;
        for (int i = 0; i < 9; ++i) matrix.vals[i / 3][i % 3] = values[i + 7];
        return wrapColorSpace(SkColorSpace::MakeRGB(fn, matrix));
    });
}

ColorSpace makeColorSpaceFromICC(std::span<const uint8_t> profile [[clang::noescape]]) noexcept {
    return interopOr(ColorSpace(), [&] {
        skcms_ICCProfile parsed;
        if (profile.empty() || !skcms_Parse(profile.data(), profile.size(), &parsed) ||
            parsed.data_color_space != skcms_Signature_RGB) {
            return ColorSpace();
        }
        return wrapColorSpace(SkColorSpace::Make(parsed));
    });
}

namespace {

constexpr uint64_t kMaximumEncodedBytes = 64ull * 1024ull * 1024ull;
RasterDecodeResult decodeResult(
    RasterDecodeStatus status,
    RasterImage image = RasterImage()) {
    return RasterDecodeResult{
        .image = std::move(image),
        .status = status,
    };
}

} // namespace

RasterImage makeRasterImageRGBAHalf(
    int32_t width, int32_t height,
    std::span<const uint16_t> pixels [[clang::noescape]]) noexcept {
    return interopOr(RasterImage(nullptr), [&] {
        if (validateRasterDimensions(width, height) != RasterDecodeStatus::success
            || pixels.empty()) {
            return RasterImage(nullptr);
        }
        SkImageInfo info = SkImageInfo::Make(
            width, height, kRGBA_F16_SkColorType, kOpaque_SkAlphaType, workingColorSpace());
        if (pixels.size_bytes() < info.computeMinByteSize()) return RasterImage(nullptr);
        SkPixmap pixmap(info, pixels.data(), info.minRowBytes());
        auto impl = std::make_shared<RasterImage::Impl>();
        impl->image = SkImages::RasterFromPixmapCopy(pixmap);
        return RasterImage(std::move(impl));
    });
}

namespace {

RasterImage wrapRasterImage(sk_sp<SkImage> image) {
    if (!image) return RasterImage(nullptr);
    auto impl = std::make_shared<RasterImage::Impl>();
    impl->image = std::move(image);
    return RasterImage(std::move(impl));
}

// Decode target: the working space, at the depth the source needs.
//
// An untagged file (most PNGs, every icon theme) is sRGB and decodes to
// RGBA8888, as does any other eight-bit sRGB source. A source tagged with
// another colour space by its ICC profile or CICP chunk, or with more than
// eight bits a channel, decodes to half-float extended sRGB: the codec
// converts it into the working space once, keeping colours outside the sRGB
// gamut and the extra precision. The colour space is always stated: an
// unstated one is "unmanaged" to Skia, which would skip every conversion,
// the linear downscale below included.
SkImageInfo decodeInfo(const SkCodec &codec, int32_t width, int32_t height) {
    const SkImageInfo source = codec.getInfo();
    const bool deep = source.colorType() == kRGBA_F16_SkColorType;
    const bool tagged = source.colorSpace() != nullptr && !source.colorSpace()->isSRGB();
    return source.makeWH(width, height)
        .makeColorType(deep || tagged ? kRGBA_F16_SkColorType : kRGBA_8888_SkColorType)
        .makeColorSpace(workingColorSpace());
}

// Resample an image to `info`'s size through a raster surface.
//
// A surface draw rather than `SkImage::scalePixels`, because scalePixels does
// not colour-manage: handed an sRGB source and a linear destination it moves the
// values across unconverted, which defeats the whole point of the halving below.
sk_sp<SkImage> resampleThroughSurface(const sk_sp<SkImage> &source, const SkImageInfo &info) {
    sk_sp<SkSurface> surface = SkSurfaces::Raster(info);
    if (!surface) return nullptr;
    SkPaint paint;
    paint.setBlendMode(SkBlendMode::kSrc);
    surface->getCanvas()->drawImageRect(
        source, SkRect::MakeIWH(info.width(), info.height()),
        SkSamplingOptions(SkFilterMode::kLinear), &paint);
    return surface->makeImageSnapshot();
}

// Downscale in *linear* space, by repeated halving.
//
// Two independent things are being got right here. Image bytes are sRGB-encoded,
// so averaging them directly darkens and muddies the result — most visibly on
// exactly the small icons this path exists to serve. And a single large
// downscale step aliases badly: a linear or cubic filter reads a fixed handful
// of taps regardless of the ratio, so shrinking 64x in one step samples a few
// source pixels and discards the rest. Halving until the last step is within 2x
// means every source pixel contributes to the result.
sk_sp<SkImage> linearDownscale(const sk_sp<SkImage> &source, int32_t width, int32_t height) {
    SkImageInfo linearInfo = SkImageInfo::Make(
        source->width(), source->height(), kRGBA_F16_SkColorType, kPremul_SkAlphaType,
        SkColorSpace::MakeSRGBLinear());

    // Convert to linear *first*, at full size and with no resampling.
    //
    // This step is the whole trick, and it is not optional: Skia filters in the
    // source image's colour space and converts to the destination's afterwards.
    // A linear destination therefore buys nothing on its own — the averaging has
    // already happened in sRGB by the time the conversion runs. Only a source
    // that is already linear makes the filtering linear.
    sk_sp<SkImage> current = resampleThroughSurface(source, linearInfo);
    if (!current) return nullptr;

    while (current->width() / 2 > width || current->height() / 2 > height) {
        int32_t nextWidth = std::max(width, current->width() / 2);
        int32_t nextHeight = std::max(height, current->height() / 2);
        current = resampleThroughSurface(current, linearInfo.makeWH(nextWidth, nextHeight));
        if (!current) return nullptr;
    }

    // The final step lands on the target size and encodes back to the
    // working space, at the source's depth.
    return resampleThroughSurface(
        current,
        SkImageInfo::Make(width, height, source->colorType(), kPremul_SkAlphaType,
                          workingColorSpace()));
}

}  // namespace

namespace {

// SVG is identified by content, not by extension. Icon themes ship `.svg` files
// that are really PNGs and `.png` files that are really SVGs often enough that
// trusting the name produces a blank icon for no visible reason. The reference
// sniffs the same way and for the same reason.
bool looksLikeSvg(const sk_sp<SkData> &data) {
    constexpr size_t kSniffBytes = 256;
    const char *bytes = reinterpret_cast<const char *>(data->bytes());
    size_t length = std::min(data->size(), kSniffBytes);
    // An XML declaration, a doctype, or a comment can precede the root element,
    // so search the window rather than testing the prefix.
    for (size_t i = 0; i + 4 <= length; ++i) {
        if (bytes[i] == '<' && (bytes[i + 1] == 's' || bytes[i + 1] == 'S') &&
            (bytes[i + 2] == 'v' || bytes[i + 2] == 'V') &&
            (bytes[i + 3] == 'g' || bytes[i + 3] == 'G')) {
            return true;
        }
    }
    return false;
}

// One platform font manager, for <text> inside SVG documents. Without it Skia
// renders SVG text as nothing at all, silently. Most icons are pure shapes, but
// a logo or a wallpaper is exactly where text shows up.
sk_sp<SkFontMgr> svgFontManager() {
#if defined(__APPLE__)
    static sk_sp<SkFontMgr> manager = SkFontMgr_New_CoreText(nullptr);
#elif defined(__ANDROID__)
    static sk_sp<SkFontMgr> manager =
        SkFontMgr_New_Android(nullptr, SkFontScanner_Make_FreeType());
#elif defined(_WIN32)
    static sk_sp<SkFontMgr> manager = SkFontMgr_New_DirectWrite();
#else
    static sk_sp<SkFontMgr> manager =
        SkFontMgr_New_FontConfig(nullptr, SkFontScanner_Make_FreeType());
#endif
    return manager;
}

// The face a text sample draws in: the platform's default. On Windows that
// is the interface font by name, as text layout asks for it, because
// DirectWrite's nameless default is whatever its fallback offers, which can
// be nothing.
sk_sp<SkTypeface> sampleTypeface() {
    const sk_sp<SkFontMgr> manager = svgFontManager();
#if defined(_WIN32)
    for (const char *family : {"Segoe UI", "Arial"}) {
        if (auto face = manager->matchFamilyStyle(family, SkFontStyle())) return face;
    }
#endif
    return manager->legacyMakeTypeface(nullptr, SkFontStyle());
}

// Rasterize an SVG at the size it will be drawn.
//
// This is where decode bounds stop being an optimization and become
// correctness: rasterizing at the wrong size and rescaling throws away the one
// advantage a vector has.
RasterImage rasterizeSvg(
    const sk_sp<SkData> &data, int32_t maxWidth, int32_t maxHeight) {
    auto stream = SkMemoryStream::Make(data);
    sk_sp<SkSVGDOM> dom = SkSVGDOM::Builder()
                              .setFontManager(svgFontManager())
                              .make(*stream);
    if (!dom) return RasterImage(nullptr);

    // The document's own size, when it states one in absolute units. Relative
    // units ("100%") resolve to zero here, which is the document saying it will
    // take whatever it is given.
    SkSize intrinsic = dom->containerSize();

    float width = 0;
    float height = 0;
    if (intrinsic.width() > 0 && intrinsic.height() > 0) {
        // Fit the document's aspect ratio inside the required target box,
        // matching how a bitmap of the same shape is bounded.
        float scale = std::min(static_cast<float>(maxWidth) / intrinsic.width(),
                               static_cast<float>(maxHeight) / intrinsic.height());
        width = intrinsic.width() * scale;
        height = intrinsic.height() * scale;
    } else {
        width = static_cast<float>(maxWidth);
        height = static_cast<float>(maxHeight);
    }

    int32_t pixelWidth = std::max(1, static_cast<int32_t>(std::lround(width)));
    int32_t pixelHeight = std::max(1, static_cast<int32_t>(std::lround(height)));

    SkImageInfo info = SkImageInfo::Make(pixelWidth, pixelHeight, kRGBA_8888_SkColorType,
                                         kPremul_SkAlphaType, workingColorSpace());
    sk_sp<SkSurface> surface = SkSurfaces::Raster(info);
    if (!surface) return RasterImage(nullptr);
    // Transparent, not opaque: an icon is a shape on whatever is behind it.
    surface->getCanvas()->clear(SK_ColorTRANSPARENT);

    if (intrinsic.width() > 0 && intrinsic.height() > 0) {
        // A document sized in absolute units has a fixed viewport, and
        // `setContainerSize` cannot move it — so scaling the canvas is the only
        // thing that scales the drawing. Setting the container size alone
        // renders the document at 1:1 and crops it to the surface, which looks
        // right for any art that happens to fill its viewport and wrong for
        // everything else.
        surface->getCanvas()->scale(width / intrinsic.width(), height / intrinsic.height());
        dom->setContainerSize(intrinsic);
    } else {
        // Relative units resolve against whatever viewport they are given, so
        // here the container size is the whole mechanism.
        dom->setContainerSize(SkSize::Make(width, height));
    }
    dom->render(surface->getCanvas());
    return wrapRasterImage(surface->makeImageSnapshot());
}

}  // namespace

namespace {

EncodedImageMetadata probeEncodedData(const sk_sp<SkData> &data) {
    if (!data || data->isEmpty()) {
        return EncodedImageMetadata{
            .status = RasterDecodeStatus::unreadableInput,
        };
    }
    if (data->size() > kMaximumEncodedBytes) {
        return EncodedImageMetadata{
            .status = RasterDecodeStatus::limitExceeded,
        };
    }
    if (looksLikeSvg(data)) {
        return EncodedImageMetadata{
            .isVector = true,
            .status = RasterDecodeStatus::success,
        };
    }
    std::unique_ptr<SkCodec> codec = SkCodec::MakeFromData(data);
    if (!codec) {
        return EncodedImageMetadata{
            .status = RasterDecodeStatus::unsupportedFormat,
        };
    }
    const SkISize size = codec->dimensions();
    const RasterDecodeStatus dimensions =
        validateRasterDimensions(size.width(), size.height());
    if (dimensions != RasterDecodeStatus::success) {
        return EncodedImageMetadata{
            .status = dimensions,
        };
    }
    return EncodedImageMetadata{
        .width = size.width(),
        .height = size.height(),
        .isVector = false,
        .status = RasterDecodeStatus::success,
    };
}

// Decode the gain map a JPEG carries (Ultra HDR, ISO 21496-1, or Apple's)
// beside its base image, scaled as the base was. A gain map is coefficients,
// not colours, so it decodes without colour management. An image whose gain
// map is missing or unreadable keeps its base alone, as an SDR image.
void attachGainmap(const sk_sp<SkData> &data, float scale, RasterImage &raster) {
    std::unique_ptr<SkJpegMetadataDecoder> metadata = SkJpegMetadataDecoder::Make(data);
    if (!metadata || !metadata->mightHaveGainmapImage()) return;
    sk_sp<SkData> encoded;
    SkGainmapInfo info;
    if (!metadata->findGainmapImage(data, encoded, info) || !encoded) return;
    std::unique_ptr<SkCodec> codec = SkCodec::MakeFromData(std::move(encoded));
    if (!codec) return;
    const SkISize size = scale < 1 ? codec->getScaledDimensions(scale) : codec->dimensions();
    if (validateRasterDimensions(size.width(), size.height(), 4) != RasterDecodeStatus::success) {
        return;
    }
    const SkColorType type = codec->getInfo().colorType() == kGray_8_SkColorType
        ? kGray_8_SkColorType : kRGBA_8888_SkColorType;
    SkBitmap bitmap;
    if (!bitmap.tryAllocPixels(SkImageInfo::Make(size, type, kOpaque_SkAlphaType))) return;
    if (codec->getPixels(bitmap.pixmap()) != SkCodec::kSuccess) return;
    bitmap.setImmutable();
    RasterImage::Impl *impl = GraphiteInternalAccess::get(raster);
    impl->gainmap = SkImages::RasterFromBitmap(bitmap);
    impl->gainmapInfo = info;
}

// Success owns decoded pixels. No deferred decode reaches the render call.
RasterDecodeResult decodeEncodedData(
    sk_sp<SkData> data, int32_t maxWidth, int32_t maxHeight) {
    if (!data || data->isEmpty()) {
        return decodeResult(RasterDecodeStatus::unreadableInput);
    }
    if (data->size() > kMaximumEncodedBytes) {
        return decodeResult(RasterDecodeStatus::limitExceeded);
    }
    const RasterDecodeStatus targetStatus =
        validateRasterDimensions(maxWidth, maxHeight);
    if (targetStatus != RasterDecodeStatus::success) {
        return decodeResult(targetStatus);
    }

    // SVG has its own path: there is nothing to decode, only something to draw,
    // and it must be drawn at the size it will be shown.
    if (looksLikeSvg(data)) {
        RasterImage image = rasterizeSvg(data, maxWidth, maxHeight);
        return image.isValid()
            ? decodeResult(RasterDecodeStatus::success, std::move(image))
            : decodeResult(RasterDecodeStatus::decodeFailure);
    }

    std::unique_ptr<SkCodec> codec = SkCodec::MakeFromData(data);
    if (!codec) {
        return decodeResult(RasterDecodeStatus::unsupportedFormat);
    }
    const bool jpeg = codec->getEncodedFormat() == SkEncodedImageFormat::kJPEG;

    SkISize full = codec->dimensions();
    if (full.isEmpty()) {
        return decodeResult(RasterDecodeStatus::invalidDimensions);
    }
    float scale = std::min(static_cast<float>(maxWidth) / static_cast<float>(full.width()),
                           static_cast<float>(maxHeight) / static_cast<float>(full.height()));

    // Already inside the box. Enlarging to fill it would burn memory to blur.
    // Half-float sources take eight bytes a pixel.
    const uint64_t decodedBytesPerPixel = decodeInfo(*codec, 1, 1).bytesPerPixel();
    if (scale >= 1.0f) {
        const RasterDecodeStatus dimensions =
            validateRasterDimensions(full.width(), full.height(), decodedBytesPerPixel);
        if (dimensions != RasterDecodeStatus::success) {
            return decodeResult(dimensions);
        }
        SkBitmap bitmap;
        if (!bitmap.tryAllocPixels(decodeInfo(*codec, full.width(), full.height()))) {
            return decodeResult(RasterDecodeStatus::decodeFailure);
        }
        if (codec->getPixels(bitmap.pixmap()) != SkCodec::kSuccess) {
            return decodeResult(RasterDecodeStatus::decodeFailure);
        }
        bitmap.setImmutable();
        RasterImage image =
            wrapRasterImage(SkImages::RasterFromBitmap(bitmap));
        if (jpeg && image.isValid()) attachGainmap(data, 1, image);
        return image.isValid()
            ? decodeResult(RasterDecodeStatus::success, std::move(image))
            : decodeResult(RasterDecodeStatus::decodeFailure);
    }

    // Ask the codec what it can decode natively — JPEG scales during the DCT,
    // which is both faster and better than decoding full and resampling. The
    // answer is never smaller than asked for, so a resample may still follow.
    SkISize decoded = codec->getScaledDimensions(scale);
    const bool needsLinearResample =
        decoded.width() > std::max(
            1,
            static_cast<int32_t>(std::lround(full.width() * scale)))
        || decoded.height() > std::max(
            1,
            static_cast<int32_t>(std::lround(full.height() * scale)));
    const RasterDecodeStatus dimensions =
        validateRasterDimensions(
            decoded.width(),
            decoded.height(),
            needsLinearResample ? 8 : decodedBytesPerPixel);
    if (dimensions != RasterDecodeStatus::success) {
        return decodeResult(dimensions);
    }
    SkBitmap bitmap;
    if (!bitmap.tryAllocPixels(decodeInfo(*codec, decoded.width(), decoded.height()))) {
        return decodeResult(RasterDecodeStatus::decodeFailure);
    }
    if (codec->getPixels(bitmap.pixmap()) != SkCodec::kSuccess) {
        return decodeResult(RasterDecodeStatus::decodeFailure);
    }
    bitmap.setImmutable();

    sk_sp<SkImage> image = SkImages::RasterFromBitmap(bitmap);
    if (!image) {
        return decodeResult(RasterDecodeStatus::decodeFailure);
    }

    int32_t targetWidth = std::max(1, static_cast<int32_t>(std::lround(full.width() * scale)));
    int32_t targetHeight = std::max(1, static_cast<int32_t>(std::lround(full.height() * scale)));
    if (decoded.width() <= targetWidth && decoded.height() <= targetHeight) {
        RasterImage raster = wrapRasterImage(std::move(image));
        if (jpeg && raster.isValid()) attachGainmap(data, scale, raster);
        return raster.isValid()
            ? decodeResult(RasterDecodeStatus::success, std::move(raster))
            : decodeResult(RasterDecodeStatus::decodeFailure);
    }

    sk_sp<SkImage> resized = linearDownscale(image, targetWidth, targetHeight);
    if (!resized) {
        return decodeResult(RasterDecodeStatus::decodeFailure);
    }
    RasterImage raster = wrapRasterImage(std::move(resized));
    if (jpeg && raster.isValid()) attachGainmap(data, scale, raster);
    return raster.isValid()
        ? decodeResult(RasterDecodeStatus::success, std::move(raster))
        : decodeResult(RasterDecodeStatus::decodeFailure);
}

// A caller's bytes as Skia data for one call, without a copy. Probing and
// decoding read the data while they run and keep none of it: a decoded image
// owns its pixels. A reference that outlived the call would read the caller's
// memory after the caller may free it, so the process stops if one does.
class BorrowedData {
public:
    explicit BorrowedData(std::span<const uint8_t> bytes)
        : data_(SkData::MakeWithProc(bytes.data(), bytes.size(), didRelease, &released_)) {}
    BorrowedData(const BorrowedData &) = delete;
    BorrowedData &operator=(const BorrowedData &) = delete;
    ~BorrowedData() {
        const bool held = data_ != nullptr;
        data_.reset();
        if (held && !released_) std::abort();
    }
    const sk_sp<SkData> &data() const noexcept { return data_; }

private:
    static void didRelease(const void *, void *context) {
        *static_cast<bool *>(context) = true;
    }
    bool released_ = false;
    sk_sp<SkData> data_;
};

}  // namespace

EncodedImageMetadata probeEncodedImageFileDescriptor(
    int32_t fileDescriptor) noexcept {
    return interopOr(EncodedImageMetadata{}, [&] {
        struct stat metadata {};
        if (fileDescriptor < 0
            || fstat(fileDescriptor, &metadata) != 0
            || metadata.st_size <= 0) {
            return EncodedImageMetadata{
                .status = RasterDecodeStatus::unreadableInput,
            };
        }
        if (static_cast<uint64_t>(metadata.st_size) > kMaximumEncodedBytes) {
            return EncodedImageMetadata{
                .status = RasterDecodeStatus::limitExceeded,
            };
        }
        return probeEncodedData(SkData::MakeFromFD(fileDescriptor));
    });
}

EncodedImageMetadata probeEncodedImageMemory(
    std::span<const uint8_t> bytes [[clang::noescape]]) noexcept {
    return interopOr(EncodedImageMetadata{}, [&] {
        if (bytes.empty()) {
            return EncodedImageMetadata{
                .status = RasterDecodeStatus::unreadableInput,
            };
        }
        if (bytes.size() > kMaximumEncodedBytes) {
            return EncodedImageMetadata{
                .status = RasterDecodeStatus::limitExceeded,
            };
        }
        BorrowedData borrowed(bytes);
        return probeEncodedData(borrowed.data());
    });
}

RasterDecodeResult decodeEncodedImageFileDescriptor(
    int32_t fileDescriptor, int32_t maxWidth, int32_t maxHeight) noexcept {
    return interopOr(decodeResult(RasterDecodeStatus::decodeFailure), [&] {
        struct stat metadata {};
        if (fileDescriptor < 0
            || fstat(fileDescriptor, &metadata) != 0
            || metadata.st_size <= 0) {
            return decodeResult(RasterDecodeStatus::unreadableInput);
        }
        if (static_cast<uint64_t>(metadata.st_size) > kMaximumEncodedBytes) {
            return decodeResult(RasterDecodeStatus::limitExceeded);
        }
        return decodeEncodedData(
            SkData::MakeFromFD(fileDescriptor), maxWidth, maxHeight);
    });
}

RasterDecodeResult decodeEncodedImageMemory(
    std::span<const uint8_t> bytes [[clang::noescape]],
    int32_t maxWidth, int32_t maxHeight) noexcept {
    return interopOr(decodeResult(RasterDecodeStatus::decodeFailure), [&] {
        if (bytes.empty()) {
            return decodeResult(RasterDecodeStatus::unreadableInput);
        }
        if (bytes.size() > kMaximumEncodedBytes) {
            return decodeResult(RasterDecodeStatus::limitExceeded);
        }
        BorrowedData borrowed(bytes);
        return decodeEncodedData(borrowed.data(), maxWidth, maxHeight);
    });
}

void Canvas::drawTextSample(RectF dst, Color color, float alpha) const noexcept {
    interopVoid([&] {
        if (!isValid()) return;
        SkFont font(sampleTypeface(), 14);
        SkPaint paint;
        paint.setAntiAlias(true);
        paint.setColor4f(SkColor4f{color.r, color.g, color.b, color.a}, nullptr);
        impl_->canvas->save();
        impl_->canvas->translate(dst.x, dst.y);
        if (alpha < 1.0f) {
            SkPaint layerPaint;
            layerPaint.setAlphaf(std::clamp(alpha, 0.0f, 1.0f));
            impl_->canvas->saveLayer(nullptr, &layerPaint);
        }
        constexpr char sample[] = "Aa";
        impl_->canvas->drawSimpleText(
            sample, sizeof(sample) - 1, SkTextEncoding::kUTF8, 0, 14, font, paint);
        if (alpha < 1.0f) impl_->canvas->restore();
        impl_->canvas->restore();
    });
}

// MARK: - Surface


bool Surface::readPixelsRGBA(
    std::span<uint8_t> destination [[clang::noescape]],
    int32_t rowBytes) const noexcept {
    return interopOr(false, [&] {
        if (!isValid() || destination.empty()) return false;
        const SkImageInfo info = SkImageInfo::Make(
            impl_->surface->width(), impl_->surface->height(),
            kRGBA_8888_SkColorType, kPremul_SkAlphaType, workingColorSpace());
        const size_t stride = rowBytes > 0 ? static_cast<size_t>(rowBytes) : info.minRowBytes();
        if (destination.size() < stride * static_cast<size_t>(info.height())) return false;
        return impl_->surface->readPixels(
            info, destination.data(), stride, 0, 0);
    });
}

Surface makeRasterSurface(int32_t width, int32_t height) noexcept {
    return interopOr(Surface(nullptr), [&] {
        if (width <= 0 || height <= 0) return Surface(nullptr);
        const SkImageInfo info = SkImageInfo::Make(
            width, height, kRGBA_8888_SkColorType, kPremul_SkAlphaType, workingColorSpace());
        auto impl = std::make_shared<Surface::Impl>();
        impl->surface = SkSurfaces::Raster(info);
        if (!impl->surface) return Surface(nullptr);
        return Surface(std::move(impl));
    });
}

// MARK: - Recording

Recording::Recording(std::shared_ptr<Impl> impl) noexcept : impl_(std::move(impl)) {}
bool Recording::isValid() const noexcept { return impl_ && impl_->recording != nullptr; }

// MARK: - Recorder

#if defined(__linux__) && !defined(__ANDROID__)
bool Recorder::warmBackdropScratch() const noexcept {
    return interopOr(false, [&] {
        using namespace skgpu::graphite;
        if (!isValid()) return false;
        const auto* caps = impl_->recorder->priv().caps();
        const auto color = caps->getDefaultSampledTextureInfo(
            kRGBA_F16_SkColorType, skgpu::Mipmapped::kNo, skgpu::Protected::kNo,
            skgpu::Renderable::kYes);
        if (!color.isValid() || caps->avoidDepthMode()) return false;
        AttachmentDesc desc;
        desc.fFormat = caps->getDepthStencilFormat(DepthStencilFlags::kDepth);
        if (desc.fFormat == TextureFormat::kUnsupported) return false;
        const auto depth = caps->getDefaultAttachmentTextureInfo(
            desc, skgpu::Protected::kNo, Discardable::kYes);
        if (!depth.isValid()) return false;

        // Snap uses the frame recorder's scratch cache. RenderPassTask looks
        // up its shareable depth attachment on the context during insertion.
        // Let Graphite budget and evict both. No recording or GPU work.
        auto* scratch = impl_->recorder->priv().resourceProvider();
        auto* attachments = impl_->context->context->priv().resourceProvider();
        // Approximate backing rounds each axis separately. At the narrow
        // band transition the smaller passes still run alongside the taller
        // target. Cover three width classes with 1,089,536 bytes of texels
        // for RGBA16F and D16, independent of window and output count.
        auto prepare = [&](int width, int height) {
            const auto size = SkISize::Make(width, height);
            ResourceCache::ScratchResourceSet unavailable;
            auto first = scratch->findOrCreateScratchTexture(size, color, "Backdrop", unavailable);
            if (!first) return false;
            if (height == 16) {
                // Two small intermediates overlap in the separable blur.
                unavailable.add(first.get());
                if (!scratch->findOrCreateScratchTexture(size, color, "Backdrop", unavailable)) {
                    return false;
                }
            }
            return attachments->findOrCreateShareableTexture(
                caps->getDepthAttachmentDimensions(color, size), depth, "DepthStencilAttachment") != nullptr;
        };
        for (int width : {256, 512, 1024}) {
            if (!prepare(width, 16) || !prepare(width, 32)) return false;
        }
        return true;
    });
}
#endif

Surface Recorder::makeOffscreenSurface(
    int32_t width, int32_t height, ScanoutColorType scanoutColorType) const noexcept {
    return interopOr(Surface(nullptr), [&] {
        if (!isValid() || width <= 0 || height <= 0) return Surface(nullptr);
        SkColorType colorType = kRGBA_8888_SkColorType;
        switch (scanoutColorType) {
            case ScanoutColorType::bgra8: colorType = kBGRA_8888_SkColorType; break;
            case ScanoutColorType::rgba8: colorType = kRGBA_8888_SkColorType; break;
            case ScanoutColorType::bgra1010102: colorType = kBGRA_1010102_SkColorType; break;
            case ScanoutColorType::rgba1010102: colorType = kRGBA_1010102_SkColorType; break;
            case ScanoutColorType::rgbaF16: colorType = kRGBA_F16_SkColorType; break;
        }
        SkImageInfo info = SkImageInfo::Make(
            width, height, colorType, kPremul_SkAlphaType, workingColorSpace());
        sk_sp<SkSurface> surface = SkSurfaces::RenderTarget(impl_->recorder.get(), info);
        if (!surface) return Surface(nullptr);
        auto impl = std::make_shared<Surface::Impl>();
        impl->recorder = impl_;
        impl->surface = std::move(surface);
        return Surface(std::move(impl));
    });
}

#if defined(__APPLE__)
// The Skia color type a wrapped Metal texture is drawn and read as, from its
// `MTLPixelFormat`. A format outside this set has no wrapping.
static SkColorType skColorTypeForMetalPixelFormat(uint64_t pixelFormat) {
    switch (pixelFormat) {
        case 70:  // MTLPixelFormatRGBA8Unorm
            return kRGBA_8888_SkColorType;
        case 80:  // MTLPixelFormatBGRA8Unorm
            return kBGRA_8888_SkColorType;
        // Graphite reads both sRGB layouts as its one sRGB colour type, BGRA
        // through a swizzle; pairing either with a linear type is refused.
        case 71:  // MTLPixelFormatRGBA8Unorm_sRGB
        case 81:  // MTLPixelFormatBGRA8Unorm_sRGB
            return kSRGBA_8888_SkColorType;
        case 90:  // MTLPixelFormatRGB10A2Unorm
            return kRGBA_1010102_SkColorType;
        case 94:  // MTLPixelFormatBGR10A2Unorm
            return kBGRA_1010102_SkColorType;
        case 115:  // MTLPixelFormatRGBA16Float
            return kRGBA_F16_SkColorType;
        default:
            return kUnknown_SkColorType;
    }
}

static skgpu::graphite::BackendTexture metalBackendTexture(
    const MetalTextureDescriptor &desc) {
    if (desc.texture == nullptr || desc.width <= 0 || desc.height <= 0) return {};
    return skgpu::graphite::BackendTextures::MakeMetal(
        SkISize::Make(desc.width, desc.height), static_cast<CFTypeRef>(desc.texture));
}

Image Recorder::wrapBackendImage(const MetalTextureDescriptor &desc) const noexcept {
    return interopOr(Image(nullptr), [&] {
        if (!isValid()) return Image(nullptr);
        const skgpu::graphite::BackendTexture backend = metalBackendTexture(desc);
        if (!backend.isValid()) return Image(nullptr);
        const SkColorType colorType = skColorTypeForMetalPixelFormat(desc.pixelFormat);
        if (colorType == kUnknown_SkColorType) return Image(nullptr);
        const SkAlphaType alphaType =
            desc.hasAlpha ? kPremul_SkAlphaType : kOpaque_SkAlphaType;
        return wrapImage(
            SkImages::WrapTexture(
                impl_->recorder.get(), backend, colorType, alphaType, workingColorSpace()),
            impl_);
    });
}

Surface Recorder::wrapBackendSurface(const MetalTextureDescriptor &desc) const noexcept {
    return interopOr(Surface(nullptr), [&] {
        if (!isValid()) return Surface(nullptr);
        const skgpu::graphite::BackendTexture backend = metalBackendTexture(desc);
        if (!backend.isValid()) return Surface(nullptr);
        const SkColorType colorType = skColorTypeForMetalPixelFormat(desc.pixelFormat);
        if (colorType == kUnknown_SkColorType) return Surface(nullptr);
        auto impl = std::make_shared<Surface::Impl>();
        impl->recorder = impl_;
        impl->surface = SkSurfaces::WrapBackendTexture(
            impl_->recorder.get(), backend, colorType, workingColorSpace(),
            /*props=*/nullptr);
        if (!impl->surface) return Surface(nullptr);
        return Surface(std::move(impl));
    });
}
#else
// Graphite currently models Vulkan tiling as a binary optimal/linear choice.
// VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT is neither, but VulkanCaps classifies
// every non-optimal value as linear and consequently tests the image against
// the format's linear-tiling feature bits.  A modifier-backed image is GPU
// tiled and must use the optimal capability bucket for Graphite's bookkeeping;
// the VkImage itself retains its real modifier layout.
static VkImageTiling graphiteImageTiling(uint32_t tiling) {
    const auto vkTiling = static_cast<VkImageTiling>(tiling);
    return vkTiling == VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT
        ? VK_IMAGE_TILING_OPTIMAL
        : vkTiling;
}

static skgpu::VulkanYcbcrConversionInfo ycbcrConversion(const VulkanImageDescriptor &desc) {
    const auto model = static_cast<VkSamplerYcbcrModelConversion>(desc.ycbcrModel);
    if (model == VK_SAMPLER_YCBCR_MODEL_CONVERSION_RGB_IDENTITY) return {};
    return skgpu::VulkanYcbcrConversionInfo(
        static_cast<VkFormat>(desc.format), model,
        static_cast<VkSamplerYcbcrRange>(desc.ycbcrRange),
        static_cast<VkChromaLocation>(desc.xChromaOffset),
        static_cast<VkChromaLocation>(desc.yChromaOffset),
        static_cast<VkFilter>(desc.chromaFilter),
        /*forceExplicitReconstruction=*/VK_FALSE,
        /*components=*/{}, static_cast<VkFormatFeatureFlags>(desc.formatFeatures));
}

Image Recorder::wrapBackendImage(const VulkanImageDescriptor &desc) const noexcept {
    return interopOr(Image(nullptr), [&] {
    if (!isValid() || desc.image == nullptr || desc.width <= 0 || desc.height <= 0) {
        return Image(nullptr);
    }
    const skgpu::graphite::VulkanTextureInfo info(
        static_cast<VkSampleCountFlagBits>(desc.sampleCount == 0 ? 1u : desc.sampleCount),
        skgpu::Mipmapped::kNo,
        /*flags=*/0,
        static_cast<VkFormat>(desc.format),
        graphiteImageTiling(desc.imageTiling),
        static_cast<VkImageUsageFlags>(desc.imageUsageFlags),
        VK_SHARING_MODE_EXCLUSIVE,
        VK_IMAGE_ASPECT_COLOR_BIT,
        ycbcrConversion(desc));

    skgpu::VulkanAlloc alloc;
    alloc.fMemory = static_cast<VkDeviceMemory>(desc.memory);
    alloc.fOffset = 0;
    alloc.fSize = desc.allocSize;

    skgpu::graphite::BackendTexture backend = skgpu::graphite::BackendTextures::MakeVulkan(
        SkISize::Make(desc.width, desc.height), info,
        static_cast<VkImageLayout>(desc.imageLayout), desc.queueFamilyIndex,
        static_cast<VkImage>(desc.image), alloc);
    if (!backend.isValid()) return Image(nullptr);

    // Graphite forces RGB1 when alpha is unknown. kOpaque would assume the X
    // byte already contains 255, which XRGB clients need not write.
    const SkAlphaType alphaType = desc.alphaUndefined
        ? kUnknown_SkAlphaType
        : desc.hasAlpha ? kPremul_SkAlphaType : kOpaque_SkAlphaType;
    Image wrapped = wrapImage(
        SkImages::WrapTexture(impl_->recorder.get(), backend, alphaType, workingColorSpace()),
        impl_);
    // A recording that samples a lent image acquires it; the submission that
    // carries the recording returns it. Both read the backend texture's
    // state, which the wrapped image shares.
    if (wrapped.isValid() && (desc.queueFamilyIndex == VK_QUEUE_FAMILY_FOREIGN_EXT ||
                              desc.queueFamilyIndex == VK_QUEUE_FAMILY_EXTERNAL)) {
        GraphiteInternalAccess::get(wrapped)->lender = desc.queueFamilyIndex;
        GraphiteInternalAccess::get(wrapped)->lentTexture = backend;
        impl_->context->lentImages.push_back(GraphiteInternalAccess::shared(wrapped));
    }
    return wrapped;
    });
}

// The Skia color type a wrapped scanout image is composited/read as. Mirrors the
// channel order of the borrowed VkImage's format; unknown formats fall back to
// RGBA8888 (the offscreen default).
static SkColorType skColorTypeForVkFormat(uint32_t format) {
    switch (format) {
        case VK_FORMAT_B8G8R8A8_UNORM:
            return kBGRA_8888_SkColorType;
        case VK_FORMAT_R8G8B8A8_UNORM:
            return kRGBA_8888_SkColorType;
        // Graphite reads both sRGB layouts as its one sRGB colour type, BGRA
        // through a swizzle; pairing either with a linear type is refused.
        case VK_FORMAT_B8G8R8A8_SRGB:
        case VK_FORMAT_R8G8B8A8_SRGB:
            return kSRGBA_8888_SkColorType;
        case VK_FORMAT_A2B10G10R10_UNORM_PACK32:
            return kRGBA_1010102_SkColorType;
        case VK_FORMAT_A2R10G10B10_UNORM_PACK32:
            return kBGRA_1010102_SkColorType;
        case VK_FORMAT_R16G16B16A16_SFLOAT:
            return kRGBA_F16_SkColorType;
        default:
            return kRGBA_8888_SkColorType;
    }
}

Surface Recorder::wrapBackendSurface(const VulkanImageDescriptor &desc, void *owner,
                                     void (*releaseOwner)(void *)) const noexcept {
    std::unique_ptr<void, void (*)(void *)> held(owner, releaseOwner);
    return interopOr(Surface(nullptr), [&] {
    if (!isValid() || desc.image == nullptr || desc.width <= 0 || desc.height <= 0) {
        return Surface(nullptr);
    }
    const skgpu::graphite::VulkanTextureInfo info(
        static_cast<VkSampleCountFlagBits>(desc.sampleCount == 0 ? 1u : desc.sampleCount),
        skgpu::Mipmapped::kNo,
        /*flags=*/0,
        static_cast<VkFormat>(desc.format),
        graphiteImageTiling(desc.imageTiling),
        static_cast<VkImageUsageFlags>(desc.imageUsageFlags),
        VK_SHARING_MODE_EXCLUSIVE,
        VK_IMAGE_ASPECT_COLOR_BIT,
        skgpu::VulkanYcbcrConversionInfo{});

    skgpu::VulkanAlloc alloc;
    alloc.fMemory = static_cast<VkDeviceMemory>(desc.memory);
    alloc.fOffset = 0;
    alloc.fSize = desc.allocSize;

    skgpu::graphite::BackendTexture backend = skgpu::graphite::BackendTextures::MakeVulkan(
        SkISize::Make(desc.width, desc.height), info,
        static_cast<VkImageLayout>(desc.imageLayout), desc.queueFamilyIndex,
        static_cast<VkImage>(desc.image), alloc);
    if (!backend.isValid()) return Surface(nullptr);

    const SkColorType colorType = skColorTypeForVkFormat(desc.format);
    auto impl = std::make_shared<Surface::Impl>();
    impl->recorder = impl_;
    // Skia calls the release on failure too.
    const bool isHeld = held != nullptr;
    impl->surface = SkSurfaces::WrapBackendTexture(
        impl_->recorder.get(), backend, colorType, workingColorSpace(), /*props=*/nullptr,
        isHeld ? releaseOwner : nullptr, held.release());
    if (!impl->surface) return Surface(nullptr);
    impl->borrowed = std::move(backend);
    return Surface(std::move(impl));
    });
}

#endif

Recording Recorder::snapRecording() const noexcept {
    return interopOr(Recording(nullptr), [&] {
        if (!isValid()) return Recording(nullptr);
        auto impl = std::make_shared<Recording::Impl>();
        impl->recorder = impl_;
        warmingPipelines = impl_->warmsPipelines;
        impl->recording = impl_->recorder->snap();
        warmingPipelines = false;
        return Recording(std::move(impl));
    });
}

void Recorder::freeUnusedResources() const noexcept {
    interopOr(0, [&] {
        if (isValid()) impl_->recorder->freeGpuResources();
        return 0;
    });
}

uint64_t Recording::bindAttachment(FrameAttachment role, const Surface &surface) const noexcept {
#if defined(__APPLE__)
    return 0;
#else
    return interopOr(uint64_t{0}, [&]() -> uint64_t {
        if (!isValid() || role == FrameAttachment::unknown || role > FrameAttachment::retained) return 0;
        auto *source = GraphiteInternalAccess::get(surface);
        if (!source || !source->surface || !source->recorder ||
            source->recorder->context != impl_->recorder->context) return 0;
        auto &context = *impl_->recorder->context;
        if (!context.device || (!context.passes.begin && !context.submissionCompletion->passTimer)) return 0;
        // Snap has instantiated normal targets. Never instantiate a lazy
        // proxy for diagnostics. Only the Vulkan backend has VulkanTexture.
        auto *base = asSB(source->surface.get());
        if (base->type() != SkSurface_Base::Type::kGraphite) return 0;
        auto *proxy = static_cast<skgpu::graphite::Surface *>(base)->target().proxy();
        if (!proxy || proxy->textureInfo().backend() != skgpu::BackendApi::kVulkan ||
            !proxy->isInstantiated()) return 0;
        auto *texture = static_cast<const skgpu::graphite::VulkanTexture *>(proxy->texture());
        auto *view = texture->getImageView(skgpu::graphite::VulkanImageView::Usage::kAttachment);
        if (!view) return 0;
        if (!impl_->bindings) impl_->bindings = std::make_unique<PassTimer::Bindings>();
        static std::atomic<uint64_t> next{1};
        if (!source->resource) source->resource = next.fetch_add(1, std::memory_order_relaxed);
        (*impl_->bindings)[static_cast<uint32_t>(role) - 1] = {view->imageView(), role, source->resource};
        return source->resource;
    });
#endif
}

bool Recording::leaveSampled(const Surface &surface) const noexcept {
#if defined(__APPLE__)
    return false;
#else
    return interopOr(false, [&] {
        const auto *source = GraphiteInternalAccess::get(surface);
        if (!isValid() || !source || !source->borrowed.isValid()) return false;
        impl_->sampledNext.push_back(source->borrowed);
        return true;
    });
#endif
}

// MARK: - GraphiteContext

GraphiteContext::GraphiteContext(std::shared_ptr<Impl> impl) noexcept : impl_(std::move(impl)) {}
bool GraphiteContext::isValid() const noexcept { return impl_ && impl_->context != nullptr; }

uint64_t GraphiteContext::onDemandPipelineCount() const noexcept {
    return impl_ ? impl_->onDemandPipelines.count.load(std::memory_order_relaxed) : 0;
}

uint64_t GraphiteContext::warmedPipelineCount() const noexcept {
    return impl_ ? impl_->onDemandPipelines.warmed.load(std::memory_order_relaxed) : 0;
}

uint64_t GraphiteContext::loadedPipelineCacheBytes() const noexcept {
#if defined(_WIN32)
    if (impl_ && impl_->dawn) return impl_->dawn->pipelines.loadedBytes();
#endif
    return impl_ && impl_->pipelineStorage ? impl_->pipelineStorage->loaded : 0;
}

void GraphiteContext::syncPipelineData() const noexcept {
#if defined(_WIN32)
    // Graphite keeps no pipeline cache on Dawn, which caches its own.
    if (impl_ && impl_->dawn) {
        interopOr(0, [&] {
            impl_->dawn->pipelines.sync();
            return 0;
        });
        return;
    }
#endif
    if (!impl_ || !impl_->context || !impl_->pipelineStorage) return;
    interopOr(0, [&] {
        impl_->context->syncPipelineData();
        return 0;
    });
}

void GraphiteContext::freeUnusedResources() const noexcept {
    if (!impl_ || !impl_->context) return;
    interopOr(0, [&] {
        impl_->context->freeGpuResources();
        return 0;
    });
}

std::vector<std::string> GraphiteContext::takeOnDemandPipelineLabels() const noexcept {
    if (!impl_) return {};
    return interopOr(std::vector<std::string>{}, [&] {
        std::lock_guard<std::mutex> guard(impl_->onDemandPipelines.lock);
        return std::exchange(impl_->onDemandPipelines.labels, {});
    });
}

Recorder GraphiteContext::makeRecorder() const noexcept {
    return interopOr(Recorder(nullptr), [&] {
        if (!isValid()) return Recorder(nullptr);
        skgpu::graphite::RecorderOptions options;
        auto recorder = impl_->context->makeRecorder(options);
        if (!recorder) return Recorder(nullptr);
        auto impl = std::make_shared<Recorder::Impl>();
        impl->context = impl_;
        impl->recorder = std::move(recorder);
        return Recorder(std::move(impl));
    });
}

Recorder GraphiteContext::makePipelineWarmupRecorder() const noexcept {
    Recorder recorder = makeRecorder();
    if (recorder.isValid()) GraphiteInternalAccess::get(recorder)->warmsPipelines = true;
    return recorder;
}

SubmissionResult GraphiteContext::submitAsync(
    const Recording &recording, uint64_t submissionSerial,
    bool requestGpuTiming) const noexcept {
    return interopOr(SubmissionResult{
        .status = Status::submitFailed,
        .contextUsable = false,
    }, [&] {
    if (!isValid() || submissionSerial == 0) {
        return invalidSubmission(
            Status::invalidArgument,
            "submitAsync requires a valid context and nonzero serial");
    }
    Recording::Impl *rec = GraphiteInternalAccess::get(recording);
    if (!rec || !rec->recording) {
        return invalidSubmission(
            Status::invalidArgument,
            "submitAsync requires one valid recording");
    }

    skgpu::graphite::InsertRecordingInfo info;
    info.fRecording = rec->recording.get();
    attachSubmissionCompletion(
        info, impl_->submissionCompletion, submissionSerial, requestGpuTiming);
    auto result = insert(*impl_, info, *rec);
    if (!result.isOk()) return result;
#if !defined(__APPLE__)
    returnLentImages(*impl_);
    if (!leaveSampled(*impl_, *rec)) return unfinishedSubmission();
#endif
    return submitInserted(
        *impl_, std::move(result), "Graphite rejected the queued asynchronous submission");
    });
}

void GraphiteContext::failInsertion(
    RecordingInsertStatus status, uint32_t passing) const noexcept {
    if (!isValid()) return;
    impl_->passingInsertions.store(passing, std::memory_order_relaxed);
    impl_->failingInsertion.store(static_cast<int32_t>(status), std::memory_order_relaxed);
}

void GraphiteContext::reset() noexcept { impl_.reset(); }

bool GraphiteContext::isDeviceLost() const noexcept {
    return isValid() && isLost(*impl_);
}

void GraphiteContext::loseDevice() const noexcept {
    if (!isValid()) return;
    impl_->deviceLost.store(true, std::memory_order_relaxed);
#if defined(_WIN32)
    if (impl_->dawn) DawnDevice(impl_->dawn).loseDevice();
#endif
}

#if defined(__APPLE__)
SubmissionResult GraphiteContext::submitWaitingOnEvents(
    const Recording &recording,
    std::span<const MetalEventWait> waits [[clang::noescape]],
    uint64_t submissionSerial) const noexcept {
    return interopOr(SubmissionResult{
        .status = Status::submitFailed,
        .contextUsable = false,
    }, [&] {
    if (!isValid() || submissionSerial == 0) {
        return invalidSubmission(
            Status::invalidArgument,
            "event submission requires a valid context and nonzero serial");
    }
    Recording::Impl *rec = GraphiteInternalAccess::get(recording);
    if (!rec || !rec->recording) {
        return invalidSubmission(
            Status::invalidArgument,
            "event submission requires one valid recording");
    }

    std::vector<skgpu::graphite::BackendSemaphore> semaphores;
    semaphores.reserve(waits.size());
    for (const MetalEventWait &wait : waits) {
        if (wait.event == nullptr) continue;
        semaphores.push_back(skgpu::graphite::BackendSemaphores::MakeMetal(
            static_cast<CFTypeRef>(wait.event), wait.value));
    }
    skgpu::graphite::InsertRecordingInfo info;
    info.fRecording = rec->recording.get();
    info.fNumWaitSemaphores = semaphores.size();
    info.fWaitSemaphores = semaphores.data();
    attachSubmissionCompletion(
        info, impl_->submissionCompletion, submissionSerial, false);
    auto result = insert(*impl_, info, *rec);
    if (!result.isOk()) return result;
    return submitInserted(
        *impl_, std::move(result), "Graphite rejected the queued event submission");
    });
}
#endif

#if !defined(__APPLE__)
SubmissionResult GraphiteContext::submitWithSemaphores(
    const Recording &recording,
    std::span<const SemaphoreHandle> waitSemaphores [[clang::noescape]],
    SemaphoreHandle signalSemaphore,
    uint64_t submissionSerial, bool requestGpuTiming) const noexcept {
    return interopOr(SubmissionResult{
        .status = Status::submitFailed,
        .contextUsable = false,
    }, [&] {
    if (!isValid()) {
        return invalidSubmission(
            Status::invalidArgument,
            "semaphore submission requires a valid context");
    }
    Recording::Impl *rec = GraphiteInternalAccess::get(recording);
    if (!rec || !rec->recording) {
        return invalidSubmission(
            Status::invalidArgument,
            "semaphore submission requires one valid recording");
    }

    std::vector<skgpu::graphite::BackendSemaphore> waits;
    waits.reserve(waitSemaphores.size());
    for (SemaphoreHandle waitSemaphore : waitSemaphores) {
        if (waitSemaphore != 0) waits.push_back(
            skgpu::graphite::BackendSemaphores::MakeVulkan(
                reinterpret_cast<VkSemaphore>(waitSemaphore)));
    }
    skgpu::graphite::InsertRecordingInfo info;
    info.fRecording = rec->recording.get();
    info.fNumWaitSemaphores = waits.size();
    info.fWaitSemaphores = waits.data();
    skgpu::graphite::BackendSemaphore signal;
    if (signalSemaphore != 0) {
        signal = skgpu::graphite::BackendSemaphores::MakeVulkan(
            reinterpret_cast<VkSemaphore>(signalSemaphore));
        info.fNumSignalSemaphores = 1;
        info.fSignalSemaphores = &signal;
    }
    attachSubmissionCompletion(
        info, impl_->submissionCompletion, submissionSerial, requestGpuTiming);
    auto result = insert(*impl_, info, *rec);
    if (!result.isOk()) return result;
    returnLentImages(*impl_);
    if (!leaveSampled(*impl_, *rec)) return unfinishedSubmission();
    return submitInserted(
        *impl_, std::move(result), "Graphite rejected the queued semaphore submission");
    });
}

SubmissionResult GraphiteContext::submitTransitioningTarget(
    const Surface &targetSurface, const Recording &recording,
    std::span<const SemaphoreHandle> waitSemaphores [[clang::noescape]],
    SemaphoreHandle signalSemaphore, uint32_t finalLayout, uint32_t queueFamily,
    uint64_t submissionSerial, bool requestGpuTiming) const noexcept {
    return interopOr(SubmissionResult{
        .status = Status::submitFailed,
        .contextUsable = false,
    }, [&] {
    if (!isValid()) {
        return invalidSubmission(
            Status::submitFailed,
            "present submission requires a valid context");
    }
    Recording::Impl *rec = GraphiteInternalAccess::get(recording);
    if (!rec || !rec->recording) {
        return invalidSubmission(
            Status::invalidArgument,
            "present submission requires one valid recording");
    }
    Surface::Impl *surf = GraphiteInternalAccess::get(targetSurface);
    if (!surf || !surf->surface) {
        return invalidSubmission(
            Status::invalidArgument,
            "present submission requires a valid target surface");
    }

    skgpu::graphite::InsertRecordingInfo info;
    info.fRecording = rec->recording.get();

    // The swapchain acquire semaphore gates the GPU work; the present-wait
    // semaphore is signaled when it completes. BackendSemaphore wraps the borrowed
    // VkSemaphore handles (Skia never owns them).
    std::vector<skgpu::graphite::BackendSemaphore> waits;
    skgpu::graphite::BackendSemaphore signalSem;
    waits.reserve(waitSemaphores.size());
    for (SemaphoreHandle waitSemaphore : waitSemaphores) {
        if (waitSemaphore != 0) waits.push_back(
            skgpu::graphite::BackendSemaphores::MakeVulkan(
                reinterpret_cast<VkSemaphore>(waitSemaphore)));
    }
    info.fNumWaitSemaphores = waits.size();
    info.fWaitSemaphores = waits.data();
    if (signalSemaphore != 0) {
        signalSem = skgpu::graphite::BackendSemaphores::MakeVulkan(
            reinterpret_cast<VkSemaphore>(signalSemaphore));
        info.fNumSignalSemaphores = 1;
        info.fSignalSemaphores = &signalSem;
    }

    // Transition the image to its consumer's layout on `queueFamily` as part
    // of this submit, so it is ready when the signal semaphore fires.
    skgpu::MutableTextureState finalState = skgpu::MutableTextureStates::MakeVulkan(
        static_cast<VkImageLayout>(finalLayout), queueFamily);
    info.fTargetSurface = surf->surface.get();
    info.fTargetTextureState = &finalState;
    attachSubmissionCompletion(
        info, impl_->submissionCompletion, submissionSerial, requestGpuTiming);

    auto result = insert(*impl_, info, *rec);
    if (!result.isOk()) return result;
    returnLentImages(*impl_);
    if (!leaveSampled(*impl_, *rec)) return unfinishedSubmission();
    // Async: do NOT sync to CPU — the image's consumer orders against the
    // signal semaphore, so a CPU stall here would only hurt frame pacing.
    return submitInserted(
        *impl_, std::move(result), "Graphite rejected the queued present submission");
    });
}

#endif

uint64_t GraphiteContext::pollCompletedSubmissionSerial() const noexcept {
    return interopOr(uint64_t{0}, [&] {
        if (!isValid()) return uint64_t{0};
        impl_->context->checkAsyncWorkCompletion();
        return impl_->submissionCompletion->completedSerial.load(std::memory_order_acquire);
    });
}

uint64_t GraphiteContext::takeCompletedSubmissionGpuElapsedNs(
    uint64_t submissionSerial) const noexcept {
    return interopOr(uint64_t{0}, [&] {
    if (!isValid() || submissionSerial == 0) return uint64_t{0};
    impl_->context->checkAsyncWorkCompletion();
    auto &state = *impl_->submissionCompletion;
    std::lock_guard<std::mutex> lock(state.mutex);
    for (auto &sample : state.timings) {
        if (!sample.valid || sample.serial != submissionSerial) continue;
        const uint64_t elapsed = sample.elapsedNs;
        sample.valid = false;
        --state.timingCount;
#if defined(_WIN32)
        if (impl_->dawn) return impl_->dawn->nanoseconds(elapsed);
#endif
        return elapsed;
    }
    return uint64_t{0};
    });
}

uint64_t GraphiteContext::contextID() const noexcept {
    return impl_ ? impl_->id : 0;
}

bool GraphiteContext::observesRenderPasses() const noexcept {
#if defined(__APPLE__)
    return false;
#else
    return impl_ && (impl_->passes.begin || impl_->submissionCompletion->passTimer);
#endif
}

bool GraphiteContext::labelRenderPasses() const noexcept {
#if defined(__APPLE__)
    return false;
#else
    return impl_ && impl_->passes.label(impl_->instance);
#endif
}

bool GraphiteContext::timeRenderPasses() const noexcept {
    return interopOr(false, [&] {
#if defined(__APPLE__)
        return false;
#else
        if (!isValid() || impl_->device == VK_NULL_HANDLE) return false;
        auto &timer = impl_->submissionCompletion->passTimer;
        if (!timer) {
            timer = PassTimer::make(
                impl_->instance, impl_->physicalDevice, impl_->device, impl_->queueFamily);
        }
        return timer != nullptr;
#endif
    });
}

size_t GraphiteContext::completedSubmissionPassTimes(
    uint64_t submissionSerial,
    std::span<RenderPassTime> destination [[clang::noescape]]) const noexcept {
    return interopOr(size_t{0}, [&] {
        if (!isValid() || submissionSerial == 0) return size_t{0};
        impl_->context->checkAsyncWorkCompletion();
        auto &state = *impl_->submissionCompletion;
        std::lock_guard<std::mutex> lock(state.mutex);
        for (const auto &sample : state.timings) {
            if (!sample.valid || sample.serial != submissionSerial) continue;
            std::copy_n(
                sample.passes.begin(), std::min(sample.passes.size(), destination.size()),
                destination.begin());
            return sample.passes.size();
        }
        return size_t{0};
    });
}

size_t GraphiteContext::completedSubmissionTimingCount() const noexcept {
    return interopOr(size_t{0}, [&] {
        if (!isValid()) return size_t{0};
        impl_->context->checkAsyncWorkCompletion();
        auto &state = *impl_->submissionCompletion;
        std::lock_guard<std::mutex> lock(state.mutex);
        return state.timingCount;
    });
}

uint64_t GraphiteContext::droppedSubmissionTimingCount() const noexcept {
    return interopOr(uint64_t{0}, [&] {
        if (!isValid()) return uint64_t{0};
        impl_->context->checkAsyncWorkCompletion();
        auto &state = *impl_->submissionCompletion;
        std::lock_guard<std::mutex> lock(state.mutex);
        return state.droppedTimingCount;
    });
}

uint64_t GraphiteContext::submissionCallbackCount() const noexcept {
    return interopOr(uint64_t{0}, [&] {
        if (!isValid()) return uint64_t{0};
        impl_->context->checkAsyncWorkCompletion();
        return impl_->submissionCompletion->callbackCount.load(
            std::memory_order_relaxed);
    });
}

uint64_t GraphiteContext::successfulSubmissionCallbackCount() const noexcept {
    return interopOr(uint64_t{0}, [&] {
        if (!isValid()) return uint64_t{0};
        impl_->context->checkAsyncWorkCompletion();
        return impl_->submissionCompletion->successfulCallbackCount.load(
            std::memory_order_relaxed);
    });
}

uint64_t GraphiteContext::failedSubmissionCallbackCount() const noexcept {
    return interopOr(uint64_t{0}, [&] {
        if (!isValid()) return uint64_t{0};
        impl_->context->checkAsyncWorkCompletion();
        return impl_->submissionCompletion->failedCallbackCount.load(
            std::memory_order_relaxed);
    });
}

struct ReadbackResult {
    std::atomic<bool> done{false};
    int32_t width = 0;
    int32_t height = 0;
    std::unique_ptr<const SkImage::AsyncReadResult> result;
};

struct SurfaceReadback::Impl {
    // The mapped result dies before its context. Only the result enters
    // the callback, so pending work cannot retain its own context.
    std::shared_ptr<GraphiteContext::Impl> context;
    std::shared_ptr<ReadbackResult> state;
};

SurfaceReadback::SurfaceReadback(std::shared_ptr<Impl> impl) noexcept
    : impl_(std::move(impl)) {}

bool SurfaceReadback::isValid() const noexcept { return impl_ != nullptr; }

bool SurfaceReadback::isComplete() const noexcept {
    return impl_ && impl_->state->done.load(std::memory_order_acquire);
}

size_t SurfaceReadback::rowBytes() const noexcept {
    return interopOr(size_t{0}, [&]() -> size_t {
        if (!isComplete() || !impl_->state->result || impl_->state->result->count() < 1) return 0;
        return impl_->state->result->rowBytes(0);
    });
}

std::span<const uint8_t> SurfaceReadback::rows() const noexcept {
    return interopOr(std::span<const uint8_t>{}, [&]() -> std::span<const uint8_t> {
        const size_t stride = rowBytes();
        if (!stride || impl_->state->width <= 0 || impl_->state->height <= 0) return {};
        const size_t tight = static_cast<size_t>(impl_->state->width) * 4;
        const size_t height = static_cast<size_t>(impl_->state->height);
        if (stride < tight || height > std::numeric_limits<size_t>::max() / stride) return {};
        const auto *data = static_cast<const uint8_t *>(impl_->state->result->data(0));
        if (!data) return {};
        return {data, (height - 1) * stride + tight};
    });
}

Status SurfaceReadback::copyPixels(
    std::span<uint8_t> destination [[clang::noescape]],
    int32_t rowBytes) const noexcept {
    return interopOr(Status::submitFailed, [&] {
    if (!isComplete() || destination.empty()) return Status::invalidArgument;
    if (impl_->state->width <= 0 || impl_->state->height <= 0) {
        return Status::invalidArgument;
    }
    const size_t width = static_cast<size_t>(impl_->state->width);
    const size_t height = static_cast<size_t>(impl_->state->height);
    if (width > std::numeric_limits<size_t>::max() / 4) {
        return Status::invalidArgument;
    }
    const size_t tightStride = width * 4;
    const size_t stride = rowBytes > 0
        ? static_cast<size_t>(rowBytes) : tightStride;
    if (stride < tightStride || height > std::numeric_limits<size_t>::max() / stride ||
        destination.size() < stride * height) {
        return Status::invalidArgument;
    }
    const auto source = rows();
    if (source.empty()) return Status::submitFailed;
    const auto *src = source.data();
    const size_t srcStride = this->rowBytes();
    for (int y = 0; y < impl_->state->height; ++y) {
        std::memcpy(destination.data() + static_cast<size_t>(y) * stride,
                    src + static_cast<size_t>(y) * srcStride,
                    tightStride);
    }
    return Status::ok;
    });
}

namespace {
SurfaceReadback beginSurfaceReadback(
    const std::shared_ptr<GraphiteContext::Impl> &ownerContext,
    const Surface &surface,
    SkColorType colorType,
    int32_t x = 0,
    int32_t y = 0,
    int32_t requestedWidth = 0,
    int32_t requestedHeight = 0) {
    auto *context = ownerContext ? ownerContext->context.get() : nullptr;
    if (!context) return SurfaceReadback(nullptr);
    Surface::Impl *s = GraphiteInternalAccess::get(surface);
    if (s == nullptr || !s->surface) return SurfaceReadback(nullptr);

    const int surfaceWidth = s->surface->width();
    const int surfaceHeight = s->surface->height();
    const int w = requestedWidth > 0 ? requestedWidth : surfaceWidth;
    const int h = requestedHeight > 0 ? requestedHeight : surfaceHeight;
    if (surfaceWidth <= 0 || surfaceHeight <= 0 || x < 0 || y < 0 ||
        w <= 0 || h <= 0 || x > surfaceWidth - w || y > surfaceHeight - h) {
        return SurfaceReadback(nullptr);
    }
    const SkImageInfo info = SkImageInfo::Make(
        w, h, colorType, kPremul_SkAlphaType, workingColorSpace());
    auto state = std::make_shared<ReadbackResult>();
    state->width = w;
    state->height = h;
    auto *box = new std::shared_ptr<ReadbackResult>(state);
    auto callback = [](SkImage::ReadPixelsContext context,
                       std::unique_ptr<const SkImage::AsyncReadResult> result) noexcept {
        interopVoid([&] {
            std::unique_ptr<std::shared_ptr<ReadbackResult>> owner(
                static_cast<std::shared_ptr<ReadbackResult> *>(context));
            // One callback publishes once. Readers acquire done before
            // borrowing immutable rows, including on worker threads.
            (*owner)->result = std::move(result);
            (*owner)->done.store(true, std::memory_order_release);
        });
    };
    context->asyncRescaleAndReadPixels(
        s->surface.get(), info, SkIRect::MakeXYWH(x, y, w, h),
        SkImage::RescaleGamma::kSrc, SkImage::RescaleMode::kNearest,
        callback, box);
    if (!context->submit(skgpu::graphite::SyncToCpu::kNo)) {
        return SurfaceReadback(nullptr);
    }
    return SurfaceReadback(std::make_shared<SurfaceReadback::Impl>(ownerContext, std::move(state)));
}
}  // namespace

SurfaceReadback GraphiteContext::beginSurfaceReadbackRGBA(
    const Surface &surface) const noexcept {
    return interopOr(SurfaceReadback(nullptr), [&] {
        return beginSurfaceReadback(
            impl_,
            surface,
            kRGBA_8888_SkColorType);
    });
}

SurfaceReadback GraphiteContext::beginSurfaceReadbackBGRA(
    const Surface &surface) const noexcept {
    return interopOr(SurfaceReadback(nullptr), [&] {
        return beginSurfaceReadback(
            impl_,
            surface,
            kBGRA_8888_SkColorType);
    });
}

SurfaceReadback GraphiteContext::beginSurfaceReadbackBGRARegion(
    const Surface &surface, int32_t x, int32_t y,
    int32_t width, int32_t height) const noexcept {
    return interopOr(SurfaceReadback(nullptr), [&] {
        return beginSurfaceReadback(
            impl_,
            surface,
            kBGRA_8888_SkColorType,
            x, y, width, height);
    });
}

// MARK: - Context factory

#if defined(__APPLE__)
GraphiteContext makeGraphiteMetalContext(
    const MetalContextDescriptor &descriptor) noexcept {
    return interopOr(GraphiteContext(nullptr), [&] {
        if (descriptor.device == nullptr || descriptor.queue == nullptr) {
            return GraphiteContext(nullptr);
        }
        skgpu::graphite::MtlBackendContext backend;
        backend.fDevice.retain(static_cast<CFTypeRef>(descriptor.device));
        backend.fQueue.retain(static_cast<CFTypeRef>(descriptor.queue));
        auto impl = std::make_shared<GraphiteContext::Impl>();
        skgpu::graphite::ContextOptions options;
        countOnDemandPipelines(options, *impl);
        impl->context = skgpu::graphite::ContextFactory::MakeMetal(backend, options);
        if (!impl->context) return GraphiteContext(nullptr);
        return GraphiteContext(std::move(impl));
    });
}
#else
GraphiteContext makeGraphiteVulkanContext(
    const VulkanContextDescriptor &descriptor) noexcept {
    if (descriptor.deviceOwner == nullptr || descriptor.releaseDeviceOwner == nullptr) {
        return GraphiteContext(nullptr);
    }
    // Adopted before anything can fail, so every path releases it once.
    std::shared_ptr<void> deviceOwner(descriptor.deviceOwner, descriptor.releaseDeviceOwner);
    return interopOr(GraphiteContext(nullptr), [&] {
        auto impl = std::make_shared<GraphiteContext::Impl>();
        impl->deviceOwner = deviceOwner;

    auto getProc = makeVulkanGetProc();
    auto instance = static_cast<VkInstance>(descriptor.instance);
    auto physicalDevice = static_cast<VkPhysicalDevice>(descriptor.physicalDevice);
    auto device = static_cast<VkDevice>(descriptor.device);
    auto queue = static_cast<VkQueue>(descriptor.queue);
    const uint32_t apiVersion = descriptor.maxApiVersion;
    impl->instance = instance;
    impl->physicalDevice = physicalDevice;
    impl->device = device;
    impl->queueFamily = descriptor.graphicsQueueIndex;
    // Before Skia asks for the entry points these stand in for.
    PassTimer::resolveDriver(instance);
    MemoryAccess::resolveDriver(instance);

    impl->extensions.init(
        getProc, instance, physicalDevice,
        descriptor.instanceExtensionCount, descriptor.instanceExtensions,
        descriptor.deviceExtensionCount, descriptor.deviceExtensions);

    impl->interface = sk_make_sp<skgpu::VulkanInterface>(
        getProc, instance, device, apiVersion, apiVersion, &impl->extensions);
    if (!impl->interface->validate(apiVersion, apiVersion, &impl->extensions)) {
        return GraphiteContext(nullptr);
    }

    impl->allocator = skgpu::VulkanAMDMemoryAllocator::Make(
        instance, physicalDevice, device, &impl->extensions,
        impl->interface.get(), skgpu::ThreadSafe::kYes);
    if (!impl->allocator) {
        return GraphiteContext(nullptr);
    }

    skgpu::VulkanBackendContext backend;
    backend.fInstance = instance;
    backend.fPhysicalDevice = physicalDevice;
    backend.fDevice = device;
    backend.fQueue = queue;
    backend.fGraphicsQueueIndex = descriptor.graphicsQueueIndex;
    backend.fMaxAPIVersion = apiVersion;
    backend.fVkExtensions = &impl->extensions;
    backend.fDeviceFeatures2 =
        static_cast<const VkPhysicalDeviceFeatures2 *>(descriptor.deviceFeatures);
    backend.fMemoryAllocator = impl->allocator;
    backend.fGetProc = getProc;
    backend.fProtectedContext = skgpu::Protected::kNo;
    // Skia reports a lost device once, from whichever call saw it.
    backend.fDeviceLostContext = impl.get();
    backend.fDeviceLostProc = [](skgpu::VulkanDeviceLostContext context, const std::string &,
                                 const std::vector<VkDeviceFaultAddressInfoEXT> &,
                                 const std::vector<VkDeviceFaultVendorInfoEXT> &,
                                 const std::vector<std::byte> &) {
        static_cast<GraphiteContext::Impl *>(context)->deviceLost.store(
            true, std::memory_order_relaxed);
    };

    skgpu::graphite::ContextOptions options;
    countOnDemandPipelines(options, *impl);
    if (descriptor.pipelineCachePath != nullptr) {
        impl->pipelineStorage = std::make_unique<FilePipelineStorage>(
            descriptor.pipelineCachePath,
            descriptor.pipelineCacheSourcePath != nullptr ? descriptor.pipelineCacheSourcePath
                                                          : "");
        options.fPersistentPipelineStorage = impl->pipelineStorage.get();
    }
    impl->context = skgpu::graphite::ContextFactory::MakeVulkan(backend, options);
    if (!impl->context) {
        return GraphiteContext(nullptr);
    }

        return GraphiteContext(std::move(impl));
    });
}
#endif

#if defined(_WIN32)
GraphiteContext makeGraphiteDawnContext(const DawnDevice &device) noexcept {
    if (!device.isValid() || device.isLost()) return GraphiteContext(nullptr);
    return interopOr(GraphiteContext(nullptr), [&] {
        auto impl = std::make_shared<GraphiteContext::Impl>();
        impl->dawn = GraphiteInternalAccess::shared(device);
        skgpu::graphite::DawnBackendContext backend;
        backend.fInstance = wgpu::Instance(impl->dawn->instance->Get());
        backend.fDevice = impl->dawn->device;
        backend.fQueue = impl->dawn->device.GetQueue();
        skgpu::graphite::ContextOptions options;
        countOnDemandPipelines(options, *impl);
        impl->context = skgpu::graphite::ContextFactory::MakeDawn(backend, options);
        if (!impl->context) return GraphiteContext(nullptr);
        return GraphiteContext(std::move(impl));
    });
}
#endif

}  // namespace nucleus::skia
