#pragma once

#include <atomic>
#include <cstdint>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <vector>

#include <ReactCommon/CallInvoker.h>
#include <jsi/jsi.h>
#include <react/renderer/animationbackend/AnimationChoreographer.h>

namespace nucleus::react {

// A runtime's two threads, as its native parts reach them: the JavaScript
// thread, where the React runtime lives, and the main actor, which owns
// presentation and the UI worklet runtime.
struct AnimationThreads {
  std::function<bool()> isOnJavaScriptThread;
  std::function<bool()> isOnMainThread;
  // Thread-safe: queues `job` on the main actor.
  std::function<void(std::function<void()> job)> postToMain;
};

// One presentation-clock authority for a React runtime. It serves React
// Native's shared animation backend and Reanimated's frame callbacks on the
// main actor, and the JavaScript `requestAnimationFrame` globals on the
// JavaScript thread, while ordinary timeouts stay on PlatformTimerRegistry.
//
// The platform delivers each presentation frame on the main actor: the
// frame's native callbacks run there, then the frame's
// `requestAnimationFrame` callbacks are queued on the JavaScript thread with
// the same timestamp. All demand, from either thread, coalesces into at most
// one outstanding platform request, which is made and cancelled on the main
// actor.
class NucleusAnimationFrameClock final
    : public facebook::react::AnimationChoreographer,
      public std::enable_shared_from_this<NucleusAnimationFrameClock> {
public:
  using RequestFrame = std::function<bool()>;
  using CancelFrame = std::function<void()>;
  using NativeFrameCallback = std::function<void(double)>;

  NucleusAnimationFrameClock(facebook::jsi::Runtime &runtime,
                             std::shared_ptr<facebook::react::CallInvoker> jsInvoker,
                             AnimationThreads threads);
  ~NucleusAnimationFrameClock() noexcept override;
  NucleusAnimationFrameClock(const NucleusAnimationFrameClock &) = delete;
  NucleusAnimationFrameClock &
  operator=(const NucleusAnimationFrameClock &) = delete;
  NucleusAnimationFrameClock(NucleusAnimationFrameClock &&) = delete;
  NucleusAnimationFrameClock &operator=(NucleusAnimationFrameClock &&) = delete;

  // On the JavaScript thread.
  void attachGlobals();
  // Thread-safe.
  void setScheduler(RequestFrame requestFrame, CancelFrame cancelFrame);
  // Thread-safe; the callback runs on the main actor.
  void requestNativeFrame(NativeFrameCallback callback);
  // On the main actor.
  void deliver(std::uint64_t timestampNanoseconds);
  // On the main actor, before the runtime is destroyed: cancels an
  // outstanding platform request and makes no more.
  void stop() noexcept;
  // On the JavaScript thread, as the runtime is destroyed: stops the clock
  // and releases the JavaScript callbacks.
  void shutdown() noexcept;

  void resume() override;
  void pause() override;
  facebook::react::AnimationTimestamp now() const override;

private:
  using AnimationFrameHandle = int;

  // Called with `mutex_` held; returns the platform calls to make once it is
  // released.
  struct PlatformCalls {
    RequestFrame request;
    CancelFrame cancel;
  };
  bool hasDemandLocked() const noexcept;
  PlatformCalls requestIfNeededLocked();
  PlatformCalls cancelIfIdleLocked();
  void perform(PlatformCalls calls);
  void deliverJavaScript(double timestampMilliseconds);
  static double milliseconds(std::uint64_t timestampNanoseconds);

  facebook::jsi::Runtime &runtime_;
  std::shared_ptr<facebook::react::CallInvoker> jsInvoker_;
  AnimationThreads threads_;

  // The JavaScript thread's: callbacks `requestAnimationFrame` registered.
  std::map<AnimationFrameHandle, facebook::jsi::Function> callbacks_;
  AnimationFrameHandle nextHandle_{1};

  mutable std::mutex mutex_;
  RequestFrame requestFrame_;
  CancelFrame cancelFrame_;
  std::vector<NativeFrameCallback> nativeCallbacks_;
  bool javaScriptDemand_{false};
  bool nativeAnimationsActive_{false};
  bool frameOutstanding_{false};
  bool stopped_{false};
  std::atomic<std::uint64_t> lastTimestampNanoseconds_{0};
};

} // namespace nucleus::react
