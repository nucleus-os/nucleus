// NucleusSkiaGraphite façade implementation. All Skia/Vulkan types stay here.

#include "NucleusSkiaGraphite/Graphite.hpp"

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
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <utility>
#include <vector>

#if !defined(__APPLE__)
#include <vulkan/vulkan_core.h>
#endif

#include "modules/skparagraph/include/Paragraph.h"

#include "include/codec/SkCodec.h"
#include "include/codec/SkEncodedImageFormat.h"

#include "modules/svg/include/SkSVGDOM.h"
#include "modules/svg/include/SkSVGSVG.h"
#if defined(__APPLE__)
#include "include/ports/SkFontMgr_mac_ct.h"
#elif defined(__ANDROID__)
#include "include/ports/SkFontMgr_android.h"
#include "include/ports/SkFontScanner_FreeType.h"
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
#include "include/core/SkColorFilter.h"
#include "include/core/SkColorSpace.h"
#include "include/core/SkData.h"
#include "include/core/SkImage.h"
#include "include/core/SkImageInfo.h"
#include "include/core/SkPaint.h"
#include "include/core/SkPath.h"
#include "include/core/SkPathBuilder.h"
#include "include/core/SkPixmap.h"
#include "include/core/SkMatrix.h"
#include "include/core/SkPoint.h"
#include "include/core/SkRRect.h"
#include "include/core/SkRect.h"
#include "include/core/SkRefCnt.h"
#include "include/core/SkTileMode.h"
#include "include/core/SkSamplingOptions.h"
#include "include/core/SkSize.h"
#include "include/core/SkString.h"
#include "include/core/SkSurface.h"
#include "include/core/SkCanvas.h"
#include "include/gpu/graphite/BackendSemaphore.h"
#include "include/gpu/graphite/BackendTexture.h"
#include "include/gpu/graphite/Image.h"
#include "include/gpu/MutableTextureState.h"
#if !defined(__APPLE__)
#include "include/gpu/vk/VulkanMutableTextureState.h"
#endif
#include "include/effects/SkColorMatrix.h"
#include "include/private/SkGainmapInfo.h"
#include "include/private/SkGainmapShader.h"
#include "include/private/SkJpegMetadataDecoder.h"
#include "include/effects/SkGradient.h"
#include "include/effects/SkImageFilters.h"
#include "include/effects/SkRuntimeEffect.h"
#include "include/private/SkTPin.h"
#include "include/gpu/graphite/Context.h"
#include "include/gpu/graphite/ContextOptions.h"
#include "include/gpu/graphite/PersistentPipelineStorage.h"
#include "include/gpu/graphite/Recorder.h"
#include "include/gpu/graphite/Recording.h"
#include "include/gpu/graphite/Surface.h"
#include "src/gpu/GpuTypesPriv.h"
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
#include "src/gpu/vk/VulkanInterface.h"
#include "src/gpu/vk/vulkanmemoryallocator/VulkanAMDMemoryAllocator.h"
#endif

namespace nucleus::skia {

namespace {

// The working space: extended sRGB, which Skia spells as sRGB. Every surface,
// wrapped texture, image, and readback carries it, so Skia converts only what
// is tagged otherwise; an RGBA8888 target clamps it to sRGB, and a half-float
// target keeps the values beyond it.
sk_sp<SkColorSpace> workingColorSpace() {
    static const sk_sp<SkColorSpace> space = SkColorSpace::MakeSRGB();
    return space;
}

template <typename Result, typename Body>
Result interopOr(Result fallback, Body &&body) noexcept {
    try {
        return body();
    } catch (...) {
        return std::move(fallback);
    }
}

template <typename Body>
void interopVoid(Body &&body) noexcept {
    try {
        body();
    } catch (...) {
    }
}

struct SubmissionCompletionState {
    struct TimingSample {
        uint64_t serial = 0;
        uint64_t elapsedNs = 0;
        SubmissionCallbackResult result = SubmissionCallbackResult::failed;
        bool valid = false;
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
};

struct SubmissionCompletionToken {
    std::shared_ptr<SubmissionCompletionState> state;
    uint64_t serial;
    bool requestGpuTiming;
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
    info.fFinishedContext =
        new SubmissionCompletionToken{state, serial, requestGpuTiming};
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

std::atomic<TextLayoutBorrow> g_textLayoutBorrow{nullptr};

#if !defined(__APPLE__)
skgpu::VulkanGetProc makeVulkanGetProc() {
    return [](const char *name, VkInstance instance, VkDevice device) -> PFN_vkVoidFunction {
        if (device != VK_NULL_HANDLE) {
            return vkGetDeviceProcAddr(device, name);
        }
        return vkGetInstanceProcAddr(instance, name);
    };
}
#endif

SkBlendMode toSkBlendMode(BlendMode mode) {
    switch (mode) {
        case BlendMode::srcOver: return SkBlendMode::kSrcOver;
        case BlendMode::src: return SkBlendMode::kSrc;
        case BlendMode::multiply: return SkBlendMode::kMultiply;
        case BlendMode::screen: return SkBlendMode::kScreen;
        case BlendMode::plus: return SkBlendMode::kPlus;
        case BlendMode::overlay: return SkBlendMode::kOverlay;
        case BlendMode::dstIn: return SkBlendMode::kDstIn;
        case BlendMode::dstOut: return SkBlendMode::kDstOut;
    }
    std::abort();
}

SkRRect toSkRRect(RectF rect, RRectRadii radii) {
    const SkRect bounds = SkRect::MakeXYWH(rect.x, rect.y, rect.width, rect.height);
    const SkVector corners[4] = {
        {radii.topLeft, radii.topLeft},
        {radii.topRight, radii.topRight},
        {radii.bottomRight, radii.bottomRight},
        {radii.bottomLeft, radii.bottomLeft},
    };
    SkRRect rrect;
    rrect.setRectRadii(bounds, corners);
    return rrect;
}

/// The border of a styled rounded rect, shaded analytically. A pixel takes
/// the color of the edge it lies shallowest in, measured as a fraction of that
/// edge's width: the CSS corner split along the line from the outer to the
/// inner corner. Coverage is the outer rounded rect minus the inner one, in
/// device pixels. Colors are premultiplied.
const SkRuntimeEffect &borderEffect() {
    static const sk_sp<SkRuntimeEffect> effect = [] {
        auto result = SkRuntimeEffect::MakeForShader(SkString(R"(
uniform float4 outerRect;
uniform float4 outerRadii;
uniform float4 innerRect;
uniform float4 innerRadii;
uniform float4 widths;
uniform half4 topColor;
uniform half4 rightColor;
uniform half4 bottomColor;
uniform half4 leftColor;
uniform float pixelScale;
uniform float hasInner;

float roundedRectDistance(float2 p, float4 rect, float4 radii) {
    float2 center = (rect.xy + rect.zw) * 0.5;
    float2 halfSize = (rect.zw - rect.xy) * 0.5;
    float2 d = p - center;
    float radius = d.y < 0 ? (d.x < 0 ? radii.x : radii.y) : (d.x < 0 ? radii.w : radii.z);
    radius = min(radius, min(halfSize.x, halfSize.y));
    float2 q = abs(d) - halfSize + radius;
    return length(max(q, 0)) + min(max(q.x, q.y), 0) - radius;
}

half4 main(float2 p) {
    float outer = saturate(0.5 - roundedRectDistance(p, outerRect, outerRadii) * pixelScale);
    float inner = hasInner > 0
        ? saturate(0.5 - roundedRectDistance(p, innerRect, innerRadii) * pixelScale) : 0;
    float coverage = outer * (1 - inner);
    if (coverage <= 0) return half4(0);
    // How deep the pixel is into each edge's band, in that band's widths.
    float4 depth = float4(
        widths.x > 0 ? (p.y - outerRect.y) / widths.x : 1e9,
        widths.y > 0 ? (outerRect.z - p.x) / widths.y : 1e9,
        widths.z > 0 ? (outerRect.w - p.y) / widths.z : 1e9,
        widths.w > 0 ? (p.x - outerRect.x) / widths.w : 1e9);
    float shallowest = min(min(depth.x, depth.y), min(depth.z, depth.w));
    // A pixel-wide blend across each corner seam.
    float4 bandPixels = max(widths * pixelScale, 1);
    float4 weight = saturate(1 - (depth - shallowest) * bandPixels);
    half4 color = topColor * weight.x + rightColor * weight.y
        + bottomColor * weight.z + leftColor * weight.w;
    return color / (weight.x + weight.y + weight.z + weight.w) * coverage;
}
)"));
        SkASSERTF(result.effect, "border effect: %s", result.errorText.c_str());
        return result.effect;
    }();
    return *effect;
}

/// Lower a façade `Paint` to an `SkPaint`, attaching the saturation color matrix
/// and Gaussian blur image filter when requested.
SkPaint toSkPaint(Paint paint) {
    SkPaint sk;
    sk.setColor(SkColor4f{paint.color.r, paint.color.g, paint.color.b, paint.color.a}, nullptr);
    sk.setAlphaf(SkTPin(paint.color.a * paint.alpha, 0.0f, 1.0f));
    sk.setBlendMode(toSkBlendMode(paint.blend));
    sk.setAntiAlias(paint.antialias);
    sk_sp<SkColorFilter> colorFilter;
    if (paint.saturation != 1.0f) {
        SkColorMatrix m;
        m.setSaturation(paint.saturation);
        colorFilter = SkColorFilters::Matrix(m);
    }
    if (paint.tintsImage) {
        // kSrcIn keeps the source alpha and replaces the colour, which recolours
        // a glyph-like icon by its shape. Composed *after* any saturation so a
        // desaturate-then-tint reads in that order rather than the reverse.
        sk_sp<SkColorFilter> tint = SkColorFilters::Blend(
            SkColor4f{paint.color.r, paint.color.g, paint.color.b, paint.color.a},
            nullptr, SkBlendMode::kSrcIn);
        colorFilter = colorFilter ? tint->makeComposed(std::move(colorFilter))
                                  : std::move(tint);
    }
    if (colorFilter) sk.setColorFilter(std::move(colorFilter));
    if (paint.blurSigma > 0.0f) {
        sk.setImageFilter(SkImageFilters::Blur(paint.blurSigma, paint.blurSigma, nullptr));
    }
    switch (paint.style) {
        case PaintStyle::fill: sk.setStyle(SkPaint::kFill_Style); break;
        case PaintStyle::stroke: sk.setStyle(SkPaint::kStroke_Style); break;
        case PaintStyle::strokeAndFill: sk.setStyle(SkPaint::kStrokeAndFill_Style); break;
    }
    if (paint.style != PaintStyle::fill) {
        sk.setStrokeWidth(paint.strokeWidth);
        sk.setStrokeMiter(paint.miter);
        switch (paint.strokeCap) {
            case StrokeCap::butt: sk.setStrokeCap(SkPaint::kButt_Cap); break;
            case StrokeCap::round: sk.setStrokeCap(SkPaint::kRound_Cap); break;
            case StrokeCap::square: sk.setStrokeCap(SkPaint::kSquare_Cap); break;
        }
        switch (paint.strokeJoin) {
            case StrokeJoin::miter: sk.setStrokeJoin(SkPaint::kMiter_Join); break;
            case StrokeJoin::round: sk.setStrokeJoin(SkPaint::kRound_Join); break;
            case StrokeJoin::bevel: sk.setStrokeJoin(SkPaint::kBevel_Join); break;
        }
    }
    return sk;
}

SkTileMode toSkTileMode(TileMode tile) {
    switch (tile) {
        case TileMode::clamp: return SkTileMode::kClamp;
        case TileMode::repeatTile: return SkTileMode::kRepeat;
        case TileMode::mirror: return SkTileMode::kMirror;
        case TileMode::decal: return SkTileMode::kDecal;
    }
    return SkTileMode::kClamp;
}

/// Shared validation + color conversion for the three gradient factories.
/// `stops` is optional; when supplied it must be one position per color, which
/// is also what `SkGradient::Colors` requires (it silently drops a mismatched
/// position span, so the check is enforced here where it can fail visibly).
bool gradientColors(
    std::span<const Color> colors, std::vector<SkColor4f> &out) {
    if (colors.size() < 2) return false;
    out.reserve(colors.size());
    for (const Color &color : colors) {
        out.push_back(SkColor4f{color.r, color.g, color.b, color.a});
    }
    return true;
}

SkGradient makeSkGradient(
    const std::vector<SkColor4f> &colors, std::span<const float> stops, TileMode tile) {
    SkSpan<const SkColor4f> colorSpan(colors.data(), colors.size());
    if (!stops.empty()) {
        return SkGradient(
            SkGradient::Colors(
                colorSpan, SkSpan<const float>(stops.data(), stops.size()), toSkTileMode(tile)),
            SkGradient::Interpolation{});
    }
    return SkGradient(
        SkGradient::Colors(colorSpan, toSkTileMode(tile)), SkGradient::Interpolation{});
}

}  // namespace

bool setPaintBlend(Paint &paint, int32_t raw) noexcept {
    switch (raw) {
        case 0: paint.blend = BlendMode::srcOver; return true;
        case 1: paint.blend = BlendMode::src; return true;
        case 2: paint.blend = BlendMode::multiply; return true;
        case 3: paint.blend = BlendMode::screen; return true;
        case 4: paint.blend = BlendMode::plus; return true;
        case 5: paint.blend = BlendMode::overlay; return true;
        case 6: paint.blend = BlendMode::dstIn; return true;
        case 7: paint.blend = BlendMode::dstOut; return true;
        default: return false;
    }
}

bool setPaintStyle(Paint &paint, int32_t raw) noexcept {
    switch (raw) {
        case 0: paint.style = PaintStyle::fill; return true;
        case 1: paint.style = PaintStyle::stroke; return true;
        case 2: paint.style = PaintStyle::strokeAndFill; return true;
        default: return false;
    }
}

bool setPaintStrokeCap(Paint &paint, int32_t raw) noexcept {
    switch (raw) {
        case 0: paint.strokeCap = StrokeCap::butt; return true;
        case 1: paint.strokeCap = StrokeCap::round; return true;
        case 2: paint.strokeCap = StrokeCap::square; return true;
        default: return false;
    }
}

bool setPaintStrokeJoin(Paint &paint, int32_t raw) noexcept {
    switch (raw) {
        case 0: paint.strokeJoin = StrokeJoin::miter; return true;
        case 1: paint.strokeJoin = StrokeJoin::round; return true;
        case 2: paint.strokeJoin = StrokeJoin::bevel; return true;
        default: return false;
    }
}

// MARK: - Impl definitions

namespace {

/// A pipeline cache kept in one file. A store writes a sibling file and
/// renames it over the cache, so a reader, another process included, sees
/// the old cache or the new one whole. The driver validates what loads, so a
/// cache from another driver version is discarded rather than trusted.
class FilePipelineStorage final : public skgpu::graphite::PersistentPipelineStorage {
public:
    explicit FilePipelineStorage(std::string path) : path_(std::move(path)) {}

    sk_sp<SkData> load() override {
        int fd = ::open(path_.c_str(), O_RDONLY | O_CLOEXEC);
        if (fd < 0) return nullptr;
        struct stat info {};
        sk_sp<SkData> data;
        // A cache past this is not one Graphite wrote.
        constexpr off_t limit = 256 << 20;
        if (::fstat(fd, &info) == 0 && info.st_size > 0 && info.st_size <= limit) {
            auto size = static_cast<size_t>(info.st_size);
            sk_sp<SkData> read = SkData::MakeUninitialized(size);
            size_t done = 0;
            while (done < size) {
                ssize_t n = ::read(fd, static_cast<char *>(read->writable_data()) + done,
                                   size - done);
                if (n <= 0) break;
                done += static_cast<size_t>(n);
            }
            if (done == size) data = std::move(read);
        }
        ::close(fd);
        loaded = data ? data->size() : 0;
        return data;
    }

    void store(const SkData &data) override {
        std::string temporary = path_ + "." + std::to_string(::getpid()) + ".tmp";
        int fd = ::open(temporary.c_str(), O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
        if (fd < 0) return;
        size_t done = 0;
        while (done < data.size()) {
            ssize_t n = ::write(fd, data.bytes() + done, data.size() - done);
            if (n <= 0) break;
            done += static_cast<size_t>(n);
        }
        bool written = done == data.size() && ::fsync(fd) == 0;
        ::close(fd);
        if (!written || ::rename(temporary.c_str(), path_.c_str()) != 0) {
            ::unlink(temporary.c_str());
        }
    }

    size_t loaded = 0;

private:
    std::string path_;
};

}  // namespace

struct GraphiteContext::Impl {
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
    std::unique_ptr<skgpu::graphite::Context> context;
    std::shared_ptr<SubmissionCompletionState> submissionCompletion =
        std::make_shared<SubmissionCompletionState>();

};

namespace {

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

struct Recorder::Impl {
    std::shared_ptr<GraphiteContext::Impl> context;
    std::unique_ptr<skgpu::graphite::Recorder> recorder;
    bool warmsPipelines = false;
};

struct Surface::Impl {
    std::shared_ptr<Recorder::Impl> recorder;
    sk_sp<SkSurface> surface;
};

struct Canvas::Impl {
    std::shared_ptr<Surface::Impl> surface;
    SkCanvas *canvas = nullptr;  // owned by the surface
    // The headroom gain-mapped images render to.
    float headroom = 1;
};

struct RasterImage::Impl {
    sk_sp<SkImage> image;
    // A gain map's coefficients, decoded without colour management, and how
    // to apply them; null for an image without one.
    sk_sp<SkImage> gainmap;
    SkGainmapInfo gainmapInfo;
};

struct Image::Impl {
    // What the image was made through: an upload texture, recorder, or surface.
    // It keeps the context, and through it the device, alive. Declared first,
    // so it is destroyed after the image.
    std::shared_ptr<void> owner;
    sk_sp<SkImage> image;
    sk_sp<SkImage> gainmap;
    SkGainmapInfo gainmapInfo;
};

struct ColorSpace::Impl {
    sk_sp<SkColorSpace> space;
};

struct UploadTexture::Impl {
    bool opaque = false;
    std::shared_ptr<GraphiteContext::Impl> context;
    std::shared_ptr<Recorder::Impl> recorder;
    skgpu::graphite::BackendTexture texture;
    sk_sp<SkImage> image;
    int32_t width = 0;
    int32_t height = 0;

    ~Impl() {
        image.reset();
        if (context && context->context && texture.isValid()) {
            context->context->deleteBackendTexture(texture);
        }
    }
};

struct Shader::Impl {
    sk_sp<SkShader> shader;
};

struct Path::Impl {
    SkPath path;
};

struct RuntimeEffect::Impl {
    sk_sp<SkRuntimeEffect> effect;
};

struct RuntimeChildren::Impl {
    std::vector<sk_sp<SkShader>> shaders;
    // The images' owners, which keep their contexts alive while bound.
    std::vector<std::shared_ptr<void>> owners;
    bool valid = true;
};

struct Recording::Impl {
    // The recorder the recording was snapped from, which keeps the context and
    // the device alive. Declared first, so it is destroyed after the recording.
    std::shared_ptr<Recorder::Impl> recorder;
    std::unique_ptr<skgpu::graphite::Recording> recording;
};

struct GraphiteInternalAccess final {
    static RasterImage::Impl *get(const RasterImage &value) { return value.impl_.get(); }
    static Image::Impl *get(const Image &value) { return value.impl_.get(); }
    static ColorSpace::Impl *get(const ColorSpace &value) { return value.impl_.get(); }
    static Shader::Impl *get(const Shader &value) { return value.impl_.get(); }
    static Path::Impl *get(const Path &value) { return value.impl_.get(); }
    static RuntimeEffect::Impl *get(const RuntimeEffect &value) { return value.impl_.get(); }
    static RuntimeChildren::Impl *get(const RuntimeChildren &value) { return value.impl_.get(); }
    static Surface::Impl *get(const Surface &value) { return value.impl_.get(); }
    static Recording::Impl *get(const Recording &value) { return value.impl_.get(); }
    static Recorder::Impl *get(const Recorder &value) { return value.impl_.get(); }
};

// MARK: - Image

RasterImage::RasterImage() noexcept = default;
RasterImage::RasterImage(std::shared_ptr<Impl> impl) noexcept : impl_(std::move(impl)) {}
bool RasterImage::isValid() const noexcept { return impl_ && impl_->image != nullptr; }
int32_t RasterImage::width() const noexcept { return isValid() ? impl_->image->width() : 0; }
int32_t RasterImage::height() const noexcept { return isValid() ? impl_->image->height() : 0; }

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

bool RasterImage::isExtendedRange() const noexcept {
    return isValid()
        && (impl_->image->colorType() == kRGBA_F16_SkColorType || impl_->gainmap != nullptr);
}

bool RasterImage::hasGainmap() const noexcept {
    return isValid() && impl_->gainmap != nullptr;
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

Image::Image(std::shared_ptr<Impl> impl) noexcept : impl_(std::move(impl)) {}
bool Image::isValid() const noexcept { return impl_ && impl_->image != nullptr; }
int32_t Image::width() const noexcept { return isValid() ? impl_->image->width() : 0; }
int32_t Image::height() const noexcept { return isValid() ? impl_->image->height() : 0; }
bool Image::isExtendedRange() const noexcept {
    return isValid()
        && (impl_->image->colorType() == kRGBA_F16_SkColorType || impl_->gainmap != nullptr);
}

bool Image::hasGainmap() const noexcept {
    return isValid() && impl_->gainmap != nullptr;
}

Image Image::withColorSpace(const ColorSpace &space) const noexcept {
    return interopOr(Image(nullptr), [&] {
        if (!isValid() || !space.isValid()) return Image(nullptr);
        auto impl = std::make_shared<Impl>();
        impl->owner = impl_->owner;
        impl->image = impl_->image->reinterpretColorSpace(
            GraphiteInternalAccess::get(space)->space);
        if (!impl->image) return Image(nullptr);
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

// MARK: - UploadTexture

UploadTexture::UploadTexture(std::shared_ptr<Impl> impl) noexcept : impl_(std::move(impl)) {}
bool UploadTexture::isValid() const noexcept {
    return impl_ && impl_->texture.isValid() && impl_->image != nullptr;
}
int32_t UploadTexture::width() const noexcept { return isValid() ? impl_->width : 0; }
int32_t UploadTexture::height() const noexcept { return isValid() ? impl_->height : 0; }

bool UploadTexture::isOpaque() const noexcept {
    return isValid() && impl_->opaque;
}

bool UploadTexture::updateBGRA(
    std::span<const uint8_t> pixels [[clang::noescape]], size_t rowBytes) const noexcept {
    return interopOr(false, [&] {
        if (!isValid() || pixels.empty() || !impl_->recorder || !impl_->recorder->recorder) {
            return false;
        }
        const SkImageInfo info = SkImageInfo::Make(
            impl_->width, impl_->height, kBGRA_8888_SkColorType, kPremul_SkAlphaType,
            workingColorSpace());
        if (rowBytes < info.minRowBytes() || pixels.size() / rowBytes < size_t(impl_->height)) {
            return false;
        }
        const SkPixmap pixmap(info, pixels.data(), rowBytes);
        return impl_->recorder->recorder->updateBackendTexture(impl_->texture, &pixmap, 1);
    });
}

Image UploadTexture::image() const noexcept {
    return interopOr(Image(nullptr), [&] {
        if (!isValid()) return Image(nullptr);
        auto image = std::make_shared<Image::Impl>();
        image->image = impl_->image;
        image->owner = impl_;
        return Image(std::move(image));
    });
}

// MARK: - Shader

Shader::Shader(std::shared_ptr<Impl> impl) noexcept : impl_(std::move(impl)) {}
bool Shader::isValid() const noexcept { return impl_ && impl_->shader != nullptr; }

// MARK: - Path

Path::Path(std::shared_ptr<Impl> impl) noexcept : impl_(std::move(impl)) {}
bool Path::isValid() const noexcept { return impl_ != nullptr; }

Path makePath(
    std::span<const uint8_t> verbs [[clang::noescape]],
    std::span<const float> points [[clang::noescape]], bool evenOdd) noexcept {
    return interopOr(Path(nullptr), [&] {

    SkPathBuilder builder;
    builder.setFillType(evenOdd ? SkPathFillType::kEvenOdd : SkPathFillType::kWinding);

    size_t f = 0;  // cursor into the flat float array
    // Each verb consumes a fixed number of floats; running past the supplied
    // points means the encoding is malformed, so fail rather than emit partial
    // geometry that would silently render wrong.
    auto take = [&](size_t floats) -> const float * {
        if (f + floats > points.size()) return nullptr;
        const float *p = points.data() + f;
        f += floats;
        return p;
    };

    for (uint8_t verb : verbs) {
        switch (static_cast<PathVerb>(verb)) {
            case PathVerb::move: {
                const float *p = take(2);
                if (!p) return Path(nullptr);
                builder.moveTo(p[0], p[1]);
                break;
            }
            case PathVerb::line: {
                const float *p = take(2);
                if (!p) return Path(nullptr);
                builder.lineTo(p[0], p[1]);
                break;
            }
            case PathVerb::quad: {
                const float *p = take(4);
                if (!p) return Path(nullptr);
                builder.quadTo(p[0], p[1], p[2], p[3]);
                break;
            }
            case PathVerb::cubic: {
                const float *p = take(6);
                if (!p) return Path(nullptr);
                builder.cubicTo(p[0], p[1], p[2], p[3], p[4], p[5]);
                break;
            }
            case PathVerb::arcTo: {
                const float *p = take(6);
                if (!p) return Path(nullptr);
                const SkRect oval = SkRect::MakeXYWH(p[0], p[1], p[2], p[3]);
                // A full sweep is emitted as two connected half-arcs. `arcTo`
                // degenerates at 360 degrees, while `addOval` discards the
                // authored start angle and therefore changes the current point
                // seen by a following segment.
                if (std::abs(p[5]) >= 360.0f) {
                    const float halfSweep = p[5] < 0 ? -180.0f : 180.0f;
                    builder.arcTo(oval, p[4], halfSweep, /*forceMoveTo=*/false);
                    builder.arcTo(
                        oval, p[4] + halfSweep, halfSweep,
                        /*forceMoveTo=*/false);
                } else {
                    builder.arcTo(oval, p[4], p[5], /*forceMoveTo=*/false);
                }
                break;
            }
            case PathVerb::close:
                builder.close();
                break;
            default:
                return Path(nullptr);  // unknown verb: malformed encoding
        }
    }

    auto impl = std::make_shared<Path::Impl>();
    impl->path = builder.detach();
    return Path(std::move(impl));
    });
}

// MARK: - Gradients

Shader makeLinearGradient(
    float x0, float y0, float x1, float y1,
    std::span<const Color> colors [[clang::noescape]],
    std::span<const float> stops [[clang::noescape]], TileMode tile) noexcept {
    return interopOr(Shader(nullptr), [&] {
        std::vector<SkColor4f> cs;
        if (!gradientColors(colors, cs) || (!stops.empty() && stops.size() != colors.size())) {
            return Shader(nullptr);
        }
        const SkPoint pts[2] = {{x0, y0}, {x1, y1}};
        auto impl = std::make_shared<Shader::Impl>();
        impl->shader = SkShaders::LinearGradient(pts, makeSkGradient(cs, stops, tile));
        if (!impl->shader) return Shader(nullptr);
        return Shader(std::move(impl));
    });
}

Shader makeRadialGradient(
    float centerX, float centerY, float radius,
    std::span<const Color> colors [[clang::noescape]],
    std::span<const float> stops [[clang::noescape]], TileMode tile) noexcept {
    return interopOr(Shader(nullptr), [&] {
        std::vector<SkColor4f> cs;
        if (!gradientColors(colors, cs) || (!stops.empty() && stops.size() != colors.size())) {
            return Shader(nullptr);
        }
        if (!(radius > 0)) return Shader(nullptr);
        auto impl = std::make_shared<Shader::Impl>();
        impl->shader = SkShaders::RadialGradient(
            SkPoint{centerX, centerY}, radius, makeSkGradient(cs, stops, tile));
        if (!impl->shader) return Shader(nullptr);
        return Shader(std::move(impl));
    });
}

Shader makeSweepGradient(
    float centerX, float centerY, float startAngle, float endAngle,
    std::span<const Color> colors [[clang::noescape]],
    std::span<const float> stops [[clang::noescape]], TileMode tile) noexcept {
    return interopOr(Shader(nullptr), [&] {
        std::vector<SkColor4f> cs;
        if (!gradientColors(colors, cs) || (!stops.empty() && stops.size() != colors.size())) {
            return Shader(nullptr);
        }
        // SkShaders::SweepGradient returns null unless startAngle < endAngle.
        if (!(startAngle < endAngle)) return Shader(nullptr);
        auto impl = std::make_shared<Shader::Impl>();
        impl->shader = SkShaders::SweepGradient(
            SkPoint{centerX, centerY}, startAngle, endAngle,
            makeSkGradient(cs, stops, tile));
        if (!impl->shader) return Shader(nullptr);
        return Shader(std::move(impl));
    });
}

// MARK: - RuntimeEffect

RuntimeEffect::RuntimeEffect(std::shared_ptr<Impl> impl) noexcept : impl_(std::move(impl)) {}
bool RuntimeEffect::isValid() const noexcept { return impl_ && impl_->effect != nullptr; }

RuntimeEffect makeRuntimeEffect(
    std::span<const uint8_t> sksl [[clang::noescape]]) noexcept {
    return interopOr(RuntimeEffect(nullptr), [&] {
        const auto *source = reinterpret_cast<const char *>(sksl.data());
        auto result = SkRuntimeEffect::MakeForShader(
            sksl.empty() ? SkString() : SkString(source, sksl.size()));
        if (!result.effect) return RuntimeEffect(nullptr);
        auto impl = std::make_shared<RuntimeEffect::Impl>();
        impl->effect = result.effect;
        return RuntimeEffect(std::move(impl));
    });
}

namespace {
sk_sp<SkData> uniformDataFor(
    const SkRuntimeEffect &effect, std::span<const float> uniforms) {
    sk_sp<SkData> data;
    if (!uniforms.empty()) {
        data = SkData::MakeWithCopy(uniforms.data(), uniforms.size_bytes());
    } else {
        data = SkData::MakeEmpty();
    }
    if (data->size() != effect.uniformSize()) return nullptr;
    return data;
}
}  // namespace

Shader RuntimeEffect::makeShader(
    std::span<const float> uniforms [[clang::noescape]]) const noexcept {
    return interopOr(Shader(nullptr), [&] {
        if (!isValid()) return Shader(nullptr);
        sk_sp<SkData> data = uniformDataFor(*impl_->effect, uniforms);
        if (!data) return Shader(nullptr);
        auto impl = std::make_shared<Shader::Impl>();
        impl->shader = impl_->effect->makeShader(std::move(data), {});
        if (!impl->shader) return Shader(nullptr);
        return Shader(std::move(impl));
    });
}

Shader RuntimeEffect::makeShaderWithImage(
    std::span<const float> uniforms [[clang::noescape]],
    const Image &child) const noexcept {
    return interopOr(Shader(nullptr), [&] {
        if (!isValid()) return Shader(nullptr);
        Image::Impl *childImpl = GraphiteInternalAccess::get(child);
        if (childImpl == nullptr || childImpl->image == nullptr) return Shader(nullptr);
        if (impl_->effect->children().size() != 1) return Shader(nullptr);
        sk_sp<SkData> data = uniformDataFor(*impl_->effect, uniforms);
        if (!data) return Shader(nullptr);
        sk_sp<SkShader> childShader = childImpl->image->makeShader(
            SkTileMode::kClamp, SkTileMode::kClamp, SkSamplingOptions(SkFilterMode::kLinear));
        if (!childShader) return Shader(nullptr);
        SkRuntimeEffect::ChildPtr children[] = {SkRuntimeEffect::ChildPtr(childShader)};
        auto impl = std::make_shared<Shader::Impl>();
        impl->shader = impl_->effect->makeShader(std::move(data), SkSpan(children));
        if (!impl->shader) return Shader(nullptr);
        return Shader(std::move(impl));
    });
}

RuntimeChildren::RuntimeChildren() noexcept : impl_(std::make_shared<Impl>()) {}

void RuntimeChildren::addImage(const Image &image, bool linear, bool repeat) noexcept {
    interopOr(0, [&] {
        Image::Impl *source = GraphiteInternalAccess::get(image);
        if (source == nullptr || source->image == nullptr) {
            impl_->valid = false;
            return 0;
        }
        const SkTileMode tile = repeat ? SkTileMode::kRepeat : SkTileMode::kClamp;
        sk_sp<SkShader> shader = source->image->makeShader(
            tile, tile,
            SkSamplingOptions(linear ? SkFilterMode::kLinear : SkFilterMode::kNearest));
        if (!shader) {
            impl_->valid = false;
            return 0;
        }
        impl_->shaders.push_back(std::move(shader));
        impl_->owners.push_back(source->owner);
        return 0;
    });
}

Shader RuntimeEffect::makeShaderWithChildren(
    std::span<const float> uniforms [[clang::noescape]],
    const RuntimeChildren &children) const noexcept {
    return interopOr(Shader(nullptr), [&] {
        if (!isValid()) return Shader(nullptr);
        RuntimeChildren::Impl *bound = GraphiteInternalAccess::get(children);
        if (bound == nullptr || !bound->valid
            || impl_->effect->children().size() != bound->shaders.size()) {
            return Shader(nullptr);
        }
        sk_sp<SkData> data = uniformDataFor(*impl_->effect, uniforms);
        if (!data) return Shader(nullptr);
        std::vector<SkRuntimeEffect::ChildPtr> pointers;
        pointers.reserve(bound->shaders.size());
        for (const auto &shader : bound->shaders) pointers.emplace_back(shader);
        auto impl = std::make_shared<Shader::Impl>();
        impl->shader = impl_->effect->makeShader(std::move(data), SkSpan(pointers));
        if (!impl->shader) return Shader(nullptr);
        return Shader(std::move(impl));
    });
}

// Retained for `Backdrop.swift`, which compiles and binds in one step because
// it holds no handle. Expressed through the split so there is one code path.
Shader makeRuntimeShader(
    std::span<const uint8_t> sksl [[clang::noescape]],
    std::span<const float> uniforms [[clang::noescape]]) noexcept {
    return makeRuntimeEffect(sksl).makeShader(uniforms);
}

// Retained for `Backdrop.swift`. Expressed through the compile/bind split so
// there is one code path.
Shader makeRuntimeShaderWithImage(
    std::span<const uint8_t> sksl [[clang::noescape]],
    std::span<const float> uniforms [[clang::noescape]],
    const Image &child) noexcept {
    return makeRuntimeEffect(sksl).makeShaderWithImage(uniforms, child);
}

namespace {

constexpr uint64_t kMaximumEncodedBytes = 64ull * 1024ull * 1024ull;
constexpr int32_t kMaximumRasterDimension = 32768;
constexpr uint64_t kMaximumDecodedPixels = 64ull * 1000ull * 1000ull;
constexpr uint64_t kMaximumDecodedBytes = 256ull * 1024ull * 1024ull;

RasterDecodeStatus validateRasterDimensions(
    int32_t width,
    int32_t height,
    uint64_t bytesPerPixel = 4) {
    if (width <= 0 || height <= 0) {
        return RasterDecodeStatus::invalidDimensions;
    }
    if (width > kMaximumRasterDimension
        || height > kMaximumRasterDimension) {
        return RasterDecodeStatus::limitExceeded;
    }
    const uint64_t pixelCount =
        static_cast<uint64_t>(width) * static_cast<uint64_t>(height);
    if (pixelCount > kMaximumDecodedPixels
        || pixelCount > kMaximumDecodedBytes / bytesPerPixel) {
        return RasterDecodeStatus::limitExceeded;
    }
    return RasterDecodeStatus::success;
}

RasterDecodeResult decodeResult(
    RasterDecodeStatus status,
    RasterImage image = RasterImage()) {
    return RasterDecodeResult{
        .image = std::move(image),
        .status = status,
    };
}

} // namespace

RasterImage makeRasterImageRGBA(
    int32_t width, int32_t height,
    std::span<const uint8_t> pixels [[clang::noescape]]) noexcept {
    return interopOr(RasterImage(nullptr), [&] {
        if (validateRasterDimensions(width, height)
                != RasterDecodeStatus::success
            || pixels.empty()) {
            return RasterImage(nullptr);
        }
        SkImageInfo info = SkImageInfo::Make(
            width, height, kRGBA_8888_SkColorType, kPremul_SkAlphaType, workingColorSpace());
        if (pixels.size() < info.computeMinByteSize()) return RasterImage(nullptr);
        SkPixmap pixmap(info, pixels.data(), info.minRowBytes());
        auto impl = std::make_shared<RasterImage::Impl>();
        impl->image = SkImages::RasterFromPixmapCopy(pixmap);
        return RasterImage(std::move(impl));
    });
}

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

/// Wraps a Graphite image made through `owner`, a recorder or surface, which it
/// retains so the context and device outlive it.
Image wrapImage(sk_sp<SkImage> image, std::shared_ptr<void> owner) {
    if (!image) return Image(nullptr);
    auto impl = std::make_shared<Image::Impl>();
    impl->image = std::move(image);
    impl->owner = std::move(owner);
    return Image(std::move(impl));
}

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
#else
    static sk_sp<SkFontMgr> manager =
        SkFontMgr_New_FontConfig(nullptr, SkFontScanner_Make_FreeType());
#endif
    return manager;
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

// The shared body of every encoded decode, whether the bytes came from a file or
// from memory. Success always owns actual CPU pixels; no deferred encoded image
// can cross this boundary and move decode work onto a later render call.
// Whether drawing at `headroom` shows anything but the base image: an SDR
// base needs its gain map above the SDR ratio, an HDR base below the HDR one.
bool gainmapApplies(const SkGainmapInfo &info, float headroom) {
    return info.fBaseImageType == SkGainmapInfo::BaseImageType::kHDR
        ? headroom < info.fDisplayRatioHdr
        : headroom > info.fDisplayRatioSdr;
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
        return probeEncodedData(SkData::MakeWithCopy(bytes.data(), bytes.size()));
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
        return decodeEncodedData(
            SkData::MakeWithCopy(bytes.data(), bytes.size()), maxWidth, maxHeight);
    });
}

// MARK: - Canvas

Canvas::Canvas(std::shared_ptr<Impl> impl) noexcept : impl_(std::move(impl)) {}
bool Canvas::isValid() const noexcept { return impl_ && impl_->canvas != nullptr; }

void Canvas::clear(Color color) const noexcept {
    interopVoid([&] {
        if (!isValid()) return;
        SkPaint paint;
        paint.setColor(SkColor4f{color.r, color.g, color.b, color.a}, nullptr);
        paint.setBlendMode(SkBlendMode::kSrc);
        impl_->canvas->drawPaint(paint);
    });
}

// --- Save / clip stack ---

void Canvas::save() const noexcept {
    interopVoid([&] {
        if (!isValid()) return;
        impl_->canvas->save();
    });
}

void Canvas::restore() const noexcept {
    interopVoid([&] {
        if (!isValid()) return;
        impl_->canvas->restore();
    });
}

void Canvas::saveLayerAlpha(RectF bounds, float alpha) const noexcept {
    interopVoid([&] {
        if (!isValid()) return;
        const uint8_t a = static_cast<uint8_t>(SkTPin(alpha, 0.0f, 1.0f) * 255.0f + 0.5f);
        if (bounds.width > 0 && bounds.height > 0) {
            const SkRect r = SkRect::MakeXYWH(bounds.x, bounds.y, bounds.width, bounds.height);
            impl_->canvas->saveLayerAlpha(&r, a);
        } else {
            impl_->canvas->saveLayerAlpha(nullptr, a);
        }
    });
}

void Canvas::clipRect(RectF rect, bool antialias) const noexcept {
    interopVoid([&] {
        if (!isValid()) return;
        impl_->canvas->clipRect(
            SkRect::MakeXYWH(rect.x, rect.y, rect.width, rect.height), antialias);
    });
}

void Canvas::clipRRect(RectF rect, RRectRadii radii, bool antialias) const noexcept {
    interopVoid([&] {
        if (!isValid()) return;
        impl_->canvas->clipRRect(toSkRRect(rect, radii), antialias);
    });
}

// --- Draws (Paint-carrying) ---

void Canvas::drawRect(RectF rect, Paint paint) const noexcept {
    interopVoid([&] {
        if (!isValid()) return;
        impl_->canvas->drawRect(
            SkRect::MakeXYWH(rect.x, rect.y, rect.width, rect.height), toSkPaint(paint));
    });
}

void Canvas::drawRRect(RectF rect, RRectRadii radii, Paint paint) const noexcept {
    interopVoid([&] {
        if (!isValid()) return;
        impl_->canvas->drawRRect(toSkRRect(rect, radii), toSkPaint(paint));
    });
}

void Canvas::drawStyledRRect(StyledRRect style, float alpha) const noexcept {
    interopVoid([&] {
    if (!isValid() || style.rect.width <= 0 || style.rect.height <= 0 || alpha <= 0) return;

    const SkRect outerRect = SkRect::MakeXYWH(
        style.rect.x, style.rect.y, style.rect.width, style.rect.height);
    const SkRRect outer = toSkRRect(style.rect, style.radii);
    SkPaint background;
    background.setAntiAlias(true);
    background.setColor4f(SkColor4f{style.background.r, style.background.g,
                                    style.background.b, style.background.a}, nullptr);
    background.setAlphaf(SkTPin(style.background.a * alpha, 0.0f, 1.0f));
    impl_->canvas->drawRRect(outer, background);

    const float top = SkTPin(style.borderTopWidth, 0.0f, style.rect.height);
    const float right = SkTPin(style.borderRightWidth, 0.0f, style.rect.width);
    const float bottom = SkTPin(style.borderBottomWidth, 0.0f, style.rect.height);
    const float left = SkTPin(style.borderLeftWidth, 0.0f, style.rect.width);
    if (top <= 0 && right <= 0 && bottom <= 0 && left <= 0) return;

    const SkRect innerRect = SkRect::MakeLTRB(
        outerRect.left() + left, outerRect.top() + top,
        std::max(outerRect.left() + left, outerRect.right() - right),
        std::max(outerRect.top() + top, outerRect.bottom() - bottom));
    RRectRadii innerRadii{
        std::max(0.0f, style.radii.topLeft - std::max(top, left)),
        std::max(0.0f, style.radii.topRight - std::max(top, right)),
        std::max(0.0f, style.radii.bottomRight - std::max(bottom, right)),
        std::max(0.0f, style.radii.bottomLeft - std::max(bottom, left))};

    // The border is one analytic draw: no difference clip and no paths, so
    // the pass it lands in stays single-sampled.
    SkScalar scales[2] = {1, 1};
    const SkMatrix toDevice = impl_->canvas->getLocalToDeviceAs3x3();
    if (!toDevice.getMinMaxScales(scales)) scales[0] = scales[1] = 1;
    const float pixelScale = std::max(scales[1], 1e-3f);
    auto premultiplied = [&](Color color) {
        const float a = SkTPin(color.a * alpha, 0.0f, 1.0f);
        return std::array<float, 4>{color.r * a, color.g * a, color.b * a, a};
    };
    const std::array<std::array<float, 4>, 4> colors = {
        premultiplied(top > 0 ? style.borderTopColor : Color{}),
        premultiplied(right > 0 ? style.borderRightColor : Color{}),
        premultiplied(bottom > 0 ? style.borderBottomColor : Color{}),
        premultiplied(left > 0 ? style.borderLeftColor : Color{})};
    const float uniforms[] = {
        outerRect.left(), outerRect.top(), outerRect.right(), outerRect.bottom(),
        style.radii.topLeft, style.radii.topRight, style.radii.bottomRight,
        style.radii.bottomLeft,
        innerRect.left(), innerRect.top(), innerRect.right(), innerRect.bottom(),
        innerRadii.topLeft, innerRadii.topRight, innerRadii.bottomRight, innerRadii.bottomLeft,
        top, right, bottom, left,
        colors[0][0], colors[0][1], colors[0][2], colors[0][3],
        colors[1][0], colors[1][1], colors[1][2], colors[1][3],
        colors[2][0], colors[2][1], colors[2][2], colors[2][3],
        colors[3][0], colors[3][1], colors[3][2], colors[3][3],
        pixelScale, innerRect.isEmpty() ? 0.0f : 1.0f};
    const SkRuntimeEffect &effect = borderEffect();
    SkPaint border;
    border.setShader(effect.makeShader(
        SkData::MakeWithCopy(uniforms, sizeof(uniforms)), nullptr, 0, nullptr));
    border.setBlendMode(SkBlendMode::kSrcOver);
    impl_->canvas->drawRect(outerRect, border);
    });
}

void Canvas::drawImageRect(
    const Image &image, RectF src, RectF dst, Paint paint) const noexcept {
    interopVoid([&] {
    if (!isValid()) return;
    Image::Impl *im = GraphiteInternalAccess::get(image);
    if (im == nullptr || im->image == nullptr) return;
    SkPaint sk = toSkPaint(paint);
    // The fill color is irrelevant for an image draw; carry only alpha/blend/filters.
    sk.setColor(SkColors::kTransparent);
    sk.setAlphaf(SkTPin(paint.alpha, 0.0f, 1.0f));
    const SkRect dstRect = SkRect::MakeXYWH(dst.x, dst.y, dst.width, dst.height);
    const SkSamplingOptions sampling(SkFilterMode::kLinear);
    if (im->gainmap && gainmapApplies(im->gainmapInfo, impl_->headroom)) {
        const SkRect baseRect = src.width > 0 && src.height > 0
            ? SkRect::MakeXYWH(src.x, src.y, src.width, src.height)
            : SkRect::Make(im->image->dimensions());
        const float sx = static_cast<float>(im->gainmap->width()) / im->image->width();
        const float sy = static_cast<float>(im->gainmap->height()) / im->image->height();
        const SkRect gainmapRect = SkRect::MakeXYWH(
            baseRect.x() * sx, baseRect.y() * sy, baseRect.width() * sx, baseRect.height() * sy);
        sk.setShader(SkGainmapShader::Make(
            im->image, baseRect, sampling, im->gainmap, gainmapRect, sampling,
            im->gainmapInfo, dstRect, impl_->headroom));
        impl_->canvas->drawRect(dstRect, sk);
        return;
    }
    if (src.width > 0 && src.height > 0) {
        const SkRect srcRect = SkRect::MakeXYWH(src.x, src.y, src.width, src.height);
        impl_->canvas->drawImageRect(
            im->image, srcRect, dstRect, sampling, &sk,
            SkCanvas::kStrict_SrcRectConstraint);
    } else {
        impl_->canvas->drawImageRect(im->image, dstRect, sampling, &sk);
    }
    });
}

void Canvas::drawShaderRect(RectF rect, const Shader &shader, Paint paint) const noexcept {
    interopVoid([&] {
    if (!isValid()) return;
    Shader::Impl *sh = GraphiteInternalAccess::get(shader);
    if (sh == nullptr || sh->shader == nullptr) return;
    SkPaint sk = toSkPaint(paint);
    sk.setShader(sh->shader);
    impl_->canvas->drawRect(
        SkRect::MakeXYWH(rect.x, rect.y, rect.width, rect.height), sk);
    });
}

void Canvas::drawPath(const Path &path, Paint paint) const noexcept {
    interopVoid([&] {
    if (!isValid()) return;
    Path::Impl *p = GraphiteInternalAccess::get(path);
    if (p == nullptr) return;
    impl_->canvas->drawPath(p->path, toSkPaint(paint));
    });
}

void Canvas::drawPathWithShader(
    const Path &path, const Shader &shader, Paint paint) const noexcept {
    interopVoid([&] {
    if (!isValid()) return;
    Path::Impl *p = GraphiteInternalAccess::get(path);
    Shader::Impl *sh = GraphiteInternalAccess::get(shader);
    if (p == nullptr || sh == nullptr || sh->shader == nullptr) return;
    SkPaint sk = toSkPaint(paint);
    sk.setShader(sh->shader);
    impl_->canvas->drawPath(p->path, sk);
    });
}

void Canvas::clipPath(const Path &path, bool antialias) const noexcept {
    interopVoid([&] {
    if (!isValid()) return;
    Path::Impl *p = GraphiteInternalAccess::get(path);
    if (p == nullptr) return;
    impl_->canvas->clipPath(p->path, SkClipOp::kIntersect, antialias);
    });
}

void Canvas::clipPathTransformed(
    const Path &path,
    std::span<const float> matrix [[clang::noescape]],
    bool antialias) const noexcept {
    interopVoid([&] {
    if (!isValid() || matrix.size() != 9) return;
    Path::Impl *p = GraphiteInternalAccess::get(path);
    if (p == nullptr) return;
    const SkMatrix transform = SkMatrix::MakeAll(
        matrix[0], matrix[1], matrix[2],
        matrix[3], matrix[4], matrix[5],
        matrix[6], matrix[7], matrix[8]);
    const SkPath mapped = p->path.makeTransform(transform);
    impl_->canvas->clipPath(mapped, SkClipOp::kIntersect, antialias);
    });
}

void Canvas::concat(
    std::span<const float> matrix [[clang::noescape]]) const noexcept {
    interopVoid([&] {
        if (!isValid() || matrix.size() != 9) return;
        impl_->canvas->concat(SkMatrix::MakeAll(
            matrix[0], matrix[1], matrix[2], matrix[3], matrix[4],
            matrix[5], matrix[6], matrix[7], matrix[8]));
    });
}

TextLayoutBorrowInstallStatus installTextLayoutBorrow(
    TextLayoutBorrow borrow) noexcept {
    if (borrow == nullptr) {
        return TextLayoutBorrowInstallStatus::missingProvider;
    }
    TextLayoutBorrow expected = nullptr;
    if (g_textLayoutBorrow.compare_exchange_strong(
            expected,
            borrow,
            std::memory_order_release,
            std::memory_order_acquire)) {
        return TextLayoutBorrowInstallStatus::installed;
    }
    return expected == borrow
        ? TextLayoutBorrowInstallStatus::alreadyInstalled
        : TextLayoutBorrowInstallStatus::conflictingProvider;
}

bool hasTextLayoutBorrow() noexcept {
    return g_textLayoutBorrow.load(std::memory_order_acquire) != nullptr;
}

extern "C" bool nucleus_skia_install_text_layout_borrow(
    TextLayoutBorrow borrow) noexcept {
    const TextLayoutBorrowInstallStatus status =
        installTextLayoutBorrow(borrow);
    return status == TextLayoutBorrowInstallStatus::installed
        || status
            == TextLayoutBorrowInstallStatus::alreadyInstalled;
}

extern "C" uint8_t
nucleus_skia_install_text_layout_borrow_status(
    TextLayoutBorrow borrow) noexcept {
    return static_cast<uint8_t>(
        installTextLayoutBorrow(borrow));
}

extern "C" bool nucleus_skia_borrow_text_layout(
    uint64_t handle,
    void *bodyContext,
    TextLayoutBorrowBody body) noexcept {
    return interopOr(false, [&] {
        TextLayoutBorrow borrow =
            g_textLayoutBorrow.load(std::memory_order_acquire);
        return borrow != nullptr
            && body != nullptr
            && borrow(handle, bodyContext, body);
    });
}

namespace {
struct TextLayoutPaintContext final {
    SkCanvas *canvas;
    RectF dst;
    float alpha;
};

void paintBorrowedTextLayout(
    uintptr_t borrowedParagraph,
    void *rawContext) noexcept {
    interopVoid([&] {
    auto *paragraph =
        reinterpret_cast<::skia::textlayout::Paragraph *>(
            borrowedParagraph);
    auto *context =
        static_cast<TextLayoutPaintContext *>(rawContext);
    if (paragraph == nullptr || context == nullptr) {
        return;
    }

    const float layoutWidth = paragraph->getMaxWidth();
    const float scale =
        (layoutWidth > 0.0f && context->dst.width > 0.0f)
        ? context->dst.width / layoutWidth
        : 1.0f;
    context->canvas->save();
    context->canvas->translate(context->dst.x, context->dst.y);
    if (context->alpha < 1.0f) {
        SkPaint layerPaint;
        layerPaint.setAlphaf(
            std::clamp(context->alpha, 0.0f, 1.0f));
        context->canvas->saveLayer(nullptr, &layerPaint);
    }
    if (scale > 0.0f && scale != 1.0f) {
        context->canvas->scale(scale, scale);
    }
    paragraph->paint(context->canvas, 0.0f, 0.0f);
    if (context->alpha < 1.0f) {
        context->canvas->restore();
    }
    context->canvas->restore();
    });
}
} // namespace

void Canvas::drawTextLayout(
    uint64_t handle,
    RectF dst,
    float alpha) const noexcept {
    interopVoid([&] {
        if (!isValid() || handle == 0) {
            return;
        }
        TextLayoutPaintContext context{impl_->canvas, dst, alpha};
        (void)nucleus_skia_borrow_text_layout(
            handle,
            &context,
            &paintBorrowedTextLayout);
    });
}

void Canvas::drawTextSample(RectF dst, Color color, float alpha) const noexcept {
    interopVoid([&] {
        if (!isValid()) return;
        SkFont font(svgFontManager()->legacyMakeTypeface(nullptr, SkFontStyle()), 14);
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

void Canvas::drawRect(RectF rect, Color color) const noexcept {
    drawRect(rect, Paint{color, 1, BlendMode::srcOver, true, 0, 1});
}

void Canvas::setHeadroom(float headroom) const noexcept {
    if (isValid() && std::isfinite(headroom)) impl_->headroom = std::max(1.0f, headroom);
}

void Canvas::drawImage(const Image &image, RectF dst, float alpha) const noexcept {
    drawImageRect(image, RectF{0, 0, 0, 0}, dst, Paint{Color{}, alpha, BlendMode::srcOver, true, 0, 1});
}

void Canvas::drawRoundRect(RectF rect, float radius, Color color) const noexcept {
    drawRRect(rect, RRectRadii{radius, radius, radius, radius},
              Paint{color, 1, BlendMode::srcOver, true, 0, 1});
}

// MARK: - Surface

Surface::Surface(std::shared_ptr<Impl> impl) noexcept : impl_(std::move(impl)) {}
bool Surface::isValid() const noexcept { return impl_ && impl_->surface != nullptr; }
int32_t Surface::width() const noexcept { return isValid() ? impl_->surface->width() : 0; }
int32_t Surface::height() const noexcept { return isValid() ? impl_->surface->height() : 0; }

Canvas Surface::getCanvas() const noexcept {
    return interopOr(Canvas(nullptr), [&] {
        if (!isValid()) return Canvas(nullptr);
        auto impl = std::make_shared<Canvas::Impl>();
        impl->surface = impl_;
        impl->canvas = impl_->surface->getCanvas();
        return Canvas(std::move(impl));
    });
}

Image Surface::snapshotImage() const noexcept {
    return interopOr(Image(nullptr), [&] {
        if (!isValid()) return Image(nullptr);
        return wrapImage(impl_->surface->makeImageSnapshot(), impl_);
    });
}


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

Recorder::Recorder(std::shared_ptr<Impl> impl) noexcept : impl_(std::move(impl)) {}
bool Recorder::isValid() const noexcept { return impl_ && impl_->recorder != nullptr; }

Surface Recorder::makeOffscreenSurface(
    int32_t width, int32_t height, SurfaceRange range) const noexcept {
    return interopOr(Surface(nullptr), [&] {
        if (!isValid() || width <= 0 || height <= 0) return Surface(nullptr);
        const SkColorType colorType =
            range == SurfaceRange::extended ? kRGBA_F16_SkColorType : kRGBA_8888_SkColorType;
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

Image Recorder::makeTextureImage(const RasterImage &image) const noexcept {
    return interopOr(Image(nullptr), [&] {
        if (!isValid()) return Image(nullptr);
        RasterImage::Impl *source = GraphiteInternalAccess::get(image);
        if (source == nullptr || source->image == nullptr) return Image(nullptr);
        Image uploaded = wrapImage(
            SkImages::TextureFromImage(
                impl_->recorder.get(), source->image.get(), {/*fMipmapped=*/false}),
            impl_);
        if (uploaded.isValid() && source->gainmap) {
            Image::Impl *target = GraphiteInternalAccess::get(uploaded);
            target->gainmap = SkImages::TextureFromImage(
                impl_->recorder.get(), source->gainmap.get(), {/*fMipmapped=*/false});
            if (!target->gainmap) return Image(nullptr);
            target->gainmapInfo = source->gainmapInfo;
        }
        return uploaded;
    });
}

UploadTexture Recorder::makeUploadTextureBGRA(
    int32_t width, int32_t height, bool opaque) const noexcept {
    return interopOr(UploadTexture(nullptr), [&] {
    if (!isValid() || width <= 0 || height <= 0) return UploadTexture(nullptr);
#if defined(__APPLE__)
    // The backend's own sampled BGRA8 description: a Metal texture descriptor
    // is Objective-C, and the caps already choose the usage an update needs.
    const skgpu::graphite::TextureInfo textureInfo =
        impl_->recorder->priv().caps()->getDefaultSampledTextureInfo(
            kBGRA_8888_SkColorType, skgpu::Mipmapped::kNo, skgpu::Protected::kNo,
            skgpu::Renderable::kNo);
#else
    skgpu::graphite::VulkanTextureInfo info;
    info.fSampleCount = skgpu::graphite::SampleCount::k1;
    info.fMipmapped = skgpu::Mipmapped::kNo;
    info.fFormat = VK_FORMAT_B8G8R8A8_UNORM;
    info.fImageTiling = VK_IMAGE_TILING_OPTIMAL;
    info.fImageUsageFlags = VK_IMAGE_USAGE_SAMPLED_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT;
    info.fSharingMode = VK_SHARING_MODE_EXCLUSIVE;
    const skgpu::graphite::TextureInfo textureInfo =
        skgpu::graphite::TextureInfos::MakeVulkan(info);
#endif

    auto texture = impl_->recorder->createBackendTexture(
        SkISize::Make(width, height), textureInfo);
    if (!texture.isValid()) return UploadTexture(nullptr);
    // Graphite forces RGB1 when alpha is unknown. kOpaque would assume
    // the X byte already contains 255, which XRGB clients need not write.
    sk_sp<SkImage> image = SkImages::WrapTexture(
        impl_->recorder.get(), texture, opaque ? kUnknown_SkAlphaType : kPremul_SkAlphaType,
        workingColorSpace());
    if (!image) {
        impl_->recorder->deleteBackendTexture(texture);
        return UploadTexture(nullptr);
    }
    auto upload = std::make_shared<UploadTexture::Impl>();
    upload->opaque = opaque;
    upload->context = impl_->context;
    upload->recorder = impl_;
    upload->texture = texture;
    upload->image = std::move(image);
    upload->width = width;
    upload->height = height;
    return UploadTexture(std::move(upload));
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
        skgpu::VulkanYcbcrConversionInfo{});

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
    return wrapImage(
        SkImages::WrapTexture(impl_->recorder.get(), backend, alphaType, workingColorSpace()),
        impl_);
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

Surface Recorder::wrapBackendSurface(const VulkanImageDescriptor &desc) const noexcept {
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
    impl->surface = SkSurfaces::WrapBackendTexture(
        impl_->recorder.get(), backend, colorType, workingColorSpace(), /*props=*/nullptr);
    if (!impl->surface) return Surface(nullptr);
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
    return impl_ && impl_->pipelineStorage ? impl_->pipelineStorage->loaded : 0;
}

void GraphiteContext::syncPipelineData() const noexcept {
    if (!impl_ || !impl_->context || !impl_->pipelineStorage) return;
    interopOr(0, [&] {
        impl_->context->syncPipelineData();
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
    const Recording &recording, uint64_t submissionSerial) const noexcept {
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
        info, impl_->submissionCompletion, submissionSerial, false);
    auto result = insertionResult(impl_->context->insertRecording(info));
    if (!result.isOk()) return result;
    if (!impl_->context->submit(skgpu::graphite::SyncToCpu::kNo)) {
        return invalidSubmission(
            Status::submitFailed,
            "Graphite rejected the queued asynchronous submission");
    }
    return result;
    });
}

SubmissionResult GraphiteContext::submitAsyncSimulatingInsertStatus(
    const Recording &recording, uint64_t submissionSerial,
    RecordingInsertStatus simulatedStatus) const noexcept {
    return interopOr(SubmissionResult{
        .status = Status::submitFailed,
        .contextUsable = false,
    }, [&] {
    if (!isValid() || submissionSerial == 0
        || simulatedStatus == RecordingInsertStatus::notAttempted) {
        return invalidSubmission(
            Status::invalidArgument,
            "simulated submission requires a valid context, serial, and insert status");
    }
    Recording::Impl *rec = GraphiteInternalAccess::get(recording);
    if (!rec || !rec->recording) {
        return invalidSubmission(
            Status::invalidArgument,
            "simulated submission requires one valid recording");
    }
    if (simulatedStatus == RecordingInsertStatus::outOfOrderRecording) {
        finishSubmission(
            std::make_unique<SubmissionCompletionToken>(
                SubmissionCompletionToken{
                    impl_->submissionCompletion,
                    submissionSerial,
                    false,
                }),
            skgpu::CallbackResult::kFailed,
            0);
        return insertionResult(skgpu::graphite::InsertStatus(
            skgpu::graphite::InsertStatus::kOutOfOrderRecording,
            "Simulating out-of-order recording failure"));
    }
    skgpu::graphite::InsertRecordingInfo info;
    info.fRecording = rec->recording.get();
    info.fSimulatedStatus = graphiteInsertStatus(simulatedStatus);
    attachSubmissionCompletion(
        info, impl_->submissionCompletion, submissionSerial, false);
    auto result = insertionResult(impl_->context->insertRecording(info));
    if (!result.isOk()) return result;
    if (!impl_->context->submit(skgpu::graphite::SyncToCpu::kNo)) {
        return invalidSubmission(
            Status::submitFailed,
            "Graphite rejected the simulated asynchronous submission");
    }
    return result;
    });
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
    auto result = insertionResult(impl_->context->insertRecording(info));
    if (!result.isOk()) return result;
    if (!impl_->context->submit(skgpu::graphite::SyncToCpu::kNo)) {
        return invalidSubmission(
            Status::submitFailed,
            "Graphite rejected the queued event submission");
    }
    return result;
    });
}
#endif

#if !defined(__APPLE__)
SubmissionResult GraphiteContext::submitWithSemaphores(
    const Recording &recording,
    std::span<const uintptr_t> waitSemaphores [[clang::noescape]],
    uintptr_t signalSemaphore,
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
    for (uintptr_t waitSemaphore : waitSemaphores) {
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
    auto result = insertionResult(impl_->context->insertRecording(info));
    if (!result.isOk()) return result;
    if (!impl_->context->submit(skgpu::graphite::SyncToCpu::kNo)) {
        return invalidSubmission(
            Status::submitFailed,
            "Graphite rejected the queued semaphore submission");
    }
    return result;
    });
}

SubmissionResult GraphiteContext::submitTransitioningTarget(
    const Surface &targetSurface, const Recording &recording,
    std::span<const uintptr_t> waitSemaphores [[clang::noescape]],
    uintptr_t signalSemaphore, uint32_t finalLayout, uint32_t queueFamily,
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
    for (uintptr_t waitSemaphore : waitSemaphores) {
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

    auto result = insertionResult(impl_->context->insertRecording(info));
    if (!result.isOk()) return result;
    // Async: do NOT sync to CPU — the image's consumer orders against the
    // signal semaphore, so a CPU stall here would only hurt frame pacing.
    if (!impl_->context->submit(skgpu::graphite::SyncToCpu::kNo)) {
        return invalidSubmission(
            Status::submitFailed,
            "Graphite rejected the queued present submission");
    }
    return result;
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
        return elapsed;
    }
    return uint64_t{0};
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
    backend.fMemoryAllocator = impl->allocator;
    backend.fGetProc = getProc;
    backend.fProtectedContext = skgpu::Protected::kNo;

    skgpu::graphite::ContextOptions options;
    countOnDemandPipelines(options, *impl);
    if (descriptor.pipelineCachePath != nullptr) {
        impl->pipelineStorage =
            std::make_unique<FilePipelineStorage>(descriptor.pipelineCachePath);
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

}  // namespace nucleus::skia
