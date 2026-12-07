#pragma once

#include <NucleusReactRuntime/NetworkTransport.hpp>

#include <cstdint>
#include <functional>
#include <memory>
#include <string>
#include <swift/bridging>

namespace nucleus::react {

class InspectorHostImpl;
class ReactRuntimeHostFacade;

// What the debugger asks of the view an inspector page belongs to. Each is
// called on the inspector's thread.
class SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED InspectorHostDelegate final {
 public:
  using Reload = std::function<void()>;
  using PausedMessage = std::function<void(bool paused, const std::string &message)>;
  using Tracing = std::function<void(bool tracing)>;

  InspectorHostDelegate(Reload reload, PausedMessage pausedMessage, Tracing tracing) noexcept;

  // DevTools asked to reload the page.
  void reload() const noexcept;
  // DevTools asked to show, or with `paused` false to hide, its paused-in-
  // debugger message.
  void setPausedMessage(bool paused, const std::string &message) const noexcept;
  // DevTools started, or with `tracing` false stopped, recording a
  // performance trace: while it records, the view reports its frames with
  // `InspectorHost::recordFrame`.
  void setTracing(bool tracing) const noexcept;

 private:
  Reload reload_;
  PausedMessage pausedMessage_;
  Tracing tracing_;
};

// One page React Native DevTools debugs: a view running a React Native
// application, across every runtime it loads. Each runtime the view loads
// attaches to it, so DevTools keeps one page through a reload, as it does for
// a React Native host.
//
// The page lives on a thread of its own, the inspector's, which handles the
// Chrome DevTools Protocol and Metro's device socket; work in the runtime is
// queued to the runtime's owner. Copies share the page; the last one to go
// removes it.
class SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED InspectorHost final {
 public:
  // Whether this build carries React Native's inspector and Hermes's
  // debugger: the development build of React Native does, the release build
  // does not, and an inspector host made without them never lists a page.
  static bool isAvailable() noexcept;

  InspectorHost() noexcept = default;
  // A page named for the application `appIdentifier` on the device
  // `deviceName`, which reaches Metro through `transport`.
  InspectorHost(
      NetworkTransport transport,
      std::string appIdentifier,
      std::string deviceName,
      InspectorHostDelegate delegate);

  explicit operator bool() const noexcept {
    return static_cast<bool>(impl_);
  }

  // Registers the device with Metro's inspector proxy through its device
  // socket at `url`, `ws://<server>/inspector/device?...`, and reconnects
  // whenever the socket closes, as React Native's hosts do.
  void connect(const std::string &url) const noexcept;

  // Resumes the runtime paused in the debugger, as the paused overlay's
  // button does.
  void resume() const noexcept;

  // Records a frame of the view for DevTools' performance panel: one that
  // began now and is predicted to reach the display at
  // `predictedPresentationNanoseconds` on the host's monotonic presentation
  // clock, `vsyncIntervalNanoseconds` after the frame before it (zero when
  // unknown). A frame recorded while DevTools is not tracing is dropped.
  void recordFrame(
      std::uint64_t predictedPresentationNanoseconds,
      std::uint64_t vsyncIntervalNanoseconds) const noexcept;

 private:
  friend class ReactRuntimeHostFacade;
  friend class ReactRuntimeHostImpl;
  std::shared_ptr<InspectorHostImpl> impl_;
};

} // namespace nucleus::react
