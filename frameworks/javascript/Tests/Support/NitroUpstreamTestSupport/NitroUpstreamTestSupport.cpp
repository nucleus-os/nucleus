#include "NitroUpstreamTestSupport.hpp"

#include <NitroTest/NitroTestAutolinking.hpp>
#include <NitroTestExternal/NitroTestExternalAutolinking.hpp>
#include <cmath>
#include <exception>
#include <jsi/instrumentation.h>
#include <limits>
#include <memory>
#include <thread>

using namespace facebook;
using bitmeadow::javascript::Runtime;

namespace {

std::string describe(jsi::Runtime& runtime, const jsi::Value& error) {
  if (error.isObject()) {
    auto stack = error.asObject(runtime).getProperty(runtime, "stack");
    if (stack.isString())
      return stack.asString(runtime).utf8(runtime);
  }
  return error.toString(runtime).utf8(runtime);
}

// Calls into the runtime and turns what it throws into text while the
// runtime the error's values belong to is still entered.
template <typename Result, typename Function>
Result guarded(const Runtime& runtime, Function&& function, const std::function<Result(const std::string&)>& failed) noexcept {
  try {
    return runtime.enter([&]() -> Result {
      try {
        return function(runtime.jsi());
      } catch (const jsi::JSError& error) {
        return failed(error.getMessage());
      }
    });
  } catch (const std::exception& error) {
    return failed(error.what());
  } catch (...) {
    return failed("a native exception that carries no message");
  }
}

} // namespace

bitmeadow::javascript::ClassTable NitroUpstreamTestClasses() noexcept {
  auto classes = margelo::nitro::test::external::getHybridClasses();
  bitmeadow::javascript::append(classes, margelo::nitro::test::getHybridClasses());
  return classes;
}

void NitroUpstreamTestInstall(Runtime runtime) noexcept {
  guarded<bool>(
      runtime,
      [](jsi::Runtime& rt) {
        // Bitmeadow's modules are the Swift and C++ upstream's Apple
        // platforms run.
        rt.global().setProperty(rt, "__nitroTestPlatform", "apple");
        rt.global().setProperty(rt, "gc",
                                jsi::Function::createFromHostFunction(rt, jsi::PropNameID::forAscii(rt, "gc"), 0,
                                                                      [](jsi::Runtime& rt, const jsi::Value&, const jsi::Value*, size_t) {
                                                                        rt.instrumentation().collectGarbage("Nitro runtime test");
                                                                        return jsi::Value::undefined();
                                                                      }));
        // JSI may destroy a native function's state on any thread, as
        // Hermes's collector does. This takes the state out of the function
        // and destroys it on a new thread at once.
        rt.global().setProperty(
            rt, "destroyOnBackgroundThread",
            jsi::Function::createFromHostFunction(rt, jsi::PropNameID::forAscii(rt, "destroyOnBackgroundThread"), 1,
                                                  [](jsi::Runtime& rt, const jsi::Value&, const jsi::Value* args, size_t count) {
                                                    if (count != 1 || !args[0].isObject() || !args[0].getObject(rt).isFunction(rt))
                                                      throw jsi::JSError(rt, "destroyOnBackgroundThread(...) expects a function");
                                                    jsi::Function function = args[0].getObject(rt).getFunction(rt);
                                                    if (!function.isHostFunction(rt))
                                                      throw jsi::JSError(rt, "destroyOnBackgroundThread(...) expects a native function");
                                                    jsi::HostFunctionType state = std::move(function.getHostFunction(rt));
                                                    std::thread([state = std::move(state)]() mutable { state = nullptr; }).join();
                                                    return jsi::Value::undefined();
                                                  }));
        return true;
      },
      [](const std::string&) { return false; });
}

unsigned NitroUpstreamTestTimeout(Runtime runtime, const std::string& name, unsigned fallback) noexcept {
  return guarded<unsigned>(
      runtime,
      [&](jsi::Runtime& rt) -> unsigned {
        auto getter = rt.global().getProperty(rt, "getNitroTestTimeoutMs");
        if (getter.isUndefined())
          return fallback;
        auto timeout = getter.asObject(rt).asFunction(rt).call(rt, jsi::String::createFromUtf8(rt, name));
        if (timeout.isUndefined())
          return fallback;
        if (!timeout.isNumber())
          return 0;
        const double milliseconds = timeout.getNumber();
        if (!std::isfinite(milliseconds) || milliseconds <= 0 || milliseconds > std::numeric_limits<unsigned>::max() ||
            std::floor(milliseconds) != milliseconds)
          return 0;
        return static_cast<unsigned>(milliseconds);
      },
      [](const std::string&) { return 0u; });
}

void NitroUpstreamTestStart(Runtime runtime, const std::string& name, NitroUpstreamTestCompletion completion) noexcept {
  // A promise settles once, so one of the two functions runs the completion,
  // unless the case never started.
  auto settled = std::make_shared<NitroUpstreamTestCompletion>(std::move(completion));
  const auto unstarted = guarded<std::string>(
      runtime,
      [&](jsi::Runtime& rt) -> std::string {
        auto passed = jsi::Function::createFromHostFunction(rt, jsi::PropNameID::forAscii(rt, "testPassed"), 0,
                                                            [settled](jsi::Runtime&, const jsi::Value&, const jsi::Value*, size_t) {
                                                              (*settled)(nullptr);
                                                              return jsi::Value::undefined();
                                                            });
        auto failed = jsi::Function::createFromHostFunction(
            rt, jsi::PropNameID::forAscii(rt, "testFailed"), 1,
            [settled](jsi::Runtime& rt, const jsi::Value&, const jsi::Value* args, size_t count) {
              std::string reason;
              try {
                reason = count == 0 ? "The case rejected without an error" : describe(rt, args[0]);
              } catch (const std::exception& error) {
                reason = std::string("The case's rejection could not be described: ") + error.what();
              }
              (*settled)(reason.empty() ? "The case rejected with an empty error" : reason.c_str());
              return jsi::Value::undefined();
            });
        auto run = rt.global().getPropertyAsFunction(rt, "runNitroTest");
        auto promise = run.call(rt, jsi::String::createFromUtf8(rt, name)).asObject(rt);
        promise.getPropertyAsFunction(rt, "then").callWithThis(rt, promise, passed, failed);
        return "";
      },
      [](const std::string& reason) { return "The case could not start: " + reason; });
  if (!unstarted.empty())
    (*settled)(unstarted.c_str());
}
