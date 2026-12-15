#pragma once
#include "NucleusSkiaGraphite/Graphite.hpp"

// Consume bytes during this call. The recording fixture keeps a raster
// image. A Graphite texture belongs to the current device generation.
nucleus::skia::Image decodeWebPNG(std::span<const uint8_t> bytes [[clang::noescape]]) noexcept;
