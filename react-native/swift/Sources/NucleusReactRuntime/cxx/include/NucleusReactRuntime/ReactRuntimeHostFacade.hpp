#pragma once

#include <array>
#include <functional>
#include <memory>
#include <string>
#include <swift/bridging>

#include <NucleusReactRuntime/Development.hpp>
#include <NucleusReactRuntime/JavaScriptLog.hpp>
#include <NucleusReactRuntime/MountingObserver.hpp>
#include <NucleusReactRuntime/ImageLoader.hpp>
#include <NucleusReactRuntime/Inspector.hpp>
#include <NucleusReactRuntime/NetworkTransport.hpp>
#include <NucleusReactRuntime/ReactRuntimeHost.hpp>
#include <NucleusReactRuntime/SurfaceInput.hpp>
#include <NucleusReactRuntime/TextLayoutManager.hpp>

namespace nucleus::react {

class ReactRuntimeThreads;

struct SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED RuntimeHostResult {
  bool succeeded{true};
  std::array<char, 512> errorStorage{};
  std::string stringValue;

  static RuntimeHostResult failure(const char *message) noexcept;
};

// One React runtime on a JavaScript thread of its own, as React Native's iOS
// and Android hosts run it. The runtime is created on the thread and lives
// there: every call that reaches it queues its work on the thread, in the
// order the calls were made, and returns. A call whose outcome the caller
// needs reports it to `completion`, on the JavaScript thread; a call without
// one reports a failure to the process's standard error.
//
// The facade belongs to the main actor, which owns what the runtime shows:
// work the runtime hands it (Reanimated's UI jobs and frame callbacks) waits
// in the main queue, whose wake asks the main actor to drain it. The main
// actor never waits for the JavaScript thread, except to create the runtime
// and to join the thread as the facade is destroyed.
class SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED ReactRuntimeHostFacade final {
 public:
  using Completion = std::function<void(const RuntimeHostResult &result)>;

  explicit ReactRuntimeHostFacade(NetworkTransport networkTransport) noexcept;
  ~ReactRuntimeHostFacade() noexcept;

  ReactRuntimeHostFacade(const ReactRuntimeHostFacade &) = delete;
  ReactRuntimeHostFacade &operator=(const ReactRuntimeHostFacade &) = delete;
  ReactRuntimeHostFacade(ReactRuntimeHostFacade &&other) noexcept;
  ReactRuntimeHostFacade &operator=(ReactRuntimeHostFacade &&other) noexcept;

  RuntimeHostResult initializationResult() const noexcept;

  // Evaluates a bundle and drains its microtasks.
  void evaluateBytecode(const std::string &path, Completion completion) noexcept;
  void evaluateJavaScriptSource(
      const std::string &source,
      const std::string &sourceUrl,
      Completion completion) noexcept;
  // Evaluates `source`, drains microtasks, and completes with the result as
  // a string in `stringValue`.
  void evaluateJavaScriptForString(
      const std::string &source,
      const std::string &sourceUrl,
      Completion completion) noexcept;
  void installFabric(Completion completion) noexcept;
  void registerSurface(int surfaceId) noexcept;
  void configureSurface(int surfaceId, double width, double height) noexcept;
  void stopSurface(int surfaceId) noexcept;
  void runApplication(int surfaceId, const std::string &appKey, Completion completion) noexcept;
  // Input for a running surface, dispatched on the JavaScript thread through
  // the mounted views' event emitters. A touch updates the surface's active
  // touches and dispatches `topTouchStart`, `topTouchMove`, `topTouchEnd`, or
  // `topTouchCancel` with `touches`, `changedTouches`, and `targetTouches`,
  // as React Native's iOS surface touch handler does. A pointer dispatches
  // the W3C pointer event, from which Fabric derives enter, leave, over, and
  // out; an up on the view that took the down also dispatches `click`. Input
  // naming a view that is no longer mounted is dropped.
  void dispatchTouch(TouchPhase phase, const TouchInput &touch) noexcept;
  void dispatchPointer(PointerPhase phase, const PointerInput &pointer) noexcept;
  // Whether JavaScript holds the touch responder on `surfaceId`, and whether
  // it blocks native gestures from taking the touch, as the JavaScript
  // thread last reported it. Read on the main actor.
  struct ResponderState {
    bool isJSResponder{false};
    bool blockNativeResponder{false};
  };
  ResponderState responderState(int surfaceId) const noexcept;
  // Sends a mounted scroll view's scroll event to JavaScript. An event naming
  // a view that is no longer a mounted scroll view is dropped.
  void dispatchScrollEvent(int tag, ScrollEventType type, const ScrollMetrics &metrics) noexcept;
  // Records a mounted scroll view's content offset in its Fabric state, so
  // layout and measurement in JavaScript see where the content is.
  void updateScrollContentOffset(int tag, double x, double y) noexcept;
  // Sends a mounted text input's event to JavaScript. An event naming a view
  // that is no longer a mounted text input is dropped.
  void dispatchTextInputEvent(
      int tag,
      TextInputEventType type,
      const TextInputMetrics &metrics) noexcept;
  // Sends a mounted image's load event to JavaScript: `Load` reports the
  // loaded source's `uri` and pixel `width` and `height`, `Error` the
  // `message`. An event naming a view that is no longer a mounted image is
  // dropped.
  void dispatchImageEvent(
      int tag,
      ImageEventType type,
      const std::string &uri,
      double width,
      double height,
      const std::string &message) noexcept;
  // Sends `onKeyPress` for the key an edit of a mounted text input pressed.
  void dispatchTextInputKeyPress(int tag, const std::string &key, int eventCount) noexcept;
  // Records a mounted text input's text and event count in its Fabric state,
  // as React Native's iOS text input does after each edit, so JavaScript's
  // answer can tell which edit it answers and the input measures its text.
  void updateTextInputState(int tag, const std::string &text, int eventCount) noexcept;

  using MainWake = std::function<void()>;
  // Thread-safe. Installs the wake called when work first enters an empty
  // main queue; the main actor answers it with `drainMainQueue`.
  void setMainWake(MainWake wake) noexcept;
  // On the main actor: runs the work queued for it, in order, and returns the
  // number of tasks run.
  unsigned int drainMainQueue() noexcept;

  using AnimationFrameRequest = std::function<bool()>;
  using AnimationFrameCancel = std::function<void()>;
  // Thread-safe. Installs the platform's one-shot presentation callback. The
  // runtime coalesces native-animation and requestAnimationFrame demand into
  // at most one outstanding request.
  void setAnimationFrameScheduler(
      AnimationFrameRequest requestFrame,
      AnimationFrameCancel cancelFrame) noexcept;
  // On the main actor: delivers a CLOCK_MONOTONIC presentation timestamp.
  // The frame's native and Reanimated callbacks run at once; its
  // requestAnimationFrame callbacks are queued on the JavaScript thread with
  // the same timestamp. Regressing timestamps are clamped to the last one.
  void deliverAnimationFrame(unsigned long long timestampNanoseconds) noexcept;
  // Thread-safe. Queues a call to the global device-event emitter with `name`
  // and the optionally JSON-encoded `payloadJson`. The event is dropped if the
  // JavaScript emitter is not installed yet.
  void emitDeviceEvent(const std::string &name, const std::string &payloadJson) noexcept;
  // The JS→native command seam (counterpart to emitDeviceEvent). Installs the
  // callable the `NucleusHostCommand` TurboModule forwards
  // `invoke(command, argsJson)` to, on the JavaScript thread; the embedding
  // host routes it to its native services.
  using HostCommand =
      std::function<void(const std::string &command, const std::string &argsJson)>;
  void setCommandHandler(HostCommand handler) noexcept;
  // Starts Hermes's sampling profiler. It samples every Hermes runtime in the
  // process, as Hermes provides it.
  void startSamplingProfiler(Completion completion) noexcept;
  // Stops the sampling profiler and writes what it sampled to `path`, in the
  // Chrome trace format DevTools reads.
  void stopSamplingProfiler(const std::string &path, Completion completion) noexcept;
  // Installs the image pipeline React Native's `ImageLoader` module reaches,
  // for `Image.getSize`, `Image.prefetch`, and `Image.queryCache`. Until one
  // is installed those calls reject, or report nothing cached.
  void setImageLoader(ImageLoader loader) noexcept;
  // Calls `methodName` on the JavaScript module registered under `moduleName`
  // through `RN$registerCallableModule`, with `argumentsJson`, a JSON array,
  // as its arguments.
  void callFunctionOnModule(
      const std::string &moduleName,
      const std::string &methodName,
      const std::string &argumentsJson,
      Completion completion) noexcept;
  // Installs the handler `console` output and reported exceptions reach, on
  // the JavaScript thread. Until one is installed they are dropped.
  void setJavaScriptLogHandler(JavaScriptLogHandler handler) noexcept;
  // Registers React Native's development modules, which raise their requests
  // through `handler` on the JavaScript thread and keep what they store
  // across launches under `storageDirectory`. Call before the development
  // bundle evaluates.
  void enableDevelopment(DevelopmentHandler handler, const std::string &storageDirectory) noexcept;

  // Registers the runtime with `inspector`'s page as its next instance, so
  // React Native DevTools debugs it. Called before the bundle evaluates, so
  // breakpoints set in a previous load bind in this one as it runs.
  void attachInspector(const InspectorHost &inspector, Completion completion) noexcept;
  void setAppState(const std::string &state) noexcept;
  // Read on the main actor, from the JavaScript thread's latest counts.
  unsigned int surfaceCount() const noexcept;
  FabricMountReport readFabricMountReport() const noexcept;
  void setMountingObserver(std::shared_ptr<MountingObserver> observer) noexcept;
  // The closure is consumed when `installFabric()` constructs the React Native
  // text layout manager, and runs on the JavaScript thread.
  void setTextMeasureFunction(TextMeasureFunction measure) noexcept;
  // Thread-safe. Updates the `DeviceInfo` TurboModule's window and screen
  // metrics. Width and height are logical points.
  void setDisplayMetrics(double width, double height, double scale, double fontScale) noexcept;

  static bool hermesCanCreateRuntime() noexcept;
  static unsigned int hermesBytecodeVersion() noexcept;
  static bool hermesIntlDateTimeFormatWorks() noexcept;

 private:
  std::unique_ptr<ReactRuntimeThreads> threads_;
  RuntimeHostResult initializationResult_{};
};

} // namespace nucleus::react
