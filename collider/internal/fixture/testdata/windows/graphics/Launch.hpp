#pragma once
#include <NucleusSkiaGraphite/Graphite.hpp>
#include <functional>

namespace graphics {
bool hasVulkan() noexcept;
bool hasCompiler() noexcept;
bool prepareText() noexcept;
bool hasLayout(uint64_t handle) noexcept;
bool drawVulkan() noexcept;
// Called synchronously during write access. The canvas and the callback
// stay on the recording thread and must not escape the invocation.
using PaintPanel = std::function<bool(const nucleus::skia::Canvas &, unsigned)>;
bool drawD3D12(const PaintPanel &paint) noexcept;
} // namespace graphics
