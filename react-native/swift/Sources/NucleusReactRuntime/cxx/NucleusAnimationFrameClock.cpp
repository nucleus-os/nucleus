#include <NucleusReactRuntime/NucleusAnimationFrameClock.hpp>

#include <algorithm>
#include <chrono>
#include <utility>

namespace nucleus::react {

NucleusAnimationFrameClock::NucleusAnimationFrameClock(
    facebook::jsi::Runtime &runtime,
    std::shared_ptr<facebook::react::CallInvoker> jsInvoker,
    AnimationThreads threads)
    : runtime_(runtime), jsInvoker_(std::move(jsInvoker)), threads_(std::move(threads)) {}

NucleusAnimationFrameClock::~NucleusAnimationFrameClock() noexcept {
  shutdown();
}

void NucleusAnimationFrameClock::attachGlobals() {
  runtime_.global().setProperty(
      runtime_, "requestAnimationFrame",
      facebook::jsi::Function::createFromHostFunction(
          runtime_,
          facebook::jsi::PropNameID::forAscii(runtime_, "requestAnimationFrame"),
          1,
          [this](facebook::jsi::Runtime &runtime, const facebook::jsi::Value &,
                 const facebook::jsi::Value *arguments,
                 std::size_t count) -> facebook::jsi::Value {
            if (count == 0) {
              throw facebook::jsi::JSError(
                  runtime,
                  "requestAnimationFrame must be called with at least one "
                  "argument (i.e: a callback)");
            }
            if (!arguments[0].isObject() ||
                !arguments[0].asObject(runtime).isFunction(runtime)) {
              throw facebook::jsi::JSError(
                  runtime,
                  "The first argument to requestAnimationFrame must be a "
                  "function.");
            }
            const auto handle = nextHandle_++;
            callbacks_.emplace(
                handle, arguments[0].getObject(runtime).getFunction(runtime));
            PlatformCalls calls;
            {
              std::lock_guard lock(mutex_);
              javaScriptDemand_ = true;
              calls = requestIfNeededLocked();
            }
            perform(std::move(calls));
            return facebook::jsi::Value(handle);
          }));

  runtime_.global().setProperty(
      runtime_, "cancelAnimationFrame",
      facebook::jsi::Function::createFromHostFunction(
          runtime_,
          facebook::jsi::PropNameID::forAscii(runtime_, "cancelAnimationFrame"),
          1,
          [this](facebook::jsi::Runtime &, const facebook::jsi::Value &,
                 const facebook::jsi::Value *arguments,
                 std::size_t count) -> facebook::jsi::Value {
            if (count > 0 && arguments[0].isNumber()) {
              callbacks_.erase(
                  static_cast<AnimationFrameHandle>(arguments[0].asNumber()));
              PlatformCalls calls;
              {
                std::lock_guard lock(mutex_);
                javaScriptDemand_ = !callbacks_.empty();
                calls = cancelIfIdleLocked();
              }
              perform(std::move(calls));
            }
            return facebook::jsi::Value::undefined();
          }));
}

void NucleusAnimationFrameClock::setScheduler(RequestFrame requestFrame,
                                              CancelFrame cancelFrame) {
  PlatformCalls calls;
  {
    std::lock_guard lock(mutex_);
    if (stopped_) {
      return;
    }
    if (frameOutstanding_) {
      frameOutstanding_ = false;
      calls.cancel = std::move(cancelFrame_);
    }
    requestFrame_ = std::move(requestFrame);
    cancelFrame_ = std::move(cancelFrame);
  }
  perform(std::move(calls));
  {
    std::lock_guard lock(mutex_);
    calls = requestIfNeededLocked();
  }
  perform(std::move(calls));
}

void NucleusAnimationFrameClock::requestNativeFrame(NativeFrameCallback callback) {
  if (!callback) {
    return;
  }
  PlatformCalls calls;
  {
    std::lock_guard lock(mutex_);
    if (stopped_) {
      return;
    }
    nativeCallbacks_.push_back(std::move(callback));
    calls = requestIfNeededLocked();
  }
  perform(std::move(calls));
}

void NucleusAnimationFrameClock::deliver(std::uint64_t timestampNanoseconds) {
  std::vector<NativeFrameCallback> nativeCallbacks;
  bool nativeAnimations = false;
  bool javaScript = false;
  {
    std::lock_guard lock(mutex_);
    if (stopped_ || !frameOutstanding_) {
      return;
    }
    frameOutstanding_ = false;
    nativeCallbacks.swap(nativeCallbacks_);
    nativeAnimations = nativeAnimationsActive_;
    javaScript = std::exchange(javaScriptDemand_, false);
  }
  const auto timestamp = std::max(
      lastTimestampNanoseconds_.load(std::memory_order_relaxed), timestampNanoseconds);
  lastTimestampNanoseconds_.store(timestamp, std::memory_order_relaxed);

  if (nativeAnimations) {
    onAnimationFrame(facebook::react::AnimationTimestamp(std::chrono::nanoseconds(timestamp)));
  }
  for (auto &callback : nativeCallbacks) {
    callback(milliseconds(timestamp));
  }
  if (javaScript) {
    jsInvoker_->invokeAsync(
        [weak = weak_from_this(), time = milliseconds(timestamp)](facebook::jsi::Runtime &) {
          if (auto self = weak.lock()) {
            self->deliverJavaScript(time);
          }
        });
  }
  PlatformCalls calls;
  {
    std::lock_guard lock(mutex_);
    calls = requestIfNeededLocked();
  }
  perform(std::move(calls));
}

// The frame's `requestAnimationFrame` callbacks: those registered before the
// JavaScript thread reached the frame. Callbacks they register wait for the
// next frame.
void NucleusAnimationFrameClock::deliverJavaScript(double timestampMilliseconds) {
  auto callbacks = std::move(callbacks_);
  callbacks_.clear();
  const auto timestamp = facebook::jsi::Value(timestampMilliseconds);
  for (auto &[_, callback] : callbacks) {
    callback.call(runtime_, timestamp);
  }
}

void NucleusAnimationFrameClock::stop() noexcept {
  CancelFrame cancel;
  std::vector<NativeFrameCallback> nativeCallbacks;
  {
    std::lock_guard lock(mutex_);
    if (stopped_) {
      return;
    }
    stopped_ = true;
    nativeAnimationsActive_ = false;
    javaScriptDemand_ = false;
    nativeCallbacks.swap(nativeCallbacks_);
    requestFrame_ = {};
    if (frameOutstanding_) {
      frameOutstanding_ = false;
      cancel = std::move(cancelFrame_);
    }
    cancelFrame_ = {};
  }
  if (cancel) {
    cancel();
  }
}

void NucleusAnimationFrameClock::shutdown() noexcept {
  {
    std::lock_guard lock(mutex_);
    stopped_ = true;
    nativeAnimationsActive_ = false;
    javaScriptDemand_ = false;
    frameOutstanding_ = false;
    nativeCallbacks_.clear();
    requestFrame_ = {};
    cancelFrame_ = {};
  }
  callbacks_.clear();
}

void NucleusAnimationFrameClock::resume() {
  PlatformCalls calls;
  {
    std::lock_guard lock(mutex_);
    if (stopped_ || nativeAnimationsActive_) {
      return;
    }
    nativeAnimationsActive_ = true;
    calls = requestIfNeededLocked();
  }
  perform(std::move(calls));
}

void NucleusAnimationFrameClock::pause() {
  PlatformCalls calls;
  {
    std::lock_guard lock(mutex_);
    if (!nativeAnimationsActive_) {
      return;
    }
    nativeAnimationsActive_ = false;
    calls = cancelIfIdleLocked();
  }
  perform(std::move(calls));
}

facebook::react::AnimationTimestamp NucleusAnimationFrameClock::now() const {
  auto timestamp = lastTimestampNanoseconds_.load(std::memory_order_relaxed);
  if (timestamp == 0) {
    timestamp = static_cast<std::uint64_t>(
        std::chrono::duration_cast<std::chrono::nanoseconds>(
            std::chrono::steady_clock::now().time_since_epoch())
            .count());
  }
  return facebook::react::AnimationTimestamp(std::chrono::nanoseconds(timestamp));
}

bool NucleusAnimationFrameClock::hasDemandLocked() const noexcept {
  return nativeAnimationsActive_ || javaScriptDemand_ || !nativeCallbacks_.empty();
}

// The request is made outside the lock, so the platform may answer it at
// once; `frameOutstanding_` is set first so no second request is made
// meanwhile, and cleared again if the platform declines.
NucleusAnimationFrameClock::PlatformCalls NucleusAnimationFrameClock::requestIfNeededLocked() {
  if (stopped_ || frameOutstanding_ || !hasDemandLocked() || !requestFrame_) {
    return {};
  }
  frameOutstanding_ = true;
  return {.request = requestFrame_, .cancel = {}};
}

NucleusAnimationFrameClock::PlatformCalls NucleusAnimationFrameClock::cancelIfIdleLocked() {
  if (hasDemandLocked() || !frameOutstanding_) {
    return {};
  }
  frameOutstanding_ = false;
  return {.request = {}, .cancel = cancelFrame_};
}

void NucleusAnimationFrameClock::perform(PlatformCalls calls) {
  if (!calls.request && !calls.cancel) {
    return;
  }
  if (!threads_.isOnMainThread()) {
    threads_.postToMain([weak = weak_from_this(), calls = std::move(calls)]() mutable {
      if (auto self = weak.lock()) {
        self->perform(std::move(calls));
      }
    });
    return;
  }
  if (calls.cancel) {
    calls.cancel();
  }
  if (calls.request && !calls.request()) {
    std::lock_guard lock(mutex_);
    frameOutstanding_ = false;
  }
}

double NucleusAnimationFrameClock::milliseconds(std::uint64_t timestampNanoseconds) {
  return static_cast<double>(timestampNanoseconds) / 1'000'000.0;
}

} // namespace nucleus::react
