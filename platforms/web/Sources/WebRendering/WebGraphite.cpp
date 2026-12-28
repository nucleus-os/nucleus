#include "WebGraphite.hpp"
#include "GraphiteDevice.hpp"
#include "include/core/SkData.h"
#include "include/gpu/graphite/BackendTexture.h"
#include "include/gpu/graphite/Surface.h"
#include "include/gpu/graphite/dawn/DawnGraphiteTypes.h"
#include "third_party/externals/libpng/png.h"
#include <emscripten.h>

EM_JS(WGPUTexture, importCanvasTexture, (), {
    const texture = Module['target'] && Module['target']();
    return texture ? WebGPU.importJsTexture(texture) : 0;
});

void *webDevice() noexcept { return web::currentDevice(); }

void *acquireCanvasTexture() noexcept { return importCanvasTexture(); }

nucleus::skia::RasterImage decodeWebPNG(std::span<const uint8_t> bytes) noexcept {
    using nucleus::skia::RasterImage;
    png_image png{};
    png.version = PNG_IMAGE_VERSION;
    if (!png_image_begin_read_from_memory(&png, bytes.data(), bytes.size()))
        return RasterImage(nullptr);
    // Keep synchronous browser decoding bounded to thumbnail size.
    if (png.width > 256 || png.height > 256) {
        png_image_free(&png);
        return RasterImage(nullptr);
    }
    png.format = PNG_FORMAT_RGBA;
    auto pixels = SkData::MakeUninitialized(PNG_IMAGE_SIZE(png));
    if (!png_image_finish_read(&png, nullptr, pixels->writable_data(), 0, nullptr))
        return RasterImage(nullptr);
    auto info = SkImageInfo::Make(png.width, png.height, kRGBA_8888_SkColorType,
                                  kUnpremul_SkAlphaType, nucleus::skia::workingColorSpace());
    auto impl = std::make_shared<RasterImage::Impl>();
    impl->image = SkImages::RasterFromData(info, std::move(pixels), info.minRowBytes());
    return RasterImage(std::move(impl));
}

nucleus::skia::Surface wrapWebTexture(const void *texture) noexcept {
    using nucleus::skia::Surface;
    return nucleus::skia::interopOr(Surface(nullptr), [&] {
        auto recorder = web::currentRecorder();
        if (!recorder)
            return Surface(nullptr);
        auto handle = static_cast<WGPUTexture>(const_cast<void *>(texture));
        auto impl = std::make_shared<Surface::Impl>();
        impl->surface = SkSurfaces::WrapBackendTexture(
            recorder->recorder.get(), skgpu::graphite::BackendTextures::MakeDawn(handle),
            nucleus::skia::workingColorSpace(), nullptr);
        if (!impl->surface)
            return Surface(nullptr);
        impl->recorder = std::move(recorder);
        return Surface(std::move(impl));
    });
}

bool submitWebPaintings() noexcept {
    return nucleus::skia::interopOr(false, [] { return web::submitRecording(); });
}

void discardWebPaintings() noexcept {
    nucleus::skia::interopVoid([] { web::discardRecording(); });
}

void freeUnusedWebResources() noexcept {
    nucleus::skia::interopVoid([] { web::freeUnusedResources(); });
}
