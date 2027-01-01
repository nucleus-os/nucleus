#pragma once
#include "SkiaGraphite/Graphite.hpp"

// What the window's renderer asks of the page and of Graphite. Everything here
// is null, invalid or false between devices.

// The page's WGPUDevice, borrowed.
void *_Nullable webDevice() noexcept;

// The WGPUTexture that the canvas shows after this turn, with a reference for
// the caller. Asking has the canvas show it, whatever is drawn.
void *_Nullable acquireCanvasTexture() noexcept;

// Decode a PNG no larger than a thumbnail, whose bytes are read during the
// call.
bitmeadow::skia::RasterImage decodeWebPNG(std::span<const uint8_t> bytes [[clang::noescape]]) noexcept;

// Draw into a WGPUTexture, which has to last until its recording is submitted.
bitmeadow::skia::Surface wrapWebTexture(const void *_Nonnull texture) noexcept;

// Give the page's queue what was recorded since the last recording, or drop it.
bool submitWebPaintings() noexcept;
void discardWebPaintings() noexcept;

// Let go of what Graphite keeps for reuse.
void freeUnusedWebResources() noexcept;
