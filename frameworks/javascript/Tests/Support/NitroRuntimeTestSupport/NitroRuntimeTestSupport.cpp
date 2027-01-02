#include "NitroRuntimeTestSupport.h"

#include <NitroModules/Dispatcher.hpp>
#include <NitroModules/HybridClass.hpp>
#include <NitroModules/HybridClassRegistry.hpp>
#include <NitroModules/HybridObject.hpp>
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

// What a vault issues. No script creates one.
class Receipt final : public margelo::nitro::HybridObject {
public:
  struct Class {
    using Base = HybridObject::Class;
    static constexpr const char* name = "Receipt";
    static const std::shared_ptr<const margelo::nitro::HybridClass>& get() {
      static const auto hybridClass = margelo::nitro::HybridClass::create<Class>(
          [](margelo::nitro::HybridClass& clazz) { clazz.registerHybridProperty("value", &Receipt::getValue); });
      return hybridClass;
    }
  };

  explicit Receipt(double value) : value(value) {}

  double getValue() { return value; }

protected:
  const std::shared_ptr<const margelo::nitro::HybridClass>& getHybridClass() override { return Class::get(); }

private:
  const double value;
};

class Vault final : public margelo::nitro::HybridObject {
public:
  struct Class {
    using Base = HybridObject::Class;
    static constexpr const char* name = "Vault";
    static const std::shared_ptr<const margelo::nitro::HybridClass>& get() {
      static const auto hybridClass = margelo::nitro::HybridClass::create<Class>([](margelo::nitro::HybridClass& clazz) {
        clazz.registerHybridConstructor(&Vault::create);
        clazz.registerHybridMethod("issue", &Vault::issue);
      });
      return hybridClass;
    }
  };

  static std::shared_ptr<Vault> create() { return std::make_shared<Vault>(); }

  std::shared_ptr<Receipt> issue(double value) { return std::make_shared<Receipt>(value); }

protected:
  const std::shared_ptr<const margelo::nitro::HybridClass>& getHybridClass() override { return Class::get(); }
};

std::shared_ptr<const margelo::nitro::HybridClassRegistry> registry(NitroRuntimeTestClasses classes) {
  auto registry = std::make_shared<margelo::nitro::HybridClassRegistry>();
  switch (classes) {
    case NitroRuntimeTestClassesNone:
      break;
    case NitroRuntimeTestClassesRegistered:
      registry->registerHybridClasses({{"test.Vault", Vault::Class::get()}, {"test.Receipt", Receipt::Class::get()}});
      break;
    case NitroRuntimeTestClassesTransferable:
      registry->allowTransfer(Receipt::Class::get());
      break;
  }
  return registry;
}

std::unique_ptr<jsi::Runtime> makeRuntime() {
  return facebook::hermes::makeHermesRuntime(::hermes::vm::RuntimeConfig::Builder().withMicrotaskQueue(true).build());
}

std::string evaluate(const char* script, NitroRuntimeTestClasses classes) {
  // The creator outlives the runtime under test and keeps its receipt's
  // JavaScript object for as long.
  auto creator = makeRuntime();
  margelo::nitro::install(*creator, std::make_shared<OwnerDispatcher>(), registry(NitroRuntimeTestClassesRegistered));
  auto receipt = std::make_shared<Receipt>(7);
  jsi::Value held = receipt->toObject(*creator);

  auto dispatcher = std::make_shared<OwnerDispatcher>();
  auto runtime = makeRuntime();
  struct Closing {
    OwnerDispatcher& dispatcher;
    ~Closing() { dispatcher.close(); }
  } closing{*dispatcher};
  try {
    margelo::nitro::install(*runtime, dispatcher, registry(classes));
    runtime->global().setProperty(
        *runtime, "receiveReceipt",
        jsi::Function::createFromHostFunction(
            *runtime, jsi::PropNameID::forAscii(*runtime, "receiveReceipt"), 0,
            [receipt](jsi::Runtime& runtime, const jsi::Value&, const jsi::Value*, size_t) { return receipt->toObject(runtime); }));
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

char* NitroRuntimeTestEvaluate(const char* script, NitroRuntimeTestClasses classes, bool* threw) {
  try {
    *threw = false;
    return strdup(evaluate(script, classes).c_str());
  } catch (const std::exception& error) {
    *threw = true;
    return strdup(error.what());
  }
}
