#include <NucleusReactRuntime/RuntimeJSCallInvoker.hpp>

#include "TaskThread.hpp"

#include <exception>
#include <string>
#include <utility>

namespace nucleus::react {

RuntimeJSCallInvoker::RuntimeJSCallInvoker(
    facebook::jsi::Runtime &runtime,
    TaskThread &thread,
    ErrorHandler errorHandler)
    : runtime_(runtime), thread_(thread), errorHandler_(std::move(errorHandler)) {}

void RuntimeJSCallInvoker::run(facebook::react::CallFunc &func) {
  try {
    func(runtime_);
    runtime_.drainMicrotasks();
  } catch (facebook::jsi::JSError &error) {
    errorHandler_(runtime_, error);
  } catch (const std::exception &exception) {
    facebook::jsi::JSError error(
        runtime_, std::string("Non-JS exception: ") + exception.what());
    errorHandler_(runtime_, error);
  }
}

void RuntimeJSCallInvoker::invokeAsync(facebook::react::CallFunc &&func) noexcept {
  if (shutdown_.load(std::memory_order_acquire)) {
    return;
  }
  // The task keeps the invoker alive, and runs nothing once the runtime is
  // gone.
  thread_.post([self = shared_from_this(), func = std::move(func)]() mutable {
    if (self->shutdown_.load(std::memory_order_acquire)) {
      return;
    }
    self->run(func);
  });
}

void RuntimeJSCallInvoker::invokeSync(facebook::react::CallFunc &&func) {
  if (shutdown_.load(std::memory_order_acquire)) {
    return;
  }
  thread_.runSync([this, &func] {
    if (!shutdown_.load(std::memory_order_acquire)) {
      func(runtime_);
    }
  });
}

bool RuntimeJSCallInvoker::isOnJavaScriptThread() const noexcept {
  return thread_.isOnThread();
}

void RuntimeJSCallInvoker::shutdown() noexcept {
  shutdown_.store(true, std::memory_order_release);
}

} // namespace nucleus::react
