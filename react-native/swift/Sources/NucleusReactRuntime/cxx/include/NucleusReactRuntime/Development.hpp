#pragma once

#include <cstdint>
#include <functional>
#include <string>

namespace nucleus::react {

// What a development module asks of the view running the application. React
// Native's development modules (`DevSettings`, `LogBox`, `DevLoadingView`)
// raise these on the JavaScript thread; the host answers them on its UI.
enum class DevelopmentRequestKind {
  // Replace the runtime and load the bundle again; `message` is the reason.
  Reload,
  // Start the `LogBox` surface above the application, or stop it.
  ShowLogBox,
  HideLogBox,
  // Show `message` in the loading banner, or remove the banner.
  ShowLoadingMessage,
  HideLoadingMessage,
  // Turn Fast Refresh on or off, as `enabled` says.
  SetHotLoadingEnabled,
  // A Fast Refresh update applied.
  FastRefreshApplied,
  // Show or hide React Native's element inspector.
  ToggleElementInspector,
  // Add `message` to the developer menu.
  AddMenuItem,
  // Start the sampling profiler, or stop it and write its profile, as
  // `enabled` says.
  SetProfilingEnabled,
  // Open the developer menu.
  ShowDevMenu,
  // Open React Native DevTools on the view's inspector page.
  OpenDebugger,
};

struct DevelopmentRequest {
  DevelopmentRequestKind kind{DevelopmentRequestKind::Reload};
  std::string message;
  bool enabled{false};
  // ARGB colors for the loading banner, when JavaScript names them.
  bool hasTextColor{false};
  std::int32_t textColor{0};
  bool hasBackgroundColor{false};
  std::int32_t backgroundColor{0};
};

using DevelopmentHandler = std::function<void(const DevelopmentRequest &request)>;

} // namespace nucleus::react
