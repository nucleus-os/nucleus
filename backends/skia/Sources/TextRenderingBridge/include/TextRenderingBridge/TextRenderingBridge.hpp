#pragma once

#include <cstdint>

namespace bitmeadow::text {

enum class TextRenderingBridgeInstallStatus : uint8_t {
  ready,
  conflictingProvider,
};

TextRenderingBridgeInstallStatus installTextRenderingBridge() noexcept;

} // namespace bitmeadow::text
