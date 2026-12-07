#pragma once

#include <cstdint>
#include <functional>
#include <string>

namespace nucleus::react {

// What a development module asks of the view running the application. React
// Native's development modules (`DevSettings`, `LogBox`, `DevLoadingView`)
// raise these within the runtime owner's call; the host answers them on its UI.
enum class DevelopmentRequestKind {
  // Replace the runtime and load the bundle again; `message` is the reason.
  Reload,
  // Start the `LogBox` surface above the application, or stop it.
  ShowLogBox,
  HideLogBox,
  // Show `message` in the loading banner, or remove the banner.
  ShowLoadingMessage,
  HideLoadingMessage,
};

struct DevelopmentRequest {
  DevelopmentRequestKind kind{DevelopmentRequestKind::Reload};
  std::string message;
  // ARGB colors for the loading banner, when JavaScript names them.
  bool hasTextColor{false};
  std::int32_t textColor{0};
  bool hasBackgroundColor{false};
  std::int32_t backgroundColor{0};
};

using DevelopmentHandler = std::function<void(const DevelopmentRequest &request)>;

} // namespace nucleus::react
