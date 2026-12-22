#include "GraphiteDevice.hpp"
#include "DrawingPriv.hpp"
#include "include/core/SkData.h"
#include "include/gpu/graphite/BackendTexture.h"
#include "include/gpu/graphite/Image.h"
#include "include/gpu/graphite/dawn/DawnGraphiteTypes.h"
#include "WebImage.hpp"
#include "third_party/externals/libpng/png.h"

nucleus::skia::Image decodeWebPNG(std::span<const uint8_t> bytes) noexcept {
    using nucleus::skia::Image;
    png_image png{};
    png.version = PNG_IMAGE_VERSION;
    if (!png_image_begin_read_from_memory(&png, bytes.data(), bytes.size()))
        return Image(nullptr);
    // Keep synchronous browser decoding bounded to thumbnail size.
    if (png.width > 256 || png.height > 256) {
        png_image_free(&png);
        return Image(nullptr);
    }
    png.format = PNG_FORMAT_RGBA;
    auto pixels = SkData::MakeUninitialized(PNG_IMAGE_SIZE(png));
    if (!png_image_finish_read(&png, nullptr, pixels->writable_data(), 0, nullptr))
        return Image(nullptr);
    auto info = SkImageInfo::Make(png.width, png.height, kRGBA_8888_SkColorType,
                                  kUnpremul_SkAlphaType);
    auto raster = SkImages::RasterFromData(info, std::move(pixels), info.minRowBytes());
    auto impl = std::make_shared<Image::Impl>();
    auto recorder = web::currentRecorder();
    impl->image = recorder ? SkImages::TextureFromImage(recorder, raster) : std::move(raster);
    return Image(std::move(impl));
}

void *webWindowDevice() noexcept { return web::currentDevice(); }

nucleus::skia::Image wrapWebTexture(const void *texture, int width, int height) noexcept {
    using nucleus::skia::Image;
    auto recorder = web::currentRecorder();
    if (!recorder)
        return Image(nullptr);
    auto handle = static_cast<WGPUTexture>(const_cast<void *>(texture));
    auto backend = skgpu::graphite::BackendTextures::MakeDawn(handle);
    if (backend.dimensions() != SkISize::Make(width, height))
        return Image(nullptr);
    auto impl = std::make_shared<Image::Impl>();
    impl->image = SkImages::WrapTexture(recorder, backend, kPremul_SkAlphaType, nullptr);
    return Image(std::move(impl));
}
