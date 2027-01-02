#include "NitroRuntimeTestSupport.h"

#include <NitroModules/Dispatcher.hpp>
#include <NitroModules/InstallNitro.hpp>
#include <cstring>
#include <exception>
#include <functional>
#include <hermes/hermes.h>
#include <memory>
#include <mutex>
#include <queue>
#include <string>
#include <thread>

namespace {

using namespace facebook;

// The calling thread owns the runtime. Work dispatched from it runs at once,
// and work from any other thread waits for the owner to drain it.
class OwnerDispatcher final : public margelo::nitro::Dispatcher {
public:
  bool isOnDispatcher() override { return std::this_thread::get_id() == owner; }

  void runSync(std::function<void()>&& function) override {
    if (!isOnDispatcher())
      throw std::runtime_error("The test runtime takes synchronous work on its own thread only");
    function();
  }

  void runAsync(std::function<void()>&& function) override {
    std::lock_guard lock(mutex);
    if (!closed)
      tasks.push(std::move(function));
  }

  // Runs what was dispatched, including what that work dispatches.
  void drain() {
    for (;;) {
      std::function<void()> task;
      {
        std::lock_guard lock(mutex);
        if (tasks.empty())
          return;
        task = std::move(tasks.front());
        tasks.pop();
      }
      task();
    }
  }

  // Drops the work still queued, which holds values of the runtime, while
  // the runtime is alive.
  void close() {
    std::queue<std::function<void()>> dropped;
    std::lock_guard lock(mutex);
    closed = true;
    tasks.swap(dropped);
  }

private:
  const std::thread::id owner = std::this_thread::get_id();
  std::mutex mutex;
  std::queue<std::function<void()>> tasks;
  bool closed = false;
};

std::string evaluate(const char* script) {
  auto dispatcher = std::make_shared<OwnerDispatcher>();
  auto runtime = facebook::hermes::makeHermesRuntime(::hermes::vm::RuntimeConfig::Builder().withMicrotaskQueue(true).build());
  struct Closing {
    OwnerDispatcher& dispatcher;
    ~Closing() { dispatcher.close(); }
  } closing{*dispatcher};
  try {
    margelo::nitro::install(*runtime, dispatcher);
    auto value = runtime->evaluateJavaScript(std::make_shared<jsi::StringBuffer>(script), "test.js");
    runtime->drainMicrotasks();
    dispatcher->drain();
    runtime->drainMicrotasks();
    return value.toString(*runtime).utf8(*runtime);
  } catch (const jsi::JSError& error) {
    // The error holds values of the runtime, which ends with this scope.
    throw std::runtime_error(error.getMessage());
  }
}

} // namespace

char* NitroRuntimeTestEvaluate(const char* script, bool* threw) {
  try {
    *threw = false;
    return strdup(evaluate(script).c_str());
  } catch (const std::exception& error) {
    *threw = true;
    return strdup(error.what());
  }
}
