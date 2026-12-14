#pragma once

namespace graphics {
bool hasVulkan() noexcept;
bool hasCompiler() noexcept;
bool drawVulkan() noexcept;
bool drawD3D12() noexcept;
} // namespace graphics
