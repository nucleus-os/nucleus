#pragma once
#include "SkiaGraphite/Graphite.hpp"

// Consume bytes during this call. The recording fixture keeps a raster
// image. A Graphite texture belongs to the current device generation.
nucleus::skia::Image decodeWebPNG(std::span<const uint8_t> bytes [[clang::noescape]]) noexcept;

// The page's WGPUDevice, borrowed, or null between devices.
void *_Nullable webWindowDevice() noexcept;

// Borrow a WGPUTexture of encoded, premultiplied RGBA8 for the frame being
// recorded. Invalid without a device.
nucleus::skia::Image wrapWebTexture(const void *_Nonnull texture, int width, int height) noexcept;
