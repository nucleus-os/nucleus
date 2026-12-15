#pragma once
#include "NucleusSkiaGraphite/Graphite.hpp"

// The decoder consumes the borrowed data during the call. The returned
// texture uses the trial recorder and belongs to its device generation.
nucleus::skia::Image uploadWebPNG(std::span<const uint8_t> bytes [[clang::noescape]]) noexcept;
