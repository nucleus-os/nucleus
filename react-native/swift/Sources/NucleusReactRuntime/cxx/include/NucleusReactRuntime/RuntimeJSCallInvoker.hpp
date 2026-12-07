#pragma once

#include <atomic>
#include <cstddef>
#include <deque>
#include <functional>
#include <mutex>
#include <memory>

#include <ReactCommon/CallInvoker.h>
#include <jsi/jsi.h>

#include <NucleusReactRuntime/JavaScriptExecutionContext.hpp>

namespace nucleus::react {

// CallInvoker for a runtime whose owner calls it within its
// `JavaScriptExecutionContext`. `invokeAsync` always queues, as React
// Native's JavaScript message queue does: work never runs inside the call
// that asked for it. The owner drains the queue when each of its calls
// finishes, and when the wake reports work that arrived between calls. Each
// drained callback is one turn: microtasks it queued run before the next.
//
// `invokeSync` and `drainPending` require the owner's call in progress and
// throw otherwise, rather than touch JSI outside it.
//
// An exception escaping an `invokeAsync` callback reaches `errorHandler` as a
// fatal JavaScript error, as React Native's own runtime executor reports it;
// a C++ exception arrives wrapped as a `jsi::JSError`.
class RuntimeJSCallInvoker final : public facebook::react::CallInvoker {
 public:
  using ErrorHandler =
      std::function<void(facebook::jsi::Runtime &runtime, facebook::jsi::JSError &error)>;

  RuntimeJSCallInvoker(
      facebook::jsi::Runtime &runtime,
      const JavaScriptExecutionContext &context,
      ErrorHandler errorHandler);

  RuntimeJSCallInvoker(const RuntimeJSCallInvoker &) = delete;
  RuntimeJSCallInvoker &operator=(const RuntimeJSCallInvoker &) = delete;
  RuntimeJSCallInvoker(RuntimeJSCallInvoker &&) = delete;
  RuntimeJSCallInvoker &operator=(RuntimeJSCallInvoker &&) = delete;

  void invokeAsync(facebook::react::CallFunc &&func) noexcept override;
  void invokeSync(facebook::react::CallFunc &&func) override;

  // Run every callback `invokeAsync` queued, including those the drained
  // callbacks queue, until none remain. Returns the number of callbacks
  // drained. Must be called within the owner's call.
  std::size_t drainPending();

  using JSWorkWake = std::function<void()>;

  // Install the embedding host's thread-safe event-loop wake. A transition
  // from an empty queue to a non-empty one signals once. The
  // wake is held through a `shared_ptr`, so replacing or clearing it retires
  // the previous callable only after every in-flight signal has released it.
  void setWakeHandler(JSWorkWake wake);

  // Stop accepting work and drop any queued callbacks. Idempotent and
  // thread-safe.
  void shutdown();

  bool isShutdown() const noexcept {
    return shutdown_.load(std::memory_order_acquire);
  }

 private:
  void run(facebook::react::CallFunc &func);

  facebook::jsi::Runtime &runtime_;
  const JavaScriptExecutionContext &context_;
  ErrorHandler errorHandler_;
  std::mutex queueMutex_;
  std::deque<facebook::react::CallFunc> queue_;
  std::shared_ptr<const JSWorkWake> wake_;
  std::atomic<bool> shutdown_{false};
};

} // namespace nucleus::react
