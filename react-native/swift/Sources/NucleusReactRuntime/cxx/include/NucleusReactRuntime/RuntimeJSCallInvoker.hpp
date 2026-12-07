#pragma once

#include <atomic>
#include <functional>
#include <memory>

#include <ReactCommon/CallInvoker.h>
#include <jsi/jsi.h>

namespace nucleus::react {

class TaskThread;

// CallInvoker for a runtime that lives on its JavaScript thread. `invokeAsync`
// queues the callback on the thread, as React Native's JavaScript message
// queue does: it runs in a later turn, never inside the call that asked for
// it, and microtasks it queued run before the next turn. `invokeSync` runs
// the callback at once on the JavaScript thread, and from any other thread
// waits until the thread has run it.
//
// An exception escaping a callback reaches `errorHandler` as a fatal
// JavaScript error, as React Native's own runtime executor reports it; a C++
// exception arrives wrapped as a `jsi::JSError`.
class RuntimeJSCallInvoker final
    : public facebook::react::CallInvoker,
      public std::enable_shared_from_this<RuntimeJSCallInvoker> {
 public:
  using ErrorHandler =
      std::function<void(facebook::jsi::Runtime &runtime, facebook::jsi::JSError &error)>;

  RuntimeJSCallInvoker(
      facebook::jsi::Runtime &runtime,
      TaskThread &thread,
      ErrorHandler errorHandler);

  RuntimeJSCallInvoker(const RuntimeJSCallInvoker &) = delete;
  RuntimeJSCallInvoker &operator=(const RuntimeJSCallInvoker &) = delete;
  RuntimeJSCallInvoker(RuntimeJSCallInvoker &&) = delete;
  RuntimeJSCallInvoker &operator=(RuntimeJSCallInvoker &&) = delete;

  void invokeAsync(facebook::react::CallFunc &&func) noexcept override;
  void invokeSync(facebook::react::CallFunc &&func) override;

  bool isOnJavaScriptThread() const noexcept;

  // Stops running callbacks: those still queued are dropped when the thread
  // reaches them. Called on the JavaScript thread as the runtime is
  // destroyed.
  void shutdown() noexcept;

 private:
  void run(facebook::react::CallFunc &func);

  facebook::jsi::Runtime &runtime_;
  TaskThread &thread_;
  ErrorHandler errorHandler_;
  std::atomic<bool> shutdown_{false};
};

} // namespace nucleus::react
