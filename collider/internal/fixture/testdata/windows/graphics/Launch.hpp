#pragma once
#include <NucleusSkiaGraphite/Graphite.hpp>
#include <functional>

namespace graphics {
bool hasVulkan() noexcept;
bool hasCompiler() noexcept;
bool prepareText() noexcept;
bool hasLayout(uint64_t handle) noexcept;
bool drawVulkan() noexcept;
// Service worker completions before acquiring the shared texture.
using PreparePanel = std::function<bool(const nucleus::skia::Recorder &, unsigned)>;
// Called synchronously during write access. Never retain the imported
// surface. Offscreen images may retain their recorder until ReleasePanel.
using PaintPanel = std::function<bool(const nucleus::skia::Recorder &,
                                      const nucleus::skia::Surface &, unsigned)>;
// Invoked on the same thread after the slot fence and pixel checks.
using RetirePanel = std::function<bool(unsigned)>;
// Runs before the context is destroyed, including on verification failure.
using ReleasePanel = std::function<bool()>;
bool drawD3D12(const PreparePanel &prepare, const PaintPanel &paint, const RetirePanel &retire,
               const ReleasePanel &release) noexcept;
} // namespace graphics
