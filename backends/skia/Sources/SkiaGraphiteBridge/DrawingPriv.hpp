// Private ownership shared by device code and backend-independent drawing.
#pragma once

#include "SkiaGraphite/Graphite.hpp"
#include "include/core/SkCanvas.h"
#include "include/core/SkColorSpace.h"
#include "include/core/SkImage.h"
#include "include/core/SkSurface.h"
#include "include/gpu/graphite/BackendTexture.h"
#include "include/gpu/graphite/Recorder.h"
#include "include/private/SkGainmapInfo.h"
#include <utility>

namespace nucleus::skia {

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

sk_sp<SkColorSpace> workingColorSpace();
RasterDecodeStatus validateRasterDimensions(int32_t width, int32_t height, uint64_t bytesPerPixel = 4);
Image wrapImage(sk_sp<SkImage> image, std::shared_ptr<void> owner);

struct RasterImage::Impl {
    sk_sp<SkImage> image;
    // A gain map's coefficients, decoded without colour management, and how
    // to apply them; null for an image without one.
    sk_sp<SkImage> gainmap;
    SkGainmapInfo gainmapInfo;
};

struct Recorder::Impl {
    std::shared_ptr<GraphiteContext::Impl> context;
    std::unique_ptr<skgpu::graphite::Recorder> recorder;
    bool warmsPipelines = false;
#if defined(_WIN32)
    /// The Dawn device the context draws on, null on Vulkan.
    std::shared_ptr<DawnDevice::Impl> dawn() const;
#endif
};

struct Surface::Impl {
    std::shared_ptr<Recorder::Impl> recorder;
    sk_sp<SkSurface> surface;
    uint64_t resource = 0;
    // The borrowed Vulkan image it draws into, whose layout it shares; invalid
    // for every other surface.
    skgpu::graphite::BackendTexture borrowed;
};

struct Canvas::Impl {
    std::shared_ptr<Surface::Impl> surface;
    SkCanvas *canvas = nullptr;  // owned by the surface
    bool readsBackdrop = false;
    // The headroom gain-mapped images render to.
    float headroom = 1;

    // Draws what `src` holds of `image` over `dst`: all of the image where it
    // is null, and nothing where it is empty.
    void drawImage(const Image &image, const RectF *src, RectF dst, const Paint &paint) const;
};

struct Image::Impl {
    // What the image was made through: an upload texture, recorder, or surface.
    // It keeps the context, and through it the device, alive. Declared first,
    // so it is destroyed after the image.
    std::shared_ptr<void> owner;
    sk_sp<SkImage> image;
    sk_sp<SkImage> gainmap;
    SkGainmapInfo gainmapInfo;
    // What the pixels hold. `image` is tagged premultiplied or not to match;
    // light times alpha takes `lightAlphaFilter` as well.
    ImageAlpha alpha = ImageAlpha::premultiplied;
    // A borrowed image the foreign queue family lends for each submission
    // that samples it; invalid for every other image.
    skgpu::graphite::BackendTexture lentTexture;
    /// The queue family it returns to.
    uint32_t lender = 0;
};

struct GraphiteInternalAccess final {
    static RasterImage::Impl *get(const RasterImage &value) { return value.impl_.get(); }
    static Image::Impl *get(const Image &value) { return value.impl_.get(); }
    static std::shared_ptr<Image::Impl> shared(const Image &value) { return value.impl_; }
    static ColorSpace::Impl *get(const ColorSpace &value) { return value.impl_.get(); }
    static Shader::Impl *get(const Shader &value) { return value.impl_.get(); }
    static Path::Impl *get(const Path &value) { return value.impl_.get(); }
    static RuntimeEffect::Impl *get(const RuntimeEffect &value) { return value.impl_.get(); }
    static RuntimeChildren::Impl *get(const RuntimeChildren &value) { return value.impl_.get(); }
    static Surface::Impl *get(const Surface &value) { return value.impl_.get(); }
    static Recording::Impl *get(const Recording &value) { return value.impl_.get(); }
    static Recorder::Impl *get(const Recorder &value) { return value.impl_.get(); }
#if defined(_WIN32)
    static std::shared_ptr<DawnDevice::Impl> shared(const DawnDevice &value) { return value.impl_; }
    static DawnSharedTexture::Impl *get(const DawnSharedTexture &value) { return value.impl_.get(); }
#endif
};

}  // namespace nucleus::skia
