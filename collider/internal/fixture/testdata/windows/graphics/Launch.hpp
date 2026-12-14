#pragma once

namespace graphics {
bool hasVulkan() noexcept;
bool hasCompiler() noexcept;
bool drawVulkan() noexcept;
// Fixture values for a transfer panel. Swift owns the array until the
// synchronous call returns. No Swift layout or GPU object crosses this seam.
struct Box {
  float x, y, width, height, radius;
  unsigned argb;
};
struct Panel {
  Box card, selection, track, thumb, rail, fill;
  float revealed;
};
bool drawD3D12(const Panel *frames, unsigned count) noexcept;
} // namespace graphics
