#include <NucleusReactRuntime/RuntimeJSCallInvoker.hpp>

#include <exception>
#include <stdexcept>
#include <string>
#include <utility>

namespace nucleus::react {

namespace {

[[noreturn]] void throwOutsideOwnerCall(const char *context) {
  throw std::runtime_error(
      std::string("RuntimeJSCallInvoker::") + context +
      " called outside the runtime owner's call");
}

} // namespace

RuntimeJSCallInvoker::RuntimeJSCallInvoker(
    facebook::jsi::Runtime &runtime,
    const JavaScriptExecutionContext &context,
    ErrorHandler errorHandler)
    : runtime_(runtime),
      context_(context),
      errorHandler_(std::move(errorHandler)) {}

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

void RuntimeJSCallInvoker::invokeAsync(
    facebook::react::CallFunc &&func) noexcept {
  if (shutdown_.load(std::memory_order_acquire)) {
    return;
  }
  std::shared_ptr<const JSWorkWake> wake;
  {
    std::lock_guard<std::mutex> lock(queueMutex_);
    if (shutdown_.load(std::memory_order_acquire)) {
      return;
    }
    const bool wasEmpty = queue_.empty();
    queue_.push_back(std::move(func));
    if (wasEmpty) {
      wake = wake_;
    }
  }
  if (wake != nullptr && *wake) {
    (*wake)();
  }
}

void RuntimeJSCallInvoker::invokeSync(facebook::react::CallFunc &&func) {
  if (!context_.isCurrent()) {
    throwOutsideOwnerCall("invokeSync");
  }
  func(runtime_);
}

std::size_t RuntimeJSCallInvoker::drainPending() {
  if (!context_.isCurrent()) {
    throwOutsideOwnerCall("drainPending");
  }
  std::size_t drained = 0;
  while (true) {
    std::deque<facebook::react::CallFunc> pending;
    {
      std::lock_guard<std::mutex> lock(queueMutex_);
      pending.swap(queue_);
    }
    if (pending.empty()) {
      return drained;
    }
    for (auto &func : pending) {
      run(func);
      ++drained;
    }
  }
}

void RuntimeJSCallInvoker::setWakeHandler(JSWorkWake wake) {
  std::shared_ptr<const JSWorkWake> next;
  if (wake) {
    next = std::make_shared<const JSWorkWake>(std::move(wake));
  }
  bool hasPending = false;
  std::shared_ptr<const JSWorkWake> retired;
  {
    std::lock_guard<std::mutex> lock(queueMutex_);
    retired = std::exchange(wake_, next);
    hasPending = !queue_.empty();
  }
  // `retired` drops here, outside the lock. Destroying the previous wake
  // releases its Swift captures, which can run arbitrary deinitializers; doing
  // that under `queueMutex_` would let teardown deadlock by re-entering this
  // invoker.
  retired.reset();
  if (hasPending && next != nullptr && *next) {
    (*next)();
  }
}

void RuntimeJSCallInvoker::shutdown() {
  shutdown_.store(true, std::memory_order_release);
  std::shared_ptr<const JSWorkWake> retired;
  {
    std::lock_guard<std::mutex> lock(queueMutex_);
    queue_.clear();
    retired = std::exchange(wake_, nullptr);
  }
  // Retired outside the lock, for the reason given in `setWakeHandler`.
}

} // namespace nucleus::react
