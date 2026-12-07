#include <NucleusReactRuntime/DeviceEventEmitter.hpp>
#include <NucleusReactRuntime/HostCommandBridge.hpp>
#include <NucleusReactRuntime/JavaScriptExecutionContext.hpp>
#include <NucleusReactRuntime/JavaScriptLog.hpp>
#include <NucleusReactRuntime/MountingObserver.hpp>
#include <NucleusReactRuntime/NucleusDeviceInfoModule.hpp>
#include <NucleusReactRuntime/NucleusPlatformTimerRegistry.hpp>
#include <NucleusReactRuntime/NucleusSourceCodeModule.hpp>
#include <NucleusReactRuntime/NucleusAppStateModule.hpp>
#include <NucleusReactRuntime/NucleusAnimationFrameClock.hpp>
#include <NucleusReactRuntime/NucleusAnimationModules.hpp>
#include <NucleusReactRuntime/NucleusNetworkingModules.hpp>
#include <NucleusReactRuntime/ReactRuntimeHost.hpp>
#include <NucleusReactRuntime/ReactRuntimeHostFacade.hpp>
#include <NucleusReactRuntime/RuntimeJSCallInvoker.hpp>
#include <NucleusReactRuntime/TextLayoutManager.hpp>
#include <NucleusReactRuntime/TurboModuleRegistry.hpp>

#include "NucleusBlobModules.hpp"
#include "NucleusDevelopmentModules.hpp"

#include <hermes/hermes.h>
#include <folly/dynamic.h>
#include <folly/json.h>
#include <jsi/JSIDynamic.h>
#include <jsi/jsi-inl.h>
#include <jsi/jsi.h>
#include <react/renderer/componentregistry/ComponentDescriptorProvider.h>
#include <react/renderer/componentregistry/ComponentDescriptorProviderRegistry.h>
#include <react/renderer/componentregistry/native/NativeComponentRegistryBinding.h>
#include <react/featureflags/ReactNativeFeatureFlags.h>
#include <react/featureflags/ReactNativeFeatureFlagsDefaults.h>
#include <react/renderer/components/image/ImageComponentDescriptor.h>
#include <react/renderer/components/image/ImageProps.h>
#include <react/renderer/components/root/RootComponentDescriptor.h>
#include <react/renderer/components/scrollview/ScrollViewComponentDescriptor.h>
#include <react/renderer/components/scrollview/ScrollViewEventEmitter.h>
#include <react/renderer/components/scrollview/ScrollViewProps.h>
#include <react/renderer/components/scrollview/ScrollViewState.h>
#include <react/renderer/components/text/ParagraphComponentDescriptor.h>
#include <react/renderer/components/text/ParagraphState.h>
#include <react/renderer/components/text/RawTextProps.h>
#include <react/renderer/components/text/RawTextComponentDescriptor.h>
#include <react/renderer/components/text/TextComponentDescriptor.h>
#include <react/renderer/components/view/LayoutConformanceComponentDescriptor.h>
#include <react/renderer/components/view/BaseViewProps.h>
#include <react/renderer/components/view/ConcreteViewShadowNode.h>
#include <react/renderer/components/view/ViewEventEmitter.h>
#include <react/renderer/components/view/ViewComponentDescriptor.h>
#include <react/renderer/components/rnreanimated/REASharedTransitionBoundaryComponentDescriptor.h>
#include <react/renderer/components/view/ViewShadowNode.h>
#include <react/renderer/textlayoutmanager/TextLayoutManager.h>
#include <react/renderer/core/EventBeat.h>
#include <react/renderer/core/ConcreteState.h>
#include <react/renderer/core/ShadowNode.h>
#include <react/renderer/mounting/MountingCoordinator.h>
#include <react/coremodules/AppStateModule.h>
#include <jserrorhandler/JsErrorHandler.h>
#include <react/logging/NativeExceptionsManager.h>
#include <react/nativemodule/webperformance/NativePerformance.h>
#include <react/nativemodule/core/ReactCommon/TurboModuleBinding.h>
#include <react/nativemodule/dom/NativeDOM.h>
#include <react/nativemodule/featureflags/NativeReactNativeFeatureFlags.h>
#include <react/nativemodule/microtasks/NativeMicrotasks.h>
#include <react/runtime/nativeviewconfig/LegacyUIManagerConstantsProviderBinding.h>
#include <react/renderer/runtimescheduler/RuntimeScheduler.h>
#include <react/renderer/runtimescheduler/RuntimeSchedulerBinding.h>
#include <react/renderer/scheduler/Scheduler.h>
#include <react/renderer/scheduler/SchedulerDelegate.h>
#include <react/renderer/scheduler/SchedulerToolbox.h>
#include <react/renderer/scheduler/SurfaceHandler.h>
#include <react/renderer/uimanager/AppRegistryBinding.h>
#include <react/renderer/uimanager/UIManagerBinding.h>
#include <react/renderer/graphics/Color.h>
#include <react/runtime/TimerManager.h>
#include <react/utils/ContextContainer.h>
#include <react/renderer/components/rnreanimated/REASharedTransitionBoundaryComponentDescriptor.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstdint>
#include <cstring>
#include <exception>
#include <fstream>
#include <iterator>
#include <limits>
#include <memory>
#include <mutex>
#include <optional>
#include <stdexcept>
#include <string>
#include <string_view>
#include <thread>
#include <unordered_map>
#include <utility>
#include <vector>

namespace {

class NucleusReactNativeFeatureFlags final
    : public facebook::react::ReactNativeFeatureFlagsDefaults {
 public:
  bool useSharedAnimatedBackend() override { return true; }
  // Every uncaught exception takes React Native's C++ pipeline, where the
  // host's listener sees its stack before LogBox claims it.
  bool useAlwaysAvailableJSErrorHandling() override { return true; }
};

void installFeatureFlags() {
  static std::once_flag once;
  std::call_once(once, [] {
    facebook::react::ReactNativeFeatureFlags::override(
        std::make_unique<NucleusReactNativeFeatureFlags>());
  });
}

void logRuntimeHost(const char *message) {
  if (std::getenv("NUCLEUS_RN_HOST_DEBUG") != nullptr) {
    std::fprintf(stderr, "rn-host: %s\n", message);
    std::fflush(stderr);
    return;
  }
#if !defined(NUCLEUS_RN_HOST_DEBUG)
  (void)message;
#else
  std::fprintf(stderr, "rn-host: %s\n", message);
  std::fflush(stderr);
#endif
}

// An exception JavaScript reported through `NativeExceptionsManager`. Its
// message already carries React's component stack.
nucleus::react::JavaScriptLogEntry javaScriptLogEntry(
    const facebook::react::JsErrorHandler::ProcessedError &error) {
  nucleus::react::JavaScriptLogEntry entry;
  entry.level = nucleus::react::JavaScriptLogLevel::Error;
  entry.isException = true;
  entry.message = error.message;
  entry.isFatal = error.isFatal;
  entry.stack.reserve(error.stack.size());
  for (const auto &frame : error.stack) {
    entry.stack.push_back(nucleus::react::JavaScriptStackFrame{
        frame.file.value_or(""),
        frame.methodName,
        frame.lineNumber.value_or(-1),
        frame.column.value_or(-1)});
  }
  return entry;
}

// The same, from the error data `JsErrorHandler` hands its listeners.
nucleus::react::JavaScriptLogEntry javaScriptLogEntry(
    facebook::jsi::Runtime &runtime, const facebook::jsi::Value &data) {
  nucleus::react::JavaScriptLogEntry entry;
  entry.level = nucleus::react::JavaScriptLogLevel::Error;
  entry.isException = true;
  if (!data.isObject()) {
    return entry;
  }
  auto string = [&runtime](const facebook::jsi::Object &object, const char *name) {
    auto value = object.getProperty(runtime, name);
    return value.isString() ? value.getString(runtime).utf8(runtime) : std::string();
  };
  auto integer = [&runtime](const facebook::jsi::Object &object, const char *name) {
    auto value = object.getProperty(runtime, name);
    return value.isNumber() ? static_cast<int>(value.getNumber()) : -1;
  };
  auto error = data.getObject(runtime);
  entry.message = string(error, "message");
  auto isFatal = error.getProperty(runtime, "isFatal");
  entry.isFatal = isFatal.isBool() && isFatal.getBool();
  auto stack = error.getProperty(runtime, "stack");
  if (stack.isObject() && stack.getObject(runtime).isArray(runtime)) {
    auto frames = stack.getObject(runtime).getArray(runtime);
    const auto count = frames.size(runtime);
    entry.stack.reserve(count);
    for (std::size_t index = 0; index < count; ++index) {
      auto frame = frames.getValueAtIndex(runtime, index);
      if (!frame.isObject()) {
        continue;
      }
      auto object = frame.getObject(runtime);
      entry.stack.push_back(nucleus::react::JavaScriptStackFrame{
          string(object, "file"),
          string(object, "methodName"),
          integer(object, "lineNumber"),
          integer(object, "column")});
    }
  }
  return entry;
}

bool isTruthy(facebook::jsi::Runtime &runtime, const facebook::jsi::Value &value) {
  auto boolean = runtime.global().getPropertyAsFunction(runtime, "Boolean");
  return boolean.call(runtime, value).getBool();
}

// A global JavaScript cannot reassign, as React Native's runtime defines its
// `RN$` bindings.
void defineReadOnlyGlobal(
    facebook::jsi::Runtime &runtime, const char *name, facebook::jsi::Value value) {
  auto descriptor = facebook::jsi::Object(runtime);
  descriptor.setProperty(runtime, "value", std::move(value));
  descriptor.setProperty(runtime, "writable", false);
  auto object = runtime.global().getPropertyAsObject(runtime, "Object");
  object.getPropertyAsFunction(runtime, "defineProperty")
      .call(
          runtime,
          runtime.global(),
          facebook::jsi::String::createFromAscii(runtime, name),
          std::move(descriptor));
}

// Where `console` output and reported exceptions go: the embedding host's
// handler, which it may install or replace while the runtime runs. Every
// entry is raised within the runtime owner's call.
struct JavaScriptLogState {
  std::mutex mutex;
  nucleus::react::JavaScriptLogHandler handler;

  void emit(const nucleus::react::JavaScriptLogEntry &entry) {
    nucleus::react::JavaScriptLogHandler current;
    {
      std::lock_guard<std::mutex> lock(mutex);
      current = handler;
    }
    if (current) {
      current(entry);
    }
  }
};

template <typename... Args>
void logRuntimeHostf(const char *format, Args... args) {
  if (std::getenv("NUCLEUS_RN_HOST_DEBUG") != nullptr) {
    std::fprintf(stderr, "rn-host: ");
    std::fprintf(stderr, format, args...);
    std::fprintf(stderr, "\n");
    std::fflush(stderr);
    return;
  }
#if defined(NUCLEUS_RN_HOST_DEBUG)
  std::fprintf(stderr, "rn-host: ");
  std::fprintf(stderr, format, args...);
  std::fprintf(stderr, "\n");
  std::fflush(stderr);
#else
  (void)format;
  ((void)args, ...);
#endif
}

template <typename Fn>
nucleus::react::RuntimeHostResult invokeRuntimeHostEntry(Fn &&fn) noexcept {
  try {
    fn();
    return {};
  } catch (const std::exception &exception) {
    return nucleus::react::RuntimeHostResult::failure(exception.what());
  } catch (...) {
    return nucleus::react::RuntimeHostResult::failure("unknown C++ exception");
  }
}

template <typename Fn>
nucleus::react::RuntimeHostResult invokeRuntimeHostStringEntry(Fn &&fn) noexcept {
  try {
    return nucleus::react::RuntimeHostResult{.stringValue = fn()};
  } catch (const std::exception &exception) {
    return nucleus::react::RuntimeHostResult::failure(exception.what());
  } catch (...) {
    return nucleus::react::RuntimeHostResult::failure("unknown C++ exception");
  }
}

template <typename Fn>
nucleus::react::RuntimeHostResult invokeRuntimeHostUnsignedEntry(Fn &&fn) noexcept {
  try {
    return nucleus::react::RuntimeHostResult{.unsignedValue = fn()};
  } catch (const std::exception &exception) {
    return nucleus::react::RuntimeHostResult::failure(exception.what());
  } catch (...) {
    return nucleus::react::RuntimeHostResult::failure("unknown C++ exception");
  }
}

} // namespace

namespace facebook::react {

const char RCTViewComponentName[] = "RCTView";

class RCTViewShadowNode final
    : public ConcreteViewShadowNode<RCTViewComponentName, ViewShadowNodeProps, ViewEventEmitter> {
 public:
  RCTViewShadowNode(
      const ShadowNodeFragment &fragment,
      const ShadowNodeFamily::Shared &family,
      ShadowNodeTraits traits)
      : ConcreteViewShadowNode(fragment, family, traits) {}

  RCTViewShadowNode(
      const ShadowNode &sourceShadowNode,
      const ShadowNodeFragment &fragment)
      : ConcreteViewShadowNode(sourceShadowNode, fragment) {}
};

class RCTViewComponentDescriptor final
    : public ConcreteComponentDescriptor<RCTViewShadowNode> {
 public:
  using ConcreteShadowNode = RCTViewShadowNode;

  explicit RCTViewComponentDescriptor(
      const ComponentDescriptorParameters &parameters)
      : ConcreteComponentDescriptor(parameters) {}
};

} // namespace facebook::react

namespace {

class FileBuffer final : public facebook::jsi::Buffer {
 public:
  explicit FileBuffer(const char *path) {
    logRuntimeHostf("FileBuffer open path=%s", path);
    std::ifstream in(path, std::ios::binary);
    if (!in) {
      throw std::runtime_error(std::string("failed to open bytecode file: ") + path);
    }
    data_ = std::vector<std::uint8_t>(
        std::istreambuf_iterator<char>(in),
        std::istreambuf_iterator<char>());
    logRuntimeHostf(
        "FileBuffer loaded size=%zu first4=%02x %02x %02x %02x",
        data_.size(),
        data_.size() > 0 ? data_[0] : 0,
        data_.size() > 1 ? data_[1] : 0,
        data_.size() > 2 ? data_[2] : 0,
        data_.size() > 3 ? data_[3] : 0);
  }

  std::size_t size() const override {
    return data_.size();
  }

  const std::uint8_t *data() const override {
    return data_.data();
  }

 private:
  std::vector<std::uint8_t> data_;
};

} // namespace

namespace nucleus::react {

class ReactRuntimeHostImpl final {
 public:
  explicit ReactRuntimeHostImpl(NetworkTransport networkTransport)
      : networkTransport_(makeNetworkTransportOwner(std::move(networkTransport))),
        blobStore_(makeBlobStore()),
        runtime_(facebook::hermes::makeHermesRuntime(
            ::hermes::vm::RuntimeConfig::Builder()
                .withMicrotaskQueue(true)
                .withIntl(true)
                .build())) {
    // Construction runs JavaScript and installs bindings: it is the owner's
    // first call.
    const JavaScriptExecutionContext::Scope ownerCall(executionContext_);
    installFeatureFlags();
    logRuntimeHostf("ReactRuntimeHostImpl constructed this=%p runtime=%p", this, runtime_.get());
    if (runtime_ == nullptr) {
      throw std::runtime_error("failed to create Hermes runtime");
    }
    // React Native's C++ error pipeline, which every uncaught exception
    // takes. The host's listener logs each one, before LogBox, registered
    // later, takes it over in development. What remains is the default
    // action, which on Nucleus is that log.
    jsErrorHandler_ = std::make_shared<facebook::react::JsErrorHandler>(
        [](facebook::jsi::Runtime &,
           const facebook::react::JsErrorHandler::ProcessedError &) {});
    jsErrorHandler_->registerErrorListener(
        [log = javaScriptLog_](
            facebook::jsi::Runtime &runtime, facebook::jsi::Value data) {
          log->emit(javaScriptLogEntry(runtime, data));
        });
    jsInvoker_ = std::make_shared<RuntimeJSCallInvoker>(
        *runtime_,
        executionContext_,
        [errors = jsErrorHandler_](
            facebook::jsi::Runtime &runtime, facebook::jsi::JSError &error) {
          errors->handleError(runtime, error, true);
        });
    installBlobCollectorProvider(*runtime_, blobStore_);
    animationFrameClock_ =
        std::make_shared<NucleusAnimationFrameClock>(*runtime_);
    deviceEventEmitter_ =
        std::make_shared<DeviceEventEmitter>(*runtime_, jsInvoker_);
    // Mutable backing store for `NucleusDeviceInfoModule::getConstants`.
    // Swift updates it via `setDisplayMetrics`; the TurboModule reads
    // it on every JS-side `Dimensions.get()` lookup.
    displayMetricsState_ = std::make_shared<DisplayMetricsState>();
    sourceCodeState_ = std::make_shared<SourceCodeState>();
    appStateState_ = std::make_shared<AppStateState>();
    // TimerManager owns ordinary timer globals. Timer fires arrive on the
    // registry's worker thread and are queued for the owner through
    // `jsInvoker_`. Each dispatched callback drains microtasks so React's
    // commit phase observes Promise resolutions queued by user code. The
    // presentation clock replaces TimerManager's requestAnimationFrame
    // globals below.
    auto timerRegistry = std::make_unique<NucleusPlatformTimerRegistry>(
        [this](uint32_t id) {
          if (timerManager_ != nullptr) {
            timerManager_->callTimer(static_cast<facebook::react::TimerHandle>(id));
          }
        });
    timerManager_ = std::make_unique<facebook::react::TimerManager>(
        std::move(timerRegistry));
    timerManager_->setRuntimeExecutor(
        [invoker = jsInvoker_](
            std::function<void(facebook::jsi::Runtime &)> &&fn) {
          invoker->invokeAsync(
              [fn = std::move(fn)](facebook::jsi::Runtime &rt) mutable {
                fn(rt);
                rt.drainMicrotasks();
              });
        });
    installNativeLoggingHook();
    logRuntimeHost("installHostRuntimeBindings begin");
    installHostRuntimeBindings();
    logRuntimeHost("installHostRuntimeBindings end");
  }

  ~ReactRuntimeHostImpl() {
    const JavaScriptExecutionContext::Scope ownerCall(executionContext_);
    // Retire presentation callbacks and the timer worker before any other
    // shutdown so neither can race the JS queue or runtime teardown. Both
    // registries hold jsi::Functions that must be destroyed while runtime_
    // remains alive.
    if (animationModules_ != nullptr) {
      animationModules_->shutdown();
    }
    if (animationFrameClock_ != nullptr) {
      animationFrameClock_->shutdown();
    }
    if (timerManager_ != nullptr) {
      timerManager_->quit();
    }
    turboModuleRegistry_.clearModules();
    if (deviceEventEmitter_ != nullptr) {
      deviceEventEmitter_->shutdown();
    }
    if (jsInvoker_ != nullptr) {
      jsInvoker_->shutdown();
    }
  }

  std::shared_ptr<RuntimeJSCallInvoker> jsInvoker() const { return jsInvoker_; }
  std::shared_ptr<DeviceEventEmitter> deviceEventEmitter() const {
    return deviceEventEmitter_;
  }
  const JavaScriptExecutionContext &executionContext() const { return executionContext_; }

  // One call from the owner. JavaScript work queued during it (Fabric's event
  // loop, events, module callbacks) runs when the outermost call's own work
  // finishes, as React Native runs it on the JavaScript thread's next turn,
  // never nested inside the code that queued it.
  class OwnerCall final {
   public:
    explicit OwnerCall(ReactRuntimeHostImpl &host) noexcept
        : host_(host),
          outermost_(!host.executionContext_.isCurrent()),
          scope_(host.executionContext_) {}
    ~OwnerCall() {
      if (outermost_) {
        host_.finishTurn();
      }
    }
    OwnerCall(const OwnerCall &) = delete;
    OwnerCall &operator=(const OwnerCall &) = delete;

   private:
    ReactRuntimeHostImpl &host_;
    bool outermost_;
    JavaScriptExecutionContext::Scope scope_;
  };

  OwnerCall beginOwnerCall() noexcept { return OwnerCall(*this); }

  void finishTurn() noexcept {
    if (jsInvoker_ == nullptr || jsInvoker_->isShutdown()) {
      return;
    }
    try {
      jsInvoker_->drainPending();
    } catch (const std::exception &exception) {
      logRuntimeHostf("finishing the owner's turn failed: %s", exception.what());
    }
  }

  std::size_t drainPendingJSCalls() {
    if (jsInvoker_ == nullptr) {
      return 0;
    }
    return jsInvoker_->drainPending();
  }

  void setJSWorkWakeHandler(RuntimeJSCallInvoker::JSWorkWake wake) {
    if (jsInvoker_ == nullptr) {
      return;
    }
    jsInvoker_->setWakeHandler(std::move(wake));
  }

  void setAnimationFrameScheduler(
      NucleusAnimationFrameClock::RequestFrame requestFrame,
      NucleusAnimationFrameClock::CancelFrame cancelFrame) {
    animationFrameClock_->setScheduler(
        std::move(requestFrame), std::move(cancelFrame));
  }

  void deliverAnimationFrame(std::uint64_t timestampNanoseconds) {
    animationFrameClock_->deliver(timestampNanoseconds);
    runtime_->drainMicrotasks();
  }

  void evaluateJavaScriptSource(const char *source, const char *sourceUrl) {
    setSourceURL(sourceUrl == nullptr ? "" : sourceUrl);
    auto buffer = std::make_shared<facebook::jsi::StringBuffer>(
        source == nullptr ? std::string() : std::string(source));
    runtime_->evaluateJavaScript(
        buffer, sourceUrl == nullptr ? "" : sourceUrl);
    runtime_->drainMicrotasks();
    markRuntimeReady();
  }

  std::string evaluateJavaScriptForString(const char *source, const char *sourceUrl) {
    auto buffer = std::make_shared<facebook::jsi::StringBuffer>(
        source == nullptr ? std::string() : std::string(source));
    auto value = runtime_->evaluateJavaScript(
        buffer, sourceUrl == nullptr ? "" : sourceUrl);
    runtime_->drainMicrotasks();
    if (value.isString()) {
      return value.getString(*runtime_).utf8(*runtime_);
    }
    if (value.isUndefined() || value.isNull()) {
      return {};
    }
    return value.toString(*runtime_).utf8(*runtime_);
  }

  void emitDeviceEvent(const char *name, const char *payloadJson) {
    if (deviceEventEmitter_ == nullptr || name == nullptr) {
      return;
    }
    folly::dynamic payload = nullptr;
    if (payloadJson != nullptr && payloadJson[0] != '\0') {
      try {
        payload = folly::parseJson(payloadJson);
      } catch (const std::exception &exception) {
        logRuntimeHostf(
            "emitDeviceEvent JSON parse failed name=%s error=%s",
            name,
            exception.what());
        return;
      }
    }
    deviceEventEmitter_->emit(std::string(name), std::move(payload));
  }

  void setCommandHandler(HostCommandHandler::HostCommand handler) {
    commandHandler_->set(std::move(handler));
  }

  // Bridgeless `callFunctionOnModule`: the module is the value its
  // registered factory returns, resolved on first call and kept until the
  // name is registered again.
  void callFunctionOnModule(
      const std::string &moduleName,
      const std::string &methodName,
      const std::string &argumentsJson) {
    auto resolved = resolvedCallableModules_.find(moduleName);
    if (resolved == resolvedCallableModules_.end()) {
      auto factory = callableModules_.find(moduleName);
      if (factory == callableModules_.end()) {
        throw std::runtime_error(
            "callable module " + moduleName + " is not registered");
      }
      auto module = factory->second.call(*runtime_);
      if (!module.isObject()) {
        throw std::runtime_error(
            "callable module " + moduleName + " did not return an object");
      }
      resolved = resolvedCallableModules_
                     .emplace(moduleName, module.getObject(*runtime_))
                     .first;
    }
    auto &module = resolved->second;
    auto method = module.getPropertyAsFunction(*runtime_, methodName.c_str());
    auto arguments = argumentsJson.empty() ? folly::dynamic::array()
                                           : folly::parseJson(argumentsJson);
    if (!arguments.isArray()) {
      throw std::invalid_argument("callable module arguments must be a JSON array");
    }
    std::vector<facebook::jsi::Value> values;
    values.reserve(arguments.size());
    for (const auto &argument : arguments) {
      values.push_back(facebook::jsi::valueFromDynamic(*runtime_, argument));
    }
    method.callWithThis(
        *runtime_,
        module,
        static_cast<const facebook::jsi::Value *>(values.data()),
        values.size());
    runtime_->drainMicrotasks();
  }

  // Registers React Native's development modules against `handler`. Called
  // before the development bundle evaluates; a runtime that never enables
  // development has no `DevSettings`, `LogBox`, or `DevLoadingView`, as in a
  // release build.
  void enableDevelopment(nucleus::react::DevelopmentHandler handler) {
    auto shared = std::make_shared<const nucleus::react::DevelopmentHandler>(
        std::move(handler));
    turboModuleRegistry_.add(
        "DevSettings",
        [shared](std::shared_ptr<facebook::react::CallInvoker> invoker) {
          return std::make_shared<NucleusDevSettingsModule>(std::move(invoker), shared);
        });
    turboModuleRegistry_.add(
        "LogBox",
        [shared](std::shared_ptr<facebook::react::CallInvoker> invoker) {
          return std::make_shared<NucleusLogBoxModule>(std::move(invoker), shared);
        });
    turboModuleRegistry_.add(
        "DevLoadingView",
        [shared](std::shared_ptr<facebook::react::CallInvoker> invoker) {
          return std::make_shared<NucleusDevLoadingViewModule>(std::move(invoker), shared);
        });
  }

  void setAppState(const char *state) {
    const std::string next = state == nullptr ? "active" : state;
    if (next != "active" && next != "inactive" && next != "background") {
      throw std::invalid_argument("app state must be active, inactive, or background");
    }
    {
      std::lock_guard<std::mutex> lock(appStateState_->mutex);
      if (appStateState_->value == next) return;
      appStateState_->value = next;
    }
    const auto payload = "{\"app_state\":\"" + next + "\"}";
    emitDeviceEvent("appStateDidChange", payload.c_str());
  }

  void evaluateBytecode(const char *path) {
    setSourceURL(path == nullptr ? "" : path);
    logRuntimeHostf("evaluateBytecode begin this=%p runtime=%p path=%s", this, runtime_.get(), path);
    auto bytecode = std::make_shared<FileBuffer>(path);
    logRuntimeHostf("evaluateJavaScript begin buffer=%p size=%zu", bytecode.get(), bytecode->size());
    runtime_->evaluateJavaScript(bytecode, path);
    runtime_->drainMicrotasks();
    logRuntimeHost("evaluateJavaScript end");
    markRuntimeReady();
  }

  // Once the bundle has run, JavaScript reports errors through its own
  // `ExceptionsManager` pipeline, as React Native's runtime decides.
  void setJavaScriptLogHandler(nucleus::react::JavaScriptLogHandler handler) {
    std::lock_guard<std::mutex> lock(javaScriptLog_->mutex);
    javaScriptLog_->handler = std::move(handler);
  }

  // Runs `body`, which calls into JavaScript, reporting an exception that
  // escapes it as a fatal JavaScript error, as React Native's runtime
  // executor does for every call it makes.
  template <typename Body>
  void reportingJavaScriptErrors(Body &&body) {
    try {
      body();
    } catch (facebook::jsi::JSError &error) {
      jsErrorHandler_->handleError(*runtime_, error, true);
    }
  }

  void markRuntimeReady() {
    if (!jsErrorHandler_->hasHandledFatalError()) {
      jsErrorHandler_->setRuntimeReady();
    }
  }

  void installFabricRuntime() {
    if (fabric_ != nullptr) {
      logRuntimeHost("installFabricRuntime skipped existing");
      return;
    }
    if (!textMeasure_) {
      throw std::runtime_error(
          "installFabricRuntime requires setTextMeasureFunction first");
    }
    logRuntimeHostf("installFabricRuntime begin this=%p runtime=%p", this, runtime_.get());
    auto textMeasure = std::move(textMeasure_);
    fabric_ = std::make_unique<FabricRuntime>(
        *runtime_,
        executionContext_,
        jsInvoker_,
        std::move(textMeasure),
        animationFrameClock_,
        [errors = jsErrorHandler_](
            facebook::jsi::Runtime &runtime, facebook::jsi::JSError &error) {
          errors->handleError(runtime, error, true);
        });
    if (mountingObserver_ != nullptr) {
      fabric_->setMountingObserver(mountingObserver_);
    }
    logRuntimeHostf("installFabricRuntime end fabric=%p", fabric_.get());
  }

  void registerSurface(int surfaceId) {
    if (fabric_ == nullptr) {
      throw std::runtime_error("Fabric runtime is not installed");
    }
    fabric_->registerSurface(surfaceId);
  }

  void configureSurface(int surfaceId, double width, double height) {
    if (fabric_ == nullptr) {
      throw std::runtime_error("Fabric runtime is not installed");
    }
    fabric_->configureSurface(surfaceId, width, height);
  }

  void stopSurface(int surfaceId) {
    if (fabric_ == nullptr) {
      return;
    }
    fabric_->stopSurface(surfaceId);
  }

  void runApplication(int surfaceId, const char *appKey) {
    if (fabric_ == nullptr) {
      throw std::runtime_error("Fabric runtime is not installed");
    }
    facebook::react::AppRegistryBinding::startSurface(
        *runtime_,
        static_cast<facebook::react::SurfaceId>(surfaceId),
        appKey == nullptr ? "" : appKey,
        folly::dynamic::object(),
        facebook::react::DisplayMode::Visible);
    runtime_->drainMicrotasks();
  }

  void dispatchTouch(nucleus::react::TouchPhase phase, const nucleus::react::TouchInput &touch) {
    if (fabric_ == nullptr) {
      throw std::runtime_error("Fabric runtime is not installed");
    }
    fabric_->dispatchTouch(phase, touch);
    runtime_->drainMicrotasks();
  }

  void dispatchPointer(
      nucleus::react::PointerPhase phase,
      const nucleus::react::PointerInput &pointer) {
    if (fabric_ == nullptr) {
      throw std::runtime_error("Fabric runtime is not installed");
    }
    fabric_->dispatchPointer(phase, pointer);
    runtime_->drainMicrotasks();
  }

  void dispatchScrollEvent(
      int tag,
      nucleus::react::ScrollEventType type,
      const nucleus::react::ScrollMetrics &metrics) {
    if (fabric_ == nullptr) {
      throw std::runtime_error("Fabric runtime is not installed");
    }
    fabric_->dispatchScrollEvent(tag, type, metrics);
    runtime_->drainMicrotasks();
  }

  void updateScrollContentOffset(int tag, double x, double y) {
    if (fabric_ == nullptr) {
      throw std::runtime_error("Fabric runtime is not installed");
    }
    fabric_->updateScrollContentOffset(tag, x, y);
  }

  nucleus::react::ReactRuntimeHostFacade::ResponderState responderState(int surfaceId) const {
    if (fabric_ == nullptr) {
      return {};
    }
    return fabric_->responderState(surfaceId);
  }

  std::size_t surfaceCount() const {
    if (fabric_ == nullptr) {
      return 0;
    }
    return fabric_->surfaceCount();
  }

  nucleus::react::FabricMountReport readFabricMountReport() const {
    if (fabric_ == nullptr) {
      return {};
    }
    return fabric_->report();
  }

  void setMountingObserver(std::shared_ptr<nucleus::react::MountingObserver> observer) {
    mountingObserver_ = std::move(observer);
    if (fabric_ != nullptr) {
      fabric_->setMountingObserver(mountingObserver_);
    }
  }

  void setDisplayMetrics(double width, double height, double scale, double fontScale) {
    if (displayMetricsState_ == nullptr) {
      return;
    }
    std::lock_guard<std::mutex> lock(displayMetricsState_->mutex);
    displayMetricsState_->windowWidth = width;
    displayMetricsState_->windowHeight = height;
    displayMetricsState_->scale = scale > 0.0 ? scale : 1.0;
    displayMetricsState_->fontScale = fontScale > 0.0 ? fontScale : 1.0;
  }

  void setTextMeasureFunction(nucleus::react::TextMeasureFunction measure) {
    if (fabric_ != nullptr) {
      // Re-keying the context container after Fabric installation is unsupported.
      return;
    }
    textMeasure_ = std::move(measure);
  }

 private:
  class ConstantsTurboModule final : public facebook::react::TurboModule {
   public:
    using ConstantsFactory = std::function<facebook::jsi::Object(facebook::jsi::Runtime &)>;

    ConstantsTurboModule(
        std::string name,
        std::shared_ptr<facebook::react::CallInvoker> jsInvoker,
        ConstantsFactory constantsFactory)
        : facebook::react::TurboModule(std::move(name), std::move(jsInvoker)),
          constantsFactory_(std::move(constantsFactory)) {}

    facebook::jsi::Value get(
        facebook::jsi::Runtime &runtime,
        const facebook::jsi::PropNameID &propName) override {
      const auto name = propName.utf8(runtime);
      if (name == "getConstants") {
        return facebook::jsi::Function::createFromHostFunction(
            runtime,
            propName,
            0,
            [factory = constantsFactory_](
                facebook::jsi::Runtime &runtime,
                const facebook::jsi::Value &,
                const facebook::jsi::Value *,
                std::size_t) -> facebook::jsi::Value {
              return factory(runtime);
            });
      }
      return facebook::jsi::Value::undefined();
    }

   private:
    ConstantsFactory constantsFactory_;
  };

  // Fabric's event beat, delivering queued events on the JavaScript thread's
  // next turn, as React Native's run-loop event beat delivers them once per
  // turn of the UI run loop: never inside the code that dispatched them, such
  // as React's commit emitting `onLayout`.
  //
  // A synchronous request is delivered the same way. React Native answers one
  // by blocking the UI thread on the JavaScript thread; on Nucleus the owner
  // is both, so nothing waits for it.
  class OwnerTurnEventBeat final : public facebook::react::EventBeat {
   public:
    OwnerTurnEventBeat(
        std::shared_ptr<OwnerBox> ownerBox,
        facebook::react::RuntimeScheduler &runtimeScheduler,
        std::shared_ptr<RuntimeJSCallInvoker> jsInvoker)
        : EventBeat(ownerBox, runtimeScheduler),
          beatOwner_(std::move(ownerBox)),
          jsInvoker_(std::move(jsInvoker)) {}

    void request() const override {
      EventBeat::request();
      if (induceQueued_.exchange(true)) {
        return;
      }
      jsInvoker_->invokeAsync(
          [this, ownerBox = beatOwner_](facebook::jsi::Runtime &) {
            // The beat lives as long as the dispatcher that owns it.
            if (ownerBox->owner.lock() == nullptr) {
              return;
            }
            induceQueued_ = false;
            induce();
          });
    }

    void requestSynchronous(facebook::react::Tag /*tag*/) const override {
      request();
    }

   private:
    std::shared_ptr<OwnerBox> beatOwner_;
    std::shared_ptr<RuntimeJSCallInvoker> jsInvoker_;
    mutable std::atomic<bool> induceQueued_{false};
  };

  class NucleusMountingObserver final {
   public:
    NucleusMountingObserver() = default;

    nucleus::react::FabricMountReport report() const {
      return {
          static_cast<unsigned int>(transactionCount_),
          static_cast<unsigned int>(eventCount_),
      };
    }

    void setObserver(std::shared_ptr<nucleus::react::MountingObserver> observer) {
      observer_ = std::move(observer);
    }

    // A command React dispatched to a mounted view, after the transactions
    // already captured.
    void dispatchCommand(
        const facebook::react::ShadowView &shadowView,
        const std::string &name,
        const folly::dynamic &arguments) {
      if (observer_ == nullptr) {
        return;
      }
      observer_->didDispatchCommand(
          static_cast<std::int32_t>(shadowView.surfaceId),
          static_cast<std::int32_t>(shadowView.tag),
          name,
          folly::toJson(arguments));
    }

    void captureTransaction(
        const std::shared_ptr<const facebook::react::MountingCoordinator> &mountingCoordinator) {
      const auto surfaceId = mountingCoordinator->getSurfaceId();
      logRuntimeHostf(
          "captureTransaction begin coordinator=%p surface=%d",
          mountingCoordinator.get(),
          surfaceId);
      auto transaction = mountingCoordinator->pullTransaction(false);
      if (!transaction.has_value()) {
        logRuntimeHost("captureTransaction no transaction");
        return;
      }
      const auto &mutations = transaction->getMutations();
      logRuntimeHostf(
          "captureTransaction pulled mutations=%zu",
          mutations.size());
      transactionCount_ += 1;
      std::size_t mutationIndex = 0;
      for (const auto &mutation : mutations) {
        recordMountedView(mutation);
        const auto &shadowView = activeShadowView(mutation);
        logRuntimeHostf(
            "captureTransaction mutation[%zu] type=%s tag=%d parent=%d component=%s props=%p",
            mutationIndex,
            typeName(mutation.type),
            tagOrMissing(shadowView),
            mutation.parentTag,
            shadowView.componentName == nullptr ? "<null>" : shadowView.componentName,
            shadowView.props.get());
        emitEvent(surfaceId, mutation);
        eventCount_ += 1;
        mutationIndex += 1;
      }
      if (observer_ != nullptr) {
        observer_->didFinishTransaction(static_cast<std::int32_t>(surfaceId));
      }
      logRuntimeHostf(
          "captureTransaction end transactions=%zu events=%zu",
          transactionCount_,
          eventCount_);
    }

    // The latest mounted shadow view of a live tag: the event emitter that
    // input targets, and the props Reanimated's synchronous updates clone.
    std::optional<facebook::react::ShadowView> mountedView(facebook::react::Tag tag) const {
      std::lock_guard<std::mutex> lock(viewsMutex_);
      auto found = views_.find(tag);
      if (found == views_.end()) {
        return std::nullopt;
      }
      return found->second;
    }

    // Applies props React Native updated outside a commit (Reanimated's
    // UI-thread animation) to the mounted view through the same translation
    // as a committed update, as one single-mutation transaction.
    void applySynchronousUpdate(const facebook::react::ShadowView &shadowView) {
      {
        std::lock_guard<std::mutex> lock(viewsMutex_);
        auto found = views_.find(shadowView.tag);
        if (found == views_.end()) {
          return;
        }
        found->second = shadowView;
      }
      if (observer_ == nullptr) {
        return;
      }
      nucleus::react::MountMutation out{};
      out.surfaceId = static_cast<std::int32_t>(shadowView.surfaceId);
      out.type = nucleus::react::MountEventType::Update;
      out.tag = shadowView.tag;
      out.parentTag = -1;
      out.oldTag = shadowView.tag;
      out.newTag = shadowView.tag;
      out.index = -1;
      fillComponentContent(out, shadowView, false);
      observer_->didMount(out);
      observer_->didFinishTransaction(out.surfaceId);
    }

   private:
    void recordMountedView(const facebook::react::ShadowViewMutation &mutation) {
      std::lock_guard<std::mutex> lock(viewsMutex_);
      switch (mutation.type) {
        case facebook::react::ShadowViewMutation::Create:
        case facebook::react::ShadowViewMutation::Update:
          views_[mutation.newChildShadowView.tag] = mutation.newChildShadowView;
          break;
        case facebook::react::ShadowViewMutation::Delete:
          views_.erase(mutation.oldChildShadowView.tag);
          break;
        case facebook::react::ShadowViewMutation::Insert:
        case facebook::react::ShadowViewMutation::Remove:
          break;
      }
    }

    enum class EventType : int {
      Create = 1,
      Delete = 2,
      Insert = 3,
      Remove = 4,
      Update = 5,
    };

    enum class TextAlignmentValue : int {
      Natural = 0,
      Leading = 1,
      Center = 2,
      Trailing = 3,
    };

    enum class LineBreakModeValue : int {
      Clipping = 0,
      TruncatingTail = 1,
      WordWrapping = 2,
    };

    struct TextPayload final {
      bool hasAttributes{false};
      std::string fontFamily;
      float fontSize{14.0f};
      int fontWeight{400};
      int fontSlant{0};
      bool hasTextColor{false};
      float textRed{1.0f};
      float textGreen{1.0f};
      float textBlue{1.0f};
      float textAlpha{1.0f};
      double lineHeight{0.0};
      TextAlignmentValue alignment{TextAlignmentValue::Natural};
      int maximumNumberOfLines{1};
      LineBreakModeValue lineBreakMode{LineBreakModeValue::Clipping};
    };

    static const facebook::react::ShadowView &activeShadowView(
        const facebook::react::ShadowViewMutation &mutation) {
      switch (mutation.type) {
        case facebook::react::ShadowViewMutation::Delete:
        case facebook::react::ShadowViewMutation::Remove:
          return mutation.oldChildShadowView;
        case facebook::react::ShadowViewMutation::Create:
        case facebook::react::ShadowViewMutation::Insert:
        case facebook::react::ShadowViewMutation::Update:
          return mutation.newChildShadowView;
      }
    }

    static EventType eventType(facebook::react::ShadowViewMutation::Type type) {
      switch (type) {
        case facebook::react::ShadowViewMutation::Create:
          return EventType::Create;
        case facebook::react::ShadowViewMutation::Delete:
          return EventType::Delete;
        case facebook::react::ShadowViewMutation::Insert:
          return EventType::Insert;
        case facebook::react::ShadowViewMutation::Remove:
          return EventType::Remove;
        case facebook::react::ShadowViewMutation::Update:
          return EventType::Update;
      }
    }

    static const char *typeName(facebook::react::ShadowViewMutation::Type type) {
      switch (eventType(type)) {
        case EventType::Create:
          return "Create";
        case EventType::Delete:
          return "Delete";
        case EventType::Insert:
          return "Insert";
        case EventType::Remove:
          return "Remove";
        case EventType::Update:
          return "Update";
      }
    }

    static int tagOrMissing(const facebook::react::ShadowView &shadowView) {
      return shadowView.componentHandle == 0 ? -1 : shadowView.tag;
    }

    static nucleus::react::MountComponentKind mountComponentKind(
        const facebook::react::ShadowView &shadowView) {
      if (shadowView.componentName == nullptr) {
        return nucleus::react::MountComponentKind::Other;
      }
      const std::string_view componentName(shadowView.componentName);
      if (componentName == "RootView") {
        return nucleus::react::MountComponentKind::Root;
      }
      if (componentName == "View" || componentName == "RCTView") {
        return nucleus::react::MountComponentKind::View;
      }
      if (componentName == "Paragraph" || componentName == "RCTParagraph" ||
          componentName == "Text" || componentName == "RCTText" ||
          componentName == "RawText" || componentName == "RCTRawText") {
        return nucleus::react::MountComponentKind::Text;
      }
      if (componentName == "Image" || componentName == "RCTImage") {
        return nucleus::react::MountComponentKind::Image;
      }
      if (componentName == "ScrollView") {
        return nucleus::react::MountComponentKind::ScrollView;
      }
      return nucleus::react::MountComponentKind::Other;
    }

    static const facebook::react::BaseViewProps *viewProps(
        const facebook::react::ShadowView &shadowView,
        nucleus::react::MountComponentKind kind) {
      if (shadowView.props == nullptr || shadowView.componentName == nullptr) {
        return nullptr;
      }
      if (kind == nucleus::react::MountComponentKind::Text) {
        const std::string_view componentName(shadowView.componentName);
        if (componentName != "Paragraph" &&
            componentName != "RCTParagraph") {
          return nullptr;
        }
      } else if (
          kind != nucleus::react::MountComponentKind::Root &&
          kind != nucleus::react::MountComponentKind::View &&
          kind != nucleus::react::MountComponentKind::Image &&
          kind != nucleus::react::MountComponentKind::ScrollView) {
        return nullptr;
      }
      return static_cast<const facebook::react::BaseViewProps *>(shadowView.props.get());
    }

    static const facebook::react::ImageProps *imageProps(
        const facebook::react::ShadowView &shadowView,
        nucleus::react::MountComponentKind kind) {
      if (shadowView.props == nullptr ||
          kind != nucleus::react::MountComponentKind::Image) {
        return nullptr;
      }
      return static_cast<const facebook::react::ImageProps *>(shadowView.props.get());
    }

    // A scroll view's props and the content size its Fabric state holds.
    static std::optional<nucleus::react::ScrollViewContent> scrollViewContent(
        const facebook::react::ShadowView &shadowView,
        nucleus::react::MountComponentKind kind) {
      if (kind != nucleus::react::MountComponentKind::ScrollView || shadowView.props == nullptr) {
        return std::nullopt;
      }
      const auto &props =
          static_cast<const facebook::react::ScrollViewProps &>(*shadowView.props);
      nucleus::react::ScrollViewContent content{};
      if (shadowView.state != nullptr) {
        const auto state = std::static_pointer_cast<
            const facebook::react::ConcreteState<facebook::react::ScrollViewState>>(
            shadowView.state);
        const auto size = state->getData().getContentSize();
        content.contentWidth = size.width;
        content.contentHeight = size.height;
      }
      content.scrollEnabled = props.scrollEnabled;
      content.horizontal = props.horizontal;
      content.showsHorizontalScrollIndicator = props.showsHorizontalScrollIndicator;
      content.showsVerticalScrollIndicator = props.showsVerticalScrollIndicator;
      content.pagingEnabled = props.pagingEnabled;
      content.snapToInterval = props.snapToInterval;
      content.snapToOffsets.assign(props.snapToOffsets.begin(), props.snapToOffsets.end());
      content.snapToStart = props.snapToStart;
      content.snapToEnd = props.snapToEnd;
      content.snapToAlignment = nucleus::react::SnapAlignment::Start;
      if (props.snapToAlignment.has_value()) {
        switch (*props.snapToAlignment) {
          case facebook::react::ScrollViewSnapToAlignment::Start:
            content.snapToAlignment = nucleus::react::SnapAlignment::Start;
            break;
          case facebook::react::ScrollViewSnapToAlignment::Center:
            content.snapToAlignment = nucleus::react::SnapAlignment::Center;
            break;
          case facebook::react::ScrollViewSnapToAlignment::End:
            content.snapToAlignment = nucleus::react::SnapAlignment::End;
            break;
        }
      }
      content.disableIntervalMomentum = props.disableIntervalMomentum;
      content.contentInset = nucleus::react::EdgeInsets{
          .top = props.contentInset.top,
          .left = props.contentInset.left,
          .bottom = props.contentInset.bottom,
          .right = props.contentInset.right,
      };
      content.initialContentOffsetX = props.contentOffset.x;
      content.initialContentOffsetY = props.contentOffset.y;
      content.scrollEventThrottle = props.scrollEventThrottle;
      return content;
    }

    static const facebook::react::RawTextProps *rawTextProps(
        const facebook::react::ShadowView &shadowView) {
      if (shadowView.props == nullptr || shadowView.componentName == nullptr) {
        return nullptr;
      }
      const std::string_view componentName(shadowView.componentName);
      if (componentName != "RawText" && componentName != "RCTRawText") {
        return nullptr;
      }
      return static_cast<const facebook::react::RawTextProps *>(shadowView.props.get());
    }

    static std::string textContent(
        const facebook::react::ShadowView &shadowView,
        nucleus::react::MountComponentKind kind) {
      if (kind != nucleus::react::MountComponentKind::Text) {
        return "";
      }
      if (const auto *props = rawTextProps(shadowView)) {
        return props->text;
      }
      if (shadowView.state == nullptr || shadowView.componentName == nullptr) {
        return "";
      }
      const std::string_view componentName(shadowView.componentName);
      if (componentName != "Paragraph" && componentName != "RCTParagraph") {
        return "";
      }
      auto paragraphState =
          std::static_pointer_cast<const facebook::react::ConcreteState<facebook::react::ParagraphState>>(
              shadowView.state);
      return paragraphState->getData().attributedString.getString();
    }

    static const facebook::react::ParagraphState *paragraphData(
        const facebook::react::ShadowView &shadowView,
        nucleus::react::MountComponentKind kind) {
      if (kind != nucleus::react::MountComponentKind::Text) {
        return nullptr;
      }
      if (shadowView.state == nullptr || shadowView.componentName == nullptr) {
        return nullptr;
      }
      const std::string_view componentName(shadowView.componentName);
      if (componentName != "Paragraph" && componentName != "RCTParagraph") {
        return nullptr;
      }
      auto paragraphState =
          std::static_pointer_cast<const facebook::react::ConcreteState<facebook::react::ParagraphState>>(
              shadowView.state);
      return &paragraphState->getData();
    }

    static TextAlignmentValue textAlignmentValue(
        const std::optional<facebook::react::TextAlignment> &alignment) {
      if (!alignment.has_value()) {
        return TextAlignmentValue::Natural;
      }
      switch (*alignment) {
        case facebook::react::TextAlignment::Center:
          return TextAlignmentValue::Center;
        case facebook::react::TextAlignment::Right:
          return TextAlignmentValue::Trailing;
        case facebook::react::TextAlignment::Left:
          return TextAlignmentValue::Leading;
        case facebook::react::TextAlignment::Natural:
        case facebook::react::TextAlignment::Justified:
        default:
          return TextAlignmentValue::Natural;
      }
    }

    static LineBreakModeValue lineBreakModeValue(
        const std::optional<facebook::react::LineBreakMode> &lineBreakMode,
        facebook::react::EllipsizeMode ellipsizeMode) {
      if (lineBreakMode.has_value()) {
        switch (*lineBreakMode) {
          case facebook::react::LineBreakMode::Tail:
            return LineBreakModeValue::TruncatingTail;
          case facebook::react::LineBreakMode::Word:
          case facebook::react::LineBreakMode::Char:
            return LineBreakModeValue::WordWrapping;
          case facebook::react::LineBreakMode::Clip:
          case facebook::react::LineBreakMode::Head:
          case facebook::react::LineBreakMode::Middle:
          default:
            return LineBreakModeValue::Clipping;
        }
      }
      return ellipsizeMode == facebook::react::EllipsizeMode::Tail
          ? LineBreakModeValue::TruncatingTail
          : LineBreakModeValue::Clipping;
    }

    static TextPayload textPayload(
        const facebook::react::ShadowView &shadowView,
        nucleus::react::MountComponentKind kind) {
      TextPayload payload;
      const auto *data = paragraphData(shadowView, kind);
      if (data == nullptr) {
        return payload;
      }

      payload.hasAttributes = true;
      payload.maximumNumberOfLines = data->paragraphAttributes.maximumNumberOfLines > 0
          ? data->paragraphAttributes.maximumNumberOfLines
          : 1;
      payload.lineBreakMode = lineBreakModeValue(std::nullopt, data->paragraphAttributes.ellipsizeMode);

      const facebook::react::TextAttributes *attributes = &data->attributedString.getBaseTextAttributes();
      for (const auto &fragment : data->attributedString.getFragments()) {
        if (!fragment.isAttachment() && !fragment.string.empty()) {
          attributes = &fragment.textAttributes;
          break;
        }
      }

      payload.fontFamily = attributes->fontFamily;
      if (!std::isnan(attributes->fontSize) && attributes->fontSize > 0.0f) {
        payload.fontSize = attributes->fontSize;
      }
      if (attributes->fontWeight.has_value()) {
        payload.fontWeight = static_cast<int>(*attributes->fontWeight);
      }
      if (attributes->fontStyle.has_value()) {
        switch (*attributes->fontStyle) {
          case facebook::react::FontStyle::Italic:
            payload.fontSlant = 1;
            break;
          case facebook::react::FontStyle::Oblique:
            payload.fontSlant = 2;
            break;
          case facebook::react::FontStyle::Normal:
          default:
            payload.fontSlant = 0;
            break;
        }
      }
      if (attributes->foregroundColor) {
        const auto color = facebook::react::colorComponentsFromColor(attributes->foregroundColor);
        payload.hasTextColor = true;
        payload.textRed = color.red;
        payload.textGreen = color.green;
        payload.textBlue = color.blue;
        payload.textAlpha = color.alpha;
      }
      if (!std::isnan(attributes->lineHeight) && attributes->lineHeight > 0.0f) {
        payload.lineHeight = attributes->lineHeight;
      }
      payload.alignment = textAlignmentValue(attributes->alignment);
      payload.lineBreakMode = lineBreakModeValue(
          attributes->lineBreakMode,
          data->paragraphAttributes.ellipsizeMode);
      return payload;
    }

    static nucleus::react::Color colorValue(
        const facebook::react::SharedColor &color,
        nucleus::react::Color fallback) {
      if (!color) {
        return fallback;
      }
      const auto components = facebook::react::colorComponentsFromColor(color);
      return nucleus::react::Color{
          .red = components.red,
          .green = components.green,
          .blue = components.blue,
          .alpha = components.alpha,
      };
    }

    static nucleus::react::Cursor cursorValue(facebook::react::Cursor cursor) {
      using facebook::react::Cursor;
      switch (cursor) {
        case Cursor::Auto:
          return nucleus::react::Cursor::Auto;
        case Cursor::Pointer:
          return nucleus::react::Cursor::PointingHand;
        case Cursor::Text:
          return nucleus::react::Cursor::Text;
        case Cursor::Crosshair:
        case Cursor::Cell:
          return nucleus::react::Cursor::Crosshair;
        case Cursor::NotAllowed:
        case Cursor::NoDrop:
          return nucleus::react::Cursor::NotAllowed;
        case Cursor::Grab:
        case Cursor::Move:
        case Cursor::AllScroll:
          return nucleus::react::Cursor::Grab;
        case Cursor::Grabbing:
          return nucleus::react::Cursor::Grabbing;
        case Cursor::ColResize:
        case Cursor::EResize:
        case Cursor::WResize:
        case Cursor::EWResize:
          return nucleus::react::Cursor::ResizeLeftRight;
        case Cursor::RowResize:
        case Cursor::NResize:
        case Cursor::SResize:
        case Cursor::NSResize:
          return nucleus::react::Cursor::ResizeUpDown;
        case Cursor::NWResize:
        case Cursor::SEResize:
        case Cursor::NWSEResize:
          return nucleus::react::Cursor::ResizeNorthWestSouthEast;
        case Cursor::NEResize:
        case Cursor::SWResize:
        case Cursor::NESWResize:
          return nucleus::react::Cursor::ResizeNorthEastSouthWest;
        case Cursor::Wait:
        case Cursor::Progress:
          return nucleus::react::Cursor::Wait;
        case Cursor::Help:
          return nucleus::react::Cursor::Help;
        case Cursor::Default:
        case Cursor::Alias:
        case Cursor::ContextMenu:
        case Cursor::Copy:
        case Cursor::None:
        case Cursor::Url:
        case Cursor::ZoomIn:
        case Cursor::ZoomOut:
          return nucleus::react::Cursor::Arrow;
      }
      return nucleus::react::Cursor::Auto;
    }

    static nucleus::react::PointerEvents pointerEventsValue(
        facebook::react::PointerEventsMode mode) {
      switch (mode) {
        case facebook::react::PointerEventsMode::Auto:
          return nucleus::react::PointerEvents::Auto;
        case facebook::react::PointerEventsMode::None:
          return nucleus::react::PointerEvents::None;
        case facebook::react::PointerEventsMode::BoxNone:
          return nucleus::react::PointerEvents::BoxNone;
        case facebook::react::PointerEventsMode::BoxOnly:
          return nucleus::react::PointerEvents::BoxOnly;
      }
      return nucleus::react::PointerEvents::Auto;
    }

    // The one translation of `ViewProps` into what NucleusUI draws and hit
    // tests. Borders resolve as React Native's iOS views do: an unset color
    // is black and every border style draws solid. An elliptical corner
    // (a percentage radius on a non-square view) rounds by its smaller axis.
    // iOS-style `shadow*` props apply when no outer `boxShadow` is set; their
    // `shadowRadius` is a Core Animation radius, half the CSS blur radius.
    static nucleus::react::ViewStyle resolveViewStyle(
        const facebook::react::BaseViewProps &props,
        const facebook::react::LayoutMetrics &layoutMetrics) {
      constexpr nucleus::react::Color black{.red = 0, .green = 0, .blue = 0, .alpha = 1};
      nucleus::react::ViewStyle style{};
      style.opacity = props.opacity;

      const auto transform = props.resolveTransform(layoutMetrics);
      const auto &matrix = transform.matrix;
      style.transform = nucleus::react::Transform3D{
          matrix[0], matrix[1], matrix[2], matrix[3],
          matrix[4], matrix[5], matrix[6], matrix[7],
          matrix[8], matrix[9], matrix[10], matrix[11],
          matrix[12], matrix[13], matrix[14], matrix[15],
      };

      if (facebook::react::isColorMeaningful(props.backgroundColor)) {
        style.backgroundColor = colorValue(props.backgroundColor, black);
      }

      const auto border = props.resolveBorderMetrics(layoutMetrics);
      style.borderTop = {border.borderWidths.top, colorValue(border.borderColors.top, black)};
      style.borderRight = {border.borderWidths.right, colorValue(border.borderColors.right, black)};
      style.borderBottom = {border.borderWidths.bottom, colorValue(border.borderColors.bottom, black)};
      style.borderLeft = {border.borderWidths.left, colorValue(border.borderColors.left, black)};
      auto radius = [](const facebook::react::CornerRadii &corner) {
        return static_cast<double>(std::min(corner.horizontal, corner.vertical));
      };
      style.radiusTopLeft = radius(border.borderRadii.topLeft);
      style.radiusTopRight = radius(border.borderRadii.topRight);
      style.radiusBottomRight = radius(border.borderRadii.bottomRight);
      style.radiusBottomLeft = radius(border.borderRadii.bottomLeft);

      style.clipsToBounds = props.getClipsContentToBounds();

      for (const auto &shadow : props.boxShadow) {
        if (shadow.inset) {
          continue;
        }
        style.shadow = nucleus::react::Shadow{
            .offsetX = shadow.offsetX,
            .offsetY = shadow.offsetY,
            .blurRadius = shadow.blurRadius,
            .color = colorValue(shadow.color, black),
        };
        break;
      }
      if (!style.shadow.has_value() && props.shadowOpacity > 0) {
        auto color = colorValue(props.shadowColor, black);
        color.alpha *= std::clamp(static_cast<float>(props.shadowOpacity), 0.0f, 1.0f);
        style.shadow = nucleus::react::Shadow{
            .offsetX = props.shadowOffset.width,
            .offsetY = props.shadowOffset.height,
            .blurRadius = props.shadowRadius * 2.0,
            .color = color,
        };
      }

      style.pointerEvents = pointerEventsValue(props.pointerEvents);
      style.hitSlop = nucleus::react::EdgeInsets{
          .top = props.hitSlop.top,
          .left = props.hitSlop.left,
          .bottom = props.hitSlop.bottom,
          .right = props.hitSlop.right,
      };
      style.backfaceHidden =
          props.backfaceVisibility == facebook::react::BackfaceVisibility::Hidden;
      style.cursor = cursorValue(props.cursor);
      return style;
    }

    void emitEvent(
        facebook::react::SurfaceId surfaceId,
        const facebook::react::ShadowViewMutation &mutation) {
      if (observer_ == nullptr) {
        return;
      }
      logRuntimeHostf(
          "emitEvent begin type=%s parent=%d",
          typeName(mutation.type),
          mutation.parentTag);
      const auto &shadowView = activeShadowView(mutation);
      logRuntimeHostf(
          "emitEvent active tag=%d component=%s props=%p",
          tagOrMissing(shadowView),
          shadowView.componentName == nullptr ? "<null>" : shadowView.componentName,
          shadowView.props.get());
      auto snapshot = buildMountMutation(
          surfaceId, mutation, shadowView);
      logRuntimeHostf(
          "emitEvent payload type=%s tag=%d component=%s frame=(%.1f,%.1f %.1fx%.1f) style=%d text_len=%zu",
          typeName(mutation.type),
          tagOrMissing(shadowView),
          shadowView.componentName == nullptr ? "" : shadowView.componentName,
          snapshot.frame.x,
          snapshot.frame.y,
          snapshot.frame.width,
          snapshot.frame.height,
          snapshot.style.has_value() ? 1 : 0,
          snapshot.text.has_value() ? snapshot.text->size() : 0);
      observer_->didMount(snapshot);
      logRuntimeHostf(
          "emitEvent end type=%s tag=%d component=%s",
          typeName(mutation.type),
          tagOrMissing(shadowView),
          shadowView.componentName == nullptr ? "" : shadowView.componentName);
    }

    // Packs only mutation-relevant data into the borrowed C++ snapshot.
    // Structural mutations retain tags/index alone; component strings and
    // content are materialized only for create/update.
    static nucleus::react::MountMutation buildMountMutation(
        facebook::react::SurfaceId surfaceId,
        const facebook::react::ShadowViewMutation &mutation,
        const facebook::react::ShadowView &shadowView) {
      nucleus::react::MountMutation out{};
      out.surfaceId = static_cast<std::int32_t>(surfaceId);
      out.type = mountEventType(eventType(mutation.type));
      out.tag = tagOrMissing(shadowView);
      out.parentTag = mutation.parentTag;
      out.oldTag = tagOrMissing(mutation.oldChildShadowView);
      out.newTag = tagOrMissing(mutation.newChildShadowView);
      out.index = mutation.index;
      if (mutation.type != facebook::react::ShadowViewMutation::Create &&
          mutation.type != facebook::react::ShadowViewMutation::Update) {
        return out;
      }
      fillComponentContent(
          out,
          shadowView,
          mutation.type == facebook::react::ShadowViewMutation::Create);
      return out;
    }

    // The component's kind, name (on create), and resolved content: what a
    // create or update applies to the mounted NucleusUI view.
    static void fillComponentContent(
        nucleus::react::MountMutation &out,
        const facebook::react::ShadowView &shadowView,
        bool isCreate) {
      const auto kind = mountComponentKind(shadowView);
      out.componentKind = kind;
      if (isCreate &&
          kind != nucleus::react::MountComponentKind::Root &&
          kind != nucleus::react::MountComponentKind::Other &&
          shadowView.componentName != nullptr) {
        out.componentName = shadowView.componentName;
      }
      if (kind == nucleus::react::MountComponentKind::Other) {
        return;
      }
      const auto *props = viewProps(shadowView, kind);
      if (props != nullptr && !props->nativeId.empty()) {
        out.nativeId = props->nativeId;
      }
      const auto &frame = shadowView.layoutMetrics.frame;
      out.frame = nucleus::react::Rect{
          .x = frame.origin.x,
          .y = frame.origin.y,
          .width = frame.size.width,
          .height = frame.size.height,
      };
      if (props != nullptr && kind != nucleus::react::MountComponentKind::Root) {
        out.style = resolveViewStyle(*props, shadowView.layoutMetrics);
      }
      switch (kind) {
        case nucleus::react::MountComponentKind::View:
          break;
        case nucleus::react::MountComponentKind::Text: {
          const auto text = textContent(shadowView, kind);
          if (!text.empty()) {
            out.text = text;
          }
          const auto textAttributes = textPayload(shadowView, kind);
          if (textAttributes.hasAttributes) {
            nucleus::react::TextAttributes attrs{};
            attrs.fontFamily = textAttributes.fontFamily;
            attrs.fontSize = textAttributes.fontSize;
            attrs.fontWeight = textAttributes.fontWeight;
            attrs.fontSlant = textAttributes.fontSlant;
            if (textAttributes.hasTextColor) {
              attrs.textColor = nucleus::react::Color{
                  .red = textAttributes.textRed,
                  .green = textAttributes.textGreen,
                  .blue = textAttributes.textBlue,
                  .alpha = textAttributes.textAlpha,
              };
            }
            attrs.lineHeight = textAttributes.lineHeight;
            attrs.alignment = static_cast<nucleus::react::TextAlignment>(
                static_cast<int>(textAttributes.alignment));
            attrs.maximumNumberOfLines = textAttributes.maximumNumberOfLines;
            attrs.lineBreakMode = static_cast<nucleus::react::LineBreakMode>(
                static_cast<int>(textAttributes.lineBreakMode));
            out.textAttributes = std::move(attrs);
          }
          break;
        }
        case nucleus::react::MountComponentKind::Image:
          if (const auto *imgProps = imageProps(shadowView, kind);
              imgProps != nullptr && !imgProps->sources.empty() &&
              !imgProps->sources.front().uri.empty()) {
            out.imageSource = imgProps->sources.front().uri;
          }
          break;
        case nucleus::react::MountComponentKind::ScrollView:
          out.scrollView = scrollViewContent(shadowView, kind);
          break;
        case nucleus::react::MountComponentKind::Root:
        case nucleus::react::MountComponentKind::Other:
          break;
      }
    }

    static nucleus::react::MountEventType mountEventType(EventType type) {
      switch (type) {
        case EventType::Create:
          return nucleus::react::MountEventType::Create;
        case EventType::Delete:
          return nucleus::react::MountEventType::Delete;
        case EventType::Insert:
          return nucleus::react::MountEventType::Insert;
        case EventType::Remove:
          return nucleus::react::MountEventType::Remove;
        case EventType::Update:
          return nucleus::react::MountEventType::Update;
      }
    }

    std::size_t transactionCount_{0};
    std::size_t eventCount_{0};
    std::shared_ptr<nucleus::react::MountingObserver> observer_;
    mutable std::mutex viewsMutex_;
    std::unordered_map<facebook::react::Tag, facebook::react::ShadowView> views_;
  };

  class FabricSchedulerDelegate final : public facebook::react::SchedulerDelegate {
   public:
    using SynchronousUpdate =
        std::function<void(facebook::react::Tag, const folly::dynamic &)>;
    using ResponderChange =
        std::function<void(facebook::react::SurfaceId, bool, bool)>;

    FabricSchedulerDelegate(
        NucleusMountingObserver &observer,
        SynchronousUpdate synchronousUpdate,
        ResponderChange responderChange)
        : observer_(observer),
          synchronousUpdate_(std::move(synchronousUpdate)),
          responderChange_(std::move(responderChange)) {}

    void schedulerDidFinishTransaction(
        const std::shared_ptr<const facebook::react::MountingCoordinator> &mountingCoordinator) override {
      logRuntimeHostf(
          "schedulerDidFinishTransaction begin coordinator=%p",
          mountingCoordinator.get());
      observer_.captureTransaction(mountingCoordinator);
      logRuntimeHost("schedulerDidFinishTransaction end");
    }

    void schedulerShouldRenderTransactions(
        const std::shared_ptr<const facebook::react::MountingCoordinator> &mountingCoordinator) override {
      logRuntimeHostf(
          "schedulerShouldRenderTransactions coordinator=%p",
          mountingCoordinator.get());
    }

    void schedulerShouldMergeReactRevision(facebook::react::SurfaceId) override {}

    void schedulerDidRequestPreliminaryViewAllocation(
        const facebook::react::ShadowNode &) override {}

    void schedulerDidDispatchCommand(
        const facebook::react::ShadowView &shadowView,
        const std::string &commandName,
        const folly::dynamic &arguments) override {
      observer_.dispatchCommand(shadowView, commandName, arguments);
    }

    void schedulerDidSendAccessibilityEvent(
        const facebook::react::ShadowView &,
        const std::string &) override {}

    void schedulerDidSetIsJSResponder(
        const facebook::react::ShadowView &shadowView,
        bool isJSResponder,
        bool blockNativeResponder) override {
      responderChange_(shadowView.surfaceId, isJSResponder, blockNativeResponder);
    }

    void schedulerShouldSynchronouslyUpdateViewOnUIThread(
        facebook::react::Tag tag,
        const folly::dynamic &props) override {
      synchronousUpdate_(tag, props);
    }

    void schedulerDidUpdateShadowTree(
        const std::unordered_map<facebook::react::Tag, folly::dynamic> &) override {}

    void schedulerDidCaptureViewSnapshot(
        facebook::react::Tag,
        facebook::react::SurfaceId) override {}

    void schedulerDidSetViewSnapshot(
        facebook::react::Tag,
        facebook::react::Tag,
        facebook::react::SurfaceId) override {}

    void schedulerDidClearPendingSnapshots() override {}

   private:
    NucleusMountingObserver &observer_;
    SynchronousUpdate synchronousUpdate_;
    ResponderChange responderChange_;
  };

  class FabricRuntime final {
   public:
    FabricRuntime(
        facebook::jsi::Runtime &runtime,
        const JavaScriptExecutionContext &executionContext,
        std::shared_ptr<RuntimeJSCallInvoker> jsInvoker,
        nucleus::react::TextMeasureFunction textMeasure,
        std::shared_ptr<NucleusAnimationFrameClock> animationFrameClock,
        RuntimeJSCallInvoker::ErrorHandler reportError)
        : runtime_(runtime),
          executionContext_(executionContext),
          contextContainer_(std::make_shared<facebook::react::ContextContainer>()),
          // React Native's runtime executor contract: work runs on the
          // JavaScript thread's next turn, never inside the call that queued
          // it. Fabric's event loop and the event beat rely on it.
          jsInvoker_(std::move(jsInvoker)),
          runtimeExecutor_([invoker = jsInvoker_, alive = std::weak_ptr<const int>(lifetime_)](
                               std::function<void(facebook::jsi::Runtime &)> &&callback) {
            // Work still queued when this runtime is destroyed is dropped.
            invoker->invokeAsync(
                [alive, callback = std::move(callback)](facebook::jsi::Runtime &runtime) {
                  if (alive.lock() != nullptr) {
                    callback(runtime);
                  }
                });
          }),
          runtimeScheduler_(std::make_shared<facebook::react::RuntimeScheduler>(
              runtimeExecutor_,
              facebook::react::HighResTimeStamp::now,
              reportError)),
          delegate_(
              mountingObserver_,
              [this](facebook::react::Tag tag, const folly::dynamic &props) {
                synchronouslyUpdateView(tag, props);
              },
              [this](facebook::react::SurfaceId surfaceId, bool isJSResponder, bool blockNativeResponder) {
                auto &state = inputState_[surfaceId];
                state.isJSResponder = isJSResponder;
                state.blockNativeResponder = isJSResponder && blockNativeResponder;
              }) {
      logRuntimeHostf("FabricRuntime ctor begin this=%p runtime=%p", this, &runtime_);
      installMinimalAppRegistryBinding();
      logRuntimeHost("FabricRuntime minimal AppRegistry installed");
      contextContainer_->insert(
          facebook::react::RuntimeSchedulerKey,
          std::weak_ptr<facebook::react::RuntimeScheduler>(runtimeScheduler_));
      contextContainer_->insert(
          facebook::react::TextLayoutManagerKey,
          std::shared_ptr<const facebook::react::TextLayoutManager>(
              nucleus::react::makeTextLayoutManager(
                  std::move(textMeasure), contextContainer_)));

      facebook::react::RuntimeSchedulerBinding::createAndInstallIfNeeded(
          runtime_,
          runtimeScheduler_);
      logRuntimeHost("FabricRuntime scheduler binding installed");

      facebook::react::SchedulerToolbox toolbox{
          .contextContainer = contextContainer_,
          .componentRegistryFactory = [this](const facebook::react::EventDispatcher::Weak &eventDispatcher,
                                        const std::shared_ptr<const facebook::react::ContextContainer> &contextContainer) {
            auto providerRegistry =
                std::make_shared<facebook::react::ComponentDescriptorProviderRegistry>();
            auto addProvider = [&providerRegistry](auto provider) {
              providerRegistry->add(provider);
            };
            addProvider(facebook::react::concreteComponentDescriptorProvider<
                facebook::react::RootComponentDescriptor>());
            addProvider(facebook::react::concreteComponentDescriptorProvider<
                facebook::react::ViewComponentDescriptor>());
            addProvider(facebook::react::concreteComponentDescriptorProvider<
                facebook::react::RCTViewComponentDescriptor>());
            addProvider(facebook::react::concreteComponentDescriptorProvider<
                facebook::react::ParagraphComponentDescriptor>());
            addProvider(facebook::react::concreteComponentDescriptorProvider<
                facebook::react::TextComponentDescriptor>());
            addProvider(facebook::react::concreteComponentDescriptorProvider<
                facebook::react::RawTextComponentDescriptor>());
            addProvider(facebook::react::concreteComponentDescriptorProvider<
                facebook::react::ImageComponentDescriptor>());
            addProvider(facebook::react::concreteComponentDescriptorProvider<
                facebook::react::ScrollViewComponentDescriptor>());
            addProvider(facebook::react::concreteComponentDescriptorProvider<
                facebook::react::LayoutConformanceComponentDescriptor>());
            addProvider(facebook::react::concreteComponentDescriptorProvider<
                facebook::react::REASharedTransitionBoundaryComponentDescriptor>());
            auto registry = providerRegistry->createComponentDescriptorRegistry(
                facebook::react::ComponentDescriptorParameters{
                    .eventDispatcher = eventDispatcher,
                    .contextContainer = contextContainer,
                    .flavor = nullptr});
            providerRegistries_.push_back(std::move(providerRegistry));
            return registry;
          },
          .bridgelessBindingsExecutor = std::nullopt,
          .runtimeExecutor = runtimeExecutor_,
          .eventBeatFactory = [this](std::shared_ptr<facebook::react::EventBeat::OwnerBox> ownerBox) {
            return std::make_unique<OwnerTurnEventBeat>(
                std::move(ownerBox), *runtimeScheduler_, jsInvoker_);
          },
          .commitHooks = {},
          .animationChoreographer = std::move(animationFrameClock),
      };

      scheduler_ = std::make_unique<facebook::react::Scheduler>(
          toolbox,
          nullptr,
          &delegate_);
      logRuntimeHostf("FabricRuntime scheduler created scheduler=%p", scheduler_.get());
      facebook::react::UIManagerBinding::createAndInstallIfNeeded(
          runtime_,
          scheduler_->getUIManager());
      logRuntimeHost("FabricRuntime UIManager binding installed");
    }

    ~FabricRuntime() {
      logRuntimeHostf("FabricRuntime dtor begin this=%p", this);
      for (auto &[_, surface] : surfaces_) {
        stopSurface(*surface);
      }
      logRuntimeHost("FabricRuntime dtor end");
    }

    nucleus::react::FabricMountReport report() const {
      return mountingObserver_.report();
    }

    void setMountingObserver(std::shared_ptr<nucleus::react::MountingObserver> observer) {
      mountingObserver_.setObserver(std::move(observer));
    }

    void registerSurface(int surfaceId) {
      (void)ensureSurface(surfaceId);
    }

    void configureSurface(int surfaceId, double width, double height) {
      auto &surface = ensureSurface(surfaceId);
      // The surface is exactly the size of the view that shows it, as React
      // Native's iOS surface view constrains its surface.
      const facebook::react::Size size{
          .width = static_cast<facebook::react::Float>(std::max(0.0, width)),
          .height = static_cast<facebook::react::Float>(std::max(0.0, height))};
      surface.constraintLayout(
          facebook::react::LayoutConstraints{
              .minimumSize = size,
              .maximumSize = size,
              .layoutDirection = facebook::react::LayoutDirection::LeftToRight},
          facebook::react::LayoutContext{});
      if (surface.getStatus() == facebook::react::SurfaceHandler::Status::Registered) {
        surface.start();
        logRuntimeHostf("FabricRuntime surface started id=%d", surfaceId);
      }
    }

    void stopSurface(int surfaceId) {
      const auto id = static_cast<facebook::react::SurfaceId>(surfaceId);
      auto found = surfaces_.find(id);
      if (found == surfaces_.end()) {
        return;
      }
      stopSurface(*found->second);
      surfaces_.erase(found);
      inputState_.erase(id);
    }

    std::size_t surfaceCount() const {
      return surfaces_.size();
    }

    std::shared_ptr<facebook::react::UIManager> uiManager() const {
      return scheduler_->getUIManager();
    }

    // React Native's iOS surface touch handler, one touch at a time: the
    // touch joins or leaves the surface's active touches, and its target's
    // emitter receives `touches` (every active touch, less an ending one),
    // `changedTouches` (this one), and `targetTouches` (the active touches on
    // the same emitter).
    void dispatchTouch(nucleus::react::TouchPhase phase, const nucleus::react::TouchInput &input) {
      auto &surface = inputState_[input.surfaceId];
      facebook::react::Touch touch{};
      touch.pagePoint = {.x = static_cast<facebook::react::Float>(input.pageX),
                         .y = static_cast<facebook::react::Float>(input.pageY)};
      touch.offsetPoint = {.x = static_cast<facebook::react::Float>(input.offsetX),
                           .y = static_cast<facebook::react::Float>(input.offsetY)};
      touch.screenPoint = {.x = static_cast<facebook::react::Float>(input.screenX),
                           .y = static_cast<facebook::react::Float>(input.screenY)};
      touch.identifier = input.identifier;
      touch.force = input.force;
      touch.timestamp = static_cast<facebook::react::Float>(input.timestamp);
      touch.timeStamp = facebook::react::HighResTimeStamp::now();

      if (phase == nucleus::react::TouchPhase::Start) {
        auto emitter = touchEmitter(input.target);
        if (emitter == nullptr) {
          return;
        }
        touch.target = input.target;
        surface.touches[input.identifier] = ActiveTouch{.touch = touch, .emitter = std::move(emitter)};
      } else {
        auto found = surface.touches.find(input.identifier);
        if (found == surface.touches.end()) {
          return;
        }
        touch.target = found->second.touch.target;
        found->second.touch = touch;
      }

      const auto &active = surface.touches.at(input.identifier);
      const auto emitter = active.emitter;
      const bool ends = phase == nucleus::react::TouchPhase::End ||
          phase == nucleus::react::TouchPhase::Cancel;
      facebook::react::TouchEvent event{};
      event.changedTouches.insert(active.touch);
      for (const auto &[identifier, other] : surface.touches) {
        if (ends && identifier == input.identifier) {
          continue;
        }
        event.touches.insert(other.touch);
      }
      for (const auto &[identifier, other] : surface.touches) {
        if (other.emitter == emitter) {
          event.targetTouches.insert(other.touch);
        }
      }
      if (ends) {
        surface.touches.erase(input.identifier);
      }
      switch (phase) {
        case nucleus::react::TouchPhase::Start:
          emitter->onTouchStart(std::move(event));
          break;
        case nucleus::react::TouchPhase::Move:
          emitter->onTouchMove(std::move(event));
          break;
        case nucleus::react::TouchPhase::End:
          emitter->onTouchEnd(std::move(event));
          break;
        case nucleus::react::TouchPhase::Cancel:
          emitter->onTouchCancel(std::move(event));
          break;
      }
    }

    // W3C pointer events. Fabric's pointer processor derives enter, leave,
    // over, and out from the targets of successive events, so the platform
    // reports only down, move, up, cancel, and leaving the surface.
    // React Native's scroll events, on the emitter of the scroll view `tag`
    // names.
    void dispatchScrollEvent(
        facebook::react::Tag tag,
        nucleus::react::ScrollEventType type,
        const nucleus::react::ScrollMetrics &metrics) {
      const auto view = mountingObserver_.mountedView(tag);
      if (!view.has_value() || view->eventEmitter == nullptr ||
          view->componentName == nullptr ||
          std::string_view(view->componentName) != "ScrollView") {
        return;
      }
      const auto emitter =
          std::static_pointer_cast<const facebook::react::ScrollViewEventEmitter>(
              view->eventEmitter);
      facebook::react::ScrollEvent event{};
      event.contentOffset = {
          .x = static_cast<facebook::react::Float>(metrics.contentOffsetX),
          .y = static_cast<facebook::react::Float>(metrics.contentOffsetY)};
      event.contentSize = {
          .width = static_cast<facebook::react::Float>(metrics.contentWidth),
          .height = static_cast<facebook::react::Float>(metrics.contentHeight)};
      event.containerSize = {
          .width = static_cast<facebook::react::Float>(metrics.containerWidth),
          .height = static_cast<facebook::react::Float>(metrics.containerHeight)};
      event.contentInset = {
          .left = static_cast<facebook::react::Float>(metrics.insetLeft),
          .top = static_cast<facebook::react::Float>(metrics.insetTop),
          .right = static_cast<facebook::react::Float>(metrics.insetRight),
          .bottom = static_cast<facebook::react::Float>(metrics.insetBottom)};
      event.zoomScale = 1;
      event.timestamp = static_cast<facebook::react::Float>(metrics.timestamp);
      switch (type) {
        case nucleus::react::ScrollEventType::Scroll:
          emitter->onScroll(event);
          break;
        case nucleus::react::ScrollEventType::BeginDrag:
          emitter->onScrollBeginDrag(event);
          break;
        case nucleus::react::ScrollEventType::EndDrag: {
          facebook::react::ScrollEndDragEvent endDrag(event);
          endDrag.velocity = {
              .x = static_cast<facebook::react::Float>(metrics.velocityX),
              .y = static_cast<facebook::react::Float>(metrics.velocityY)};
          endDrag.targetContentOffset = {
              .x = static_cast<facebook::react::Float>(metrics.targetContentOffsetX),
              .y = static_cast<facebook::react::Float>(metrics.targetContentOffsetY)};
          emitter->onScrollEndDrag(endDrag);
          break;
        }
        case nucleus::react::ScrollEventType::MomentumBegin:
          emitter->onMomentumScrollBegin(event);
          break;
        case nucleus::react::ScrollEventType::MomentumEnd:
          emitter->onMomentumScrollEnd(event);
          break;
      }
    }

    // A scroll view's content offset into its Fabric state, as React Native's
    // iOS scroll view records it, keeping the bounding rectangle layout set.
    void updateScrollContentOffset(facebook::react::Tag tag, double x, double y) {
      const auto view = mountingObserver_.mountedView(tag);
      if (!view.has_value() || view->state == nullptr || view->componentName == nullptr ||
          std::string_view(view->componentName) != "ScrollView") {
        return;
      }
      const auto state = std::static_pointer_cast<
          const facebook::react::ConcreteState<facebook::react::ScrollViewState>>(view->state);
      const facebook::react::Point offset{
          .x = static_cast<facebook::react::Float>(x),
          .y = static_cast<facebook::react::Float>(y)};
      state->updateState(
          [offset](const facebook::react::ScrollViewState &previous)
              -> facebook::react::StateData::Shared {
            auto next = previous;
            next.contentOffset = offset;
            return std::make_shared<const facebook::react::ScrollViewState>(std::move(next));
          });
    }

    void dispatchPointer(
        nucleus::react::PointerPhase phase,
        const nucleus::react::PointerInput &input) {
      auto emitter = touchEmitter(input.target);
      if (emitter == nullptr) {
        return;
      }
      auto &surface = inputState_[input.surfaceId];
      facebook::react::PointerEvent event{};
      event.pointerId = input.pointerId;
      event.pressure = input.pressure;
      switch (input.kind) {
        case nucleus::react::PointerKind::Mouse:
          event.pointerType = "mouse";
          break;
        case nucleus::react::PointerKind::Pen:
          event.pointerType = "pen";
          break;
        case nucleus::react::PointerKind::Touch:
          event.pointerType = "touch";
          break;
      }
      event.clientPoint = {.x = static_cast<facebook::react::Float>(input.clientX),
                           .y = static_cast<facebook::react::Float>(input.clientY)};
      event.screenPoint = {.x = static_cast<facebook::react::Float>(input.screenX),
                           .y = static_cast<facebook::react::Float>(input.screenY)};
      event.offsetPoint = {.x = static_cast<facebook::react::Float>(input.offsetX),
                           .y = static_cast<facebook::react::Float>(input.offsetY)};
      event.width = 1;
      event.height = 1;
      event.tiltX = 0;
      event.tiltY = 0;
      event.detail = 0;
      event.buttons = input.buttons;
      event.tangentialPressure = 0;
      event.twist = 0;
      event.ctrlKey = input.ctrlKey;
      event.shiftKey = input.shiftKey;
      event.altKey = input.altKey;
      event.metaKey = input.metaKey;
      event.isPrimary = true;
      event.button = input.button;
      event.timeStamp = facebook::react::HighResTimeStamp::now();

      switch (phase) {
        case nucleus::react::PointerPhase::Down:
          surface.pointerDownTargets[input.pointerId] = input.target;
          emitter->onPointerDown(event);
          break;
        case nucleus::react::PointerPhase::Move:
          emitter->onPointerMove(event);
          break;
        case nucleus::react::PointerPhase::Up: {
          auto down = surface.pointerDownTargets.find(input.pointerId);
          const bool clicks =
              down != surface.pointerDownTargets.end() && down->second == input.target;
          if (down != surface.pointerDownTargets.end()) {
            surface.pointerDownTargets.erase(down);
          }
          emitter->onPointerUp(event);
          if (clicks) {
            event.detail = 1;
            emitter->onClick(event);
          }
          break;
        }
        case nucleus::react::PointerPhase::Cancel:
          surface.pointerDownTargets.erase(input.pointerId);
          emitter->onPointerCancel(event);
          break;
        case nucleus::react::PointerPhase::Leave:
          emitter->onPointerLeave(event);
          break;
      }
    }

    nucleus::react::ReactRuntimeHostFacade::ResponderState responderState(int surfaceId) const {
      auto found = inputState_.find(static_cast<facebook::react::SurfaceId>(surfaceId));
      if (found == inputState_.end()) {
        return {};
      }
      return {
          .isJSResponder = found->second.isJSResponder,
          .blockNativeResponder = found->second.blockNativeResponder,
      };
    }

   private:
    struct ActiveTouch {
      facebook::react::Touch touch;
      facebook::react::SharedTouchEventEmitter emitter;
    };

    struct SurfaceInputState {
      std::unordered_map<int, ActiveTouch> touches;
      std::unordered_map<int, facebook::react::Tag> pointerDownTargets;
      bool isJSResponder{false};
      bool blockNativeResponder{false};
    };

    facebook::react::SharedTouchEventEmitter touchEmitter(facebook::react::Tag tag) const {
      const auto view = mountingObserver_.mountedView(tag);
      if (!view.has_value() || view->eventEmitter == nullptr) {
        return nullptr;
      }
      return std::static_pointer_cast<const facebook::react::TouchEventEmitter>(view->eventEmitter);
    }

    // Reanimated's UI-thread prop updates, as React Native's iOS mounting
    // manager applies them: the props clone from the view's latest props and
    // reach the mounted view through the same translation as a commit.
    void synchronouslyUpdateView(facebook::react::Tag tag, const folly::dynamic &props) {
      auto view = mountingObserver_.mountedView(tag);
      if (!view.has_value() || view->props == nullptr) {
        return;
      }
      const auto *descriptor =
          scheduler_->findComponentDescriptorByHandle_DO_NOT_USE_THIS_IS_BROKEN(
              view->componentHandle);
      if (descriptor == nullptr) {
        return;
      }
      facebook::react::PropsParserContext context{view->surfaceId, *contextContainer_};
      view->props = descriptor->cloneProps(
          context, view->props, facebook::react::RawProps(props));
      mountingObserver_.applySynchronousUpdate(*view);
    }

    facebook::react::SurfaceHandler &ensureSurface(int surfaceId) {
      const auto id = static_cast<facebook::react::SurfaceId>(surfaceId);
      auto found = surfaces_.find(id);
      if (found != surfaces_.end()) {
        return *found->second;
      }
      auto surface = std::make_unique<facebook::react::SurfaceHandler>("", id);
      auto &ref = *surface;
      scheduler_->registerSurface(ref);
      logRuntimeHostf("FabricRuntime surface registered id=%d", surfaceId);
      surfaces_.emplace(id, std::move(surface));
      return ref;
    }

    void stopSurface(facebook::react::SurfaceHandler &surface) {
      if (surface.getStatus() == facebook::react::SurfaceHandler::Status::Running) {
        surface.stop();
      }
      if (surface.getStatus() == facebook::react::SurfaceHandler::Status::Registered) {
        scheduler_->unregisterSurface(surface);
      }
    }

    void installMinimalAppRegistryBinding() {
      auto noopName = facebook::jsi::PropNameID::forAscii(runtime_, "noop");
      auto noop = facebook::jsi::Function::createFromHostFunction(
          runtime_,
          noopName,
          0,
          [](facebook::jsi::Runtime &,
             const facebook::jsi::Value &,
             const facebook::jsi::Value *,
             std::size_t) {
            return facebook::jsi::Value::undefined();
          });
      auto appRegistry = facebook::jsi::Object(runtime_);
      appRegistry.setProperty(runtime_, "runApplication", noop);
      appRegistry.setProperty(
          runtime_,
          "setSurfaceProps",
          facebook::jsi::Function::createFromHostFunction(
              runtime_,
              noopName,
              0,
              [](facebook::jsi::Runtime &,
                 const facebook::jsi::Value &,
                 const facebook::jsi::Value *,
                 std::size_t) {
                return facebook::jsi::Value::undefined();
              }));
      runtime_.global().setProperty(runtime_, "RN$AppRegistry", std::move(appRegistry));
      runtime_.global().setProperty(
          runtime_,
          "RN$stopSurface",
          facebook::jsi::Function::createFromHostFunction(
              runtime_,
              noopName,
              0,
              [](facebook::jsi::Runtime &,
                 const facebook::jsi::Value &,
                 const facebook::jsi::Value *,
                 std::size_t) {
                return facebook::jsi::Value::undefined();
              }));
    }

    facebook::jsi::Runtime &runtime_;
    const JavaScriptExecutionContext &executionContext_;
    std::shared_ptr<facebook::react::ContextContainer> contextContainer_;
    std::shared_ptr<RuntimeJSCallInvoker> jsInvoker_;
    const std::shared_ptr<const int> lifetime_ = std::make_shared<const int>(0);
    facebook::react::RuntimeExecutor runtimeExecutor_;
    std::shared_ptr<facebook::react::RuntimeScheduler> runtimeScheduler_;
    // A descriptor registry retains references into its provider registry. Keep
    // providers alive for exactly this Fabric runtime's lifetime.
    std::vector<std::shared_ptr<facebook::react::ComponentDescriptorProviderRegistry>>
        providerRegistries_;
    NucleusMountingObserver mountingObserver_;
    std::unordered_map<facebook::react::SurfaceId, SurfaceInputState> inputState_;
    FabricSchedulerDelegate delegate_;
    std::unique_ptr<facebook::react::Scheduler> scheduler_;
    std::unordered_map<
        facebook::react::SurfaceId,
        std::unique_ptr<facebook::react::SurfaceHandler>>
        surfaces_;
  };

  // React Native's `console` polyfill builds every console method on
  // `nativeLoggingHook(message, level)`, formatting the arguments itself, as
  // React Native's own runtimes provide it.
  void installNativeLoggingHook() {
    auto hook = facebook::jsi::Function::createFromHostFunction(
        *runtime_,
        facebook::jsi::PropNameID::forAscii(*runtime_, "nativeLoggingHook"),
        2,
        [log = javaScriptLog_](
            facebook::jsi::Runtime &runtime,
            const facebook::jsi::Value &,
            const facebook::jsi::Value *args,
            std::size_t count) -> facebook::jsi::Value {
          nucleus::react::JavaScriptLogEntry entry;
          if (count > 0) {
            entry.message = args[0].toString(runtime).utf8(runtime);
          }
          const int level = count > 1 && args[1].isNumber()
              ? static_cast<int>(args[1].asNumber())
              : 1;
          switch (level) {
            case 0:
              entry.level = nucleus::react::JavaScriptLogLevel::Trace;
              break;
            case 2:
              entry.level = nucleus::react::JavaScriptLogLevel::Warning;
              break;
            case 3:
              entry.level = nucleus::react::JavaScriptLogLevel::Error;
              break;
            default:
              entry.level = nucleus::react::JavaScriptLogLevel::Info;
              break;
          }
          log->emit(entry);
          return facebook::jsi::Value::undefined();
        });
    runtime_->global().setProperty(*runtime_, "nativeLoggingHook", std::move(hook));
  }



  static facebook::jsi::Object makePlatformConstants(facebook::jsi::Runtime &runtime) {
    auto version = facebook::jsi::Object(runtime);
    version.setProperty(runtime, "major", 0);
    version.setProperty(runtime, "minor", 86);
    version.setProperty(runtime, "patch", 0);
    version.setProperty(runtime, "prerelease", "rc.0");

    auto constants = facebook::jsi::Object(runtime);
    constants.setProperty(runtime, "isTesting", true);
    constants.setProperty(runtime, "isDisableAnimations", false);
    constants.setProperty(runtime, "reactNativeVersion", std::move(version));
    constants.setProperty(runtime, "forceTouchAvailable", false);
    constants.setProperty(runtime, "osVersion", "0.1.1");
    constants.setProperty(runtime, "systemName", "Nucleus");
    constants.setProperty(runtime, "interfaceIdiom", "desktop");
    constants.setProperty(runtime, "isMacCatalyst", false);
    return constants;
  }

  void registerCoreTurboModules() {
    animationModules_ = std::make_unique<NucleusAnimationModules>(
        *runtime_,
        std::static_pointer_cast<facebook::react::CallInvoker>(jsInvoker_),
        animationFrameClock_,
        executionContext_,
        [this]() -> std::shared_ptr<facebook::react::UIManager> {
          return fabric_ == nullptr ? nullptr : fabric_->uiManager();
        });
    turboModuleRegistry_.add(
        "WorkletsModule",
        [modules = animationModules_.get()](
            std::shared_ptr<facebook::react::CallInvoker>) {
          return modules->workletsModule();
        });
    turboModuleRegistry_.add(
        "ReanimatedModule",
        [modules = animationModules_.get()](
            std::shared_ptr<facebook::react::CallInvoker>) {
          return modules->reanimatedModule();
        });
    turboModuleRegistry_.add(
        "Networking",
        [transport = networkTransport_, store = blobStore_](
            std::shared_ptr<facebook::react::CallInvoker> invoker) {
          auto delegate = makeNetworkingModule(invoker, transport);
          return makeBlobNetworkingModule(
              std::move(invoker), std::move(delegate), store, transport);
        });
    turboModuleRegistry_.add(
        "WebSocketModule",
        [transport = networkTransport_, store = blobStore_](
            std::shared_ptr<facebook::react::CallInvoker> invoker) {
          auto delegate = makeWebSocketModule(invoker, transport);
          return makeBlobWebSocketModule(
              std::move(invoker), std::move(delegate), store, transport);
        });
    turboModuleRegistry_.add(
        "BlobModule",
        [transport = networkTransport_, store = blobStore_](
            std::shared_ptr<facebook::react::CallInvoker> invoker) {
          return makeBlobModule(std::move(invoker), store, transport);
        });
    turboModuleRegistry_.add(
        "FileReaderModule",
        [store = blobStore_](
            std::shared_ptr<facebook::react::CallInvoker> invoker) {
          return makeFileReaderModule(std::move(invoker), store);
        });
    // `PlatformConstants` stays on the iOS-shape hand-rolled implementation:
    // the bundle's `Platform.nucleus.js` derives from `Platform.ios.js`, so
    // JS that drops into native-side constants (e.g. `Platform.constants`)
    // expects `systemName`, `interfaceIdiom`, etc. The portable
    // `PlatformConstantsModule` is Android-only and would mis-shape these.
    turboModuleRegistry_.add(
        "PlatformConstants",
        [](std::shared_ptr<facebook::react::CallInvoker> invoker) {
          return std::make_shared<ConstantsTurboModule>(
              "PlatformConstants",
              std::move(invoker),
              makePlatformConstants);
        });
    // `DeviceInfo` returns real window/screen dimensions from the
    // shared `DisplayMetricsState` that Swift updates via
    // `setDisplayMetrics`. The portable `DeviceInfoModule` hardcodes
    // 1280×720; the Nucleus subclass overrides `getConstants` to read
    // the live state.
    turboModuleRegistry_.add(
        "DeviceInfo",
        [state = displayMetricsState_](
            std::shared_ptr<facebook::react::CallInvoker> invoker) {
          return std::make_shared<NucleusDeviceInfoModule>(
              std::move(invoker), state);
        });
    // `NucleusHostCommand` — the JS→native command seam. JS calls `invoke(command,
    // argsJson)`; the module forwards to the embedding host's installed callback (the shell
    // routes e.g. "activate"/"close" to its Wayland foreign-toplevel client). Shares the
    // impl's handler so a later setCommandHandler is seen by already-created instances.
    turboModuleRegistry_.add(
        "NucleusHostCommand",
        [handler = commandHandler_](
            std::shared_ptr<facebook::react::CallInvoker> invoker) {
          return std::make_shared<HostCommandTurboModule>(std::move(invoker), handler);
        });
    turboModuleRegistry_.add(
        "AppState",
        [state = appStateState_](std::shared_ptr<facebook::react::CallInvoker> invoker) {
          return std::make_shared<NucleusAppStateModule>(std::move(invoker), state);
        });
    // `SourceCode` returns empty `scriptURL`. We don't use the portable
    // `facebook::react::SourceCodeModule` because it unconditionally
    // references `DevServerHelper::getBundleUrl()`, and
    // `DevServerHelper.cpp` is excluded from `react_cxx_platform` (it
    // pulls OpenSSL and the dev-server HTTP stack we don't link).
    turboModuleRegistry_.add(
        "SourceCode",
        [state = sourceCodeState_](std::shared_ptr<facebook::react::CallInvoker> invoker) {
          return std::make_shared<NucleusSourceCodeModule>(std::move(invoker), state);
        });
    turboModuleRegistry_.add(
        facebook::react::NativePerformance::kModuleName,
        [](std::shared_ptr<facebook::react::CallInvoker> invoker) {
          return std::make_shared<facebook::react::NativePerformance>(std::move(invoker));
        });
    // Portable `ExceptionsManager`: each exception JavaScript reports reaches
    // the host's log with its parsed stack, which a development host
    // symbolicates against the server's source map.
    turboModuleRegistry_.add(
        "ExceptionsManager",
        [log = javaScriptLog_](std::shared_ptr<facebook::react::CallInvoker> invoker) {
          facebook::react::JsErrorHandler::OnJsError onError =
              [log](facebook::jsi::Runtime & /*runtime*/,
                    const facebook::react::JsErrorHandler::ProcessedError &error) {
                log->emit(javaScriptLogEntry(error));
              };
          return std::make_shared<facebook::react::NativeExceptionsManager>(
              std::move(onError), std::move(invoker));
        });
    turboModuleRegistry_.add(
        facebook::react::NativeDOM::kModuleName,
        [](std::shared_ptr<facebook::react::CallInvoker> invoker) {
          return std::make_shared<facebook::react::NativeDOM>(std::move(invoker));
        });
    turboModuleRegistry_.add(
        facebook::react::NativeMicrotasks::kModuleName,
        [](std::shared_ptr<facebook::react::CallInvoker> invoker) {
          return std::make_shared<facebook::react::NativeMicrotasks>(
              std::move(invoker));
        });
    turboModuleRegistry_.add(
        facebook::react::NativeReactNativeFeatureFlags::kModuleName,
        [](std::shared_ptr<facebook::react::CallInvoker> invoker) {
          return std::make_shared<facebook::react::NativeReactNativeFeatureFlags>(
              std::move(invoker));
        });
  }

  void installTurboModuleBinding() {
    auto invoker =
        std::static_pointer_cast<facebook::react::CallInvoker>(jsInvoker_);
    auto *registry = &turboModuleRegistry_;
    facebook::react::TurboModuleBinding::install(
        *runtime_,
        [registry, invoker](
            facebook::jsi::Runtime &,
            const std::string &name)
            -> std::shared_ptr<facebook::react::TurboModule> {
          return registry->lookup(name, invoker);
        });
  }

  void installCallableModuleBinding() {
    auto registerName =
        facebook::jsi::PropNameID::forAscii(*runtime_, "registerCallableModule");
    auto registerCallableModule = facebook::jsi::Function::createFromHostFunction(
        *runtime_,
        registerName,
        2,
        [this](
            facebook::jsi::Runtime &runtime,
            const facebook::jsi::Value &,
            const facebook::jsi::Value *args,
            std::size_t count) -> facebook::jsi::Value {
          if (count != 2) {
            throw facebook::jsi::JSError(
                runtime,
                "registerCallableModule requires exactly 2 arguments");
          }
          if (!args[0].isString()) {
            throw facebook::jsi::JSError(
                runtime,
                "The first argument to registerCallableModule must be a string");
          }
          if (!args[1].isObject() ||
              !args[1].getObject(runtime).isFunction(runtime)) {
            throw facebook::jsi::JSError(
                runtime,
                "The second argument to registerCallableModule must be a function");
          }
          auto name = args[0].asString(runtime).utf8(runtime);
          auto factory = args[1].getObject(runtime).getFunction(runtime);
          resolvedCallableModules_.erase(name);
          callableModules_.erase(name);
          callableModules_.emplace(std::move(name), std::move(factory));
          return facebook::jsi::Value::undefined();
        });
    runtime_->global().setProperty(
        *runtime_,
        "RN$registerCallableModule",
        std::move(registerCallableModule));
  }

  // `globalEvalWithSourceUrl(source, sourceURL)`: evaluates source in the
  // global scope under a URL, so the stack traces and source maps of code
  // Metro's HMR client injects name the module it came from.
  void installGlobalEvalBinding() {
    auto name = facebook::jsi::PropNameID::forAscii(*runtime_, "globalEvalWithSourceUrl");
    runtime_->global().setProperty(
        *runtime_,
        name,
        facebook::jsi::Function::createFromHostFunction(
            *runtime_,
            name,
            2,
            [](facebook::jsi::Runtime &runtime,
               const facebook::jsi::Value &,
               const facebook::jsi::Value *args,
               std::size_t count) -> facebook::jsi::Value {
              if (count < 1 || !args[0].isString()) {
                throw facebook::jsi::JSError(
                    runtime, "globalEvalWithSourceUrl requires a source string");
              }
              auto source = args[0].asString(runtime).utf8(runtime);
              std::string sourceURL;
              if (count > 1 && args[1].isString()) {
                sourceURL = args[1].asString(runtime).utf8(runtime);
              }
              return runtime.evaluateJavaScript(
                  std::make_shared<facebook::jsi::StringBuffer>(std::move(source)),
                  sourceURL);
            }));
  }

  // React Native's error-handling bindings, as its own runtime installs them:
  // JavaScript reports uncaught exceptions into `jsErrorHandler_`, and LogBox
  // registers there to show them.
  void installErrorHandlingBindings() {
    auto &runtime = *runtime_;
    auto function = [&runtime](
                        const char *name,
                        unsigned int parameters,
                        facebook::jsi::HostFunctionType body) {
      return facebook::jsi::Function::createFromHostFunction(
          runtime,
          facebook::jsi::PropNameID::forAscii(runtime, name),
          parameters,
          std::move(body));
    };
    defineReadOnlyGlobal(
        runtime,
        "RN$useAlwaysAvailableJSErrorHandling",
        facebook::jsi::Value(
            facebook::react::ReactNativeFeatureFlags::useAlwaysAvailableJSErrorHandling()));
    defineReadOnlyGlobal(
        runtime,
        "RN$isRuntimeReady",
        function(
            "isRuntimeReady",
            0,
            [errors = jsErrorHandler_](
                facebook::jsi::Runtime &,
                const facebook::jsi::Value &,
                const facebook::jsi::Value *,
                std::size_t) { return facebook::jsi::Value(errors->isRuntimeReady()); }));
    defineReadOnlyGlobal(
        runtime,
        "RN$hasHandledFatalException",
        function(
            "hasHandledFatalException",
            0,
            [errors = jsErrorHandler_](
                facebook::jsi::Runtime &,
                const facebook::jsi::Value &,
                const facebook::jsi::Value *,
                std::size_t) { return facebook::jsi::Value(errors->hasHandledFatalError()); }));
    defineReadOnlyGlobal(
        runtime,
        "RN$notifyOfFatalException",
        function(
            "notifyOfFatalException",
            0,
            [errors = jsErrorHandler_](
                facebook::jsi::Runtime &,
                const facebook::jsi::Value &,
                const facebook::jsi::Value *,
                std::size_t) {
              errors->notifyOfFatalError();
              return facebook::jsi::Value::undefined();
            }));
    defineReadOnlyGlobal(
        runtime,
        "RN$inExceptionHandler",
        function(
            "inExceptionHandler",
            0,
            [errors = jsErrorHandler_](
                facebook::jsi::Runtime &,
                const facebook::jsi::Value &,
                const facebook::jsi::Value *,
                std::size_t) { return facebook::jsi::Value(errors->inErrorHandler()); }));
    defineReadOnlyGlobal(
        runtime,
        "RN$handleException",
        function(
            "handleException",
            3,
            [errors = jsErrorHandler_](
                facebook::jsi::Runtime &runtime,
                const facebook::jsi::Value &,
                const facebook::jsi::Value *args,
                std::size_t count) {
              if (count < 2) {
                throw facebook::jsi::JSError(
                    runtime,
                    "handleException requires 3 arguments: error, isFatal, logToConsole (optional)");
              }
              const bool isFatal = isTruthy(runtime, args[1]);
              if (!facebook::react::ReactNativeFeatureFlags::
                      useAlwaysAvailableJSErrorHandling() &&
                  errors->isRuntimeReady()) {
                return facebook::jsi::Value(false);
              }
              facebook::jsi::JSError error(
                  runtime, facebook::jsi::Value(runtime, args[0]));
              if (count == 2) {
                errors->handleError(runtime, error, isFatal);
              } else {
                errors->handleError(runtime, error, isFatal, isTruthy(runtime, args[2]));
              }
              return facebook::jsi::Value(true);
            }));
    defineReadOnlyGlobal(
        runtime,
        "RN$registerExceptionListener",
        function(
            "registerExceptionListener",
            1,
            [listeners = std::vector<std::shared_ptr<facebook::jsi::Function>>(),
             errors = jsErrorHandler_](
                facebook::jsi::Runtime &runtime,
                const facebook::jsi::Value &,
                const facebook::jsi::Value *args,
                std::size_t count) mutable {
              if (count < 1 || !args[0].isObject() ||
                  !args[0].getObject(runtime).isFunction(runtime)) {
                throw facebook::jsi::JSError(
                    runtime, "registerExceptionListener requires a function");
              }
              auto listener = std::make_shared<facebook::jsi::Function>(
                  args[0].getObject(runtime).getFunction(runtime));
              listeners.push_back(listener);
              errors->registerErrorListener(
                  [weakListener = std::weak_ptr<facebook::jsi::Function>(listener)](
                      facebook::jsi::Runtime &runtime, facebook::jsi::Value data) {
                    if (auto listener = weakListener.lock()) {
                      listener->call(runtime, data);
                    }
                  });
              return facebook::jsi::Value::undefined();
            }));
  }

  void installHostRuntimeBindings() {
    auto global = runtime_->global();
    global.setProperty(*runtime_, "global", global);
    installErrorHandlingBindings();
    installUIManagerInteropBindings();
    installNativeComponentAvailabilityBindings();
    registerCoreTurboModules();
    installTurboModuleBinding();
    global.setProperty(*runtime_, "RN$Bridgeless", true);
    installCallableModuleBinding();
    installGlobalEvalBinding();
    auto nativeModuleProxy = facebook::jsi::Object(*runtime_);
    auto sourceCode = facebook::jsi::Object(*runtime_);
    auto getConstantsName = facebook::jsi::PropNameID::forAscii(*runtime_, "getConstants");
    sourceCode.setProperty(
        *runtime_,
        "getConstants",
        facebook::jsi::Function::createFromHostFunction(
            *runtime_,
            getConstantsName,
            0,
            [state = sourceCodeState_](
                facebook::jsi::Runtime &runtime,
                const facebook::jsi::Value &,
                const facebook::jsi::Value *,
                std::size_t) -> facebook::jsi::Value {
              auto constants = facebook::jsi::Object(runtime);
              std::lock_guard<std::mutex> lock(state->mutex);
              constants.setProperty(runtime, "scriptURL", state->scriptURL);
              return constants;
            }));
    nativeModuleProxy.setProperty(*runtime_, "SourceCode", std::move(sourceCode));
    auto deviceInfo = facebook::jsi::Object(*runtime_);
    deviceInfo.setProperty(
        *runtime_,
        "getConstants",
        facebook::jsi::Function::createFromHostFunction(
            *runtime_,
            getConstantsName,
            0,
            [state = displayMetricsState_](
                facebook::jsi::Runtime &runtime,
                const facebook::jsi::Value &,
                const facebook::jsi::Value *,
                std::size_t) -> facebook::jsi::Value {
              auto window = facebook::jsi::Object(runtime);
              std::lock_guard<std::mutex> lock(state->mutex);
              window.setProperty(runtime, "width", state->windowWidth);
              window.setProperty(runtime, "height", state->windowHeight);
              window.setProperty(runtime, "scale", state->scale);
              window.setProperty(runtime, "fontScale", state->fontScale);
              auto dimensions = facebook::jsi::Object(runtime);
              dimensions.setProperty(runtime, "window", window);
              dimensions.setProperty(runtime, "screen", window);
              auto constants = facebook::jsi::Object(runtime);
              constants.setProperty(runtime, "Dimensions", dimensions);
              return constants;
            }));
    nativeModuleProxy.setProperty(*runtime_, "DeviceInfo", std::move(deviceInfo));
    global.setProperty(*runtime_, "nativeModuleProxy", std::move(nativeModuleProxy));

    // Bootstrap `performance.now()` for `TimerManager::attachGlobals` —
    // its `requestAnimationFrame` shim wraps the user callback with one
    // that calls `performance.now()` and crashes if the global is
    // missing. RN's standard `setUpPerformance` is wired by the
    // the full NativePerformance TurboModule replaces this during InitializeCore.
    installMinimalPerformanceGlobal();
    timerManager_->attachGlobals(*runtime_);
    // React Native 0.87 intentionally implements requestAnimationFrame as a
    // zero-delay timer. Replace only those two globals with the runtime's
    // presentation-clock authority; setTimeout and setInterval remain on the
    // platform timer registry.
    animationFrameClock_->attachGlobals();
    // `setImmediate`/`clearImmediate` are not hand-installed here: React Native's
    // JS layer (`InitializeCore` / `@react-native/js-polyfills`, pulled in by every
    // Metro-built bundle) defines them on top of the Timing module that
    // `attachGlobals` wires. A C++ stub here would also have to *evaluate JS
    // source*, which the lean Hermes VM cannot compile (it runs bytecode only).
  }

  void installMinimalPerformanceGlobal() {
    if (runtime_->global().hasProperty(*runtime_, "performance")) {
      return;
    }
    auto performance = facebook::jsi::Object(*runtime_);
    auto nowName = facebook::jsi::PropNameID::forAscii(*runtime_, "now");
    performance.setProperty(
        *runtime_,
        "now",
        facebook::jsi::Function::createFromHostFunction(
            *runtime_,
            nowName,
            0,
            [](facebook::jsi::Runtime &,
               const facebook::jsi::Value &,
               const facebook::jsi::Value *,
               std::size_t) -> facebook::jsi::Value {
              const auto now = std::chrono::steady_clock::now().time_since_epoch();
              const auto ms = std::chrono::duration<double, std::milli>(now).count();
              return facebook::jsi::Value(ms);
            }));
    runtime_->global().setProperty(
        *runtime_, "performance", std::move(performance));
  }

  static folly::dynamic makePhasedEvent(
      const char *bubbled,
      const char *captured,
      bool skipBubbling = false) {
    folly::dynamic phased = folly::dynamic::object("bubbled", bubbled)("captured", captured);
    if (skipBubbling) {
      phased["skipBubbling"] = true;
    }
    return folly::dynamic::object("phasedRegistrationNames", std::move(phased));
  }

  static folly::dynamic makeDirectEvent(const char *registrationName) {
    return folly::dynamic::object("registrationName", registrationName);
  }

  static folly::dynamic makeGenericBubblingEventTypes() {
    folly::dynamic events = folly::dynamic::object();
    events["topChange"] = makePhasedEvent("onChange", "onChangeCapture");
    events["topTouchStart"] = makePhasedEvent("onTouchStart", "onTouchStartCapture");
    events["topTouchMove"] = makePhasedEvent("onTouchMove", "onTouchMoveCapture");
    events["topTouchEnd"] = makePhasedEvent("onTouchEnd", "onTouchEndCapture");
    events["topTouchCancel"] = makePhasedEvent("onTouchCancel", "onTouchCancelCapture");
    events["topClick"] = makePhasedEvent("onClick", "onClickCapture");
    events["topPointerDown"] = makePhasedEvent("onPointerDown", "onPointerDownCapture");
    events["topPointerMove"] = makePhasedEvent("onPointerMove", "onPointerMoveCapture");
    events["topPointerUp"] = makePhasedEvent("onPointerUp", "onPointerUpCapture");
    events["topPointerCancel"] = makePhasedEvent("onPointerCancel", "onPointerCancelCapture");
    events["topPointerEnter"] = makePhasedEvent(
        "onPointerEnter", "onPointerEnterCapture", true);
    events["topPointerLeave"] = makePhasedEvent(
        "onPointerLeave", "onPointerLeaveCapture", true);
    events["topPointerOver"] = makePhasedEvent("onPointerOver", "onPointerOverCapture");
    events["topPointerOut"] = makePhasedEvent("onPointerOut", "onPointerOutCapture");
    events["topGotPointerCapture"] =
        makePhasedEvent("onGotPointerCapture", "onGotPointerCaptureCapture");
    events["topLostPointerCapture"] =
        makePhasedEvent("onLostPointerCapture", "onLostPointerCaptureCapture");
    return events;
  }

  static folly::dynamic makeGenericDirectEventTypes() {
    folly::dynamic events = folly::dynamic::object();
    events["topLayout"] = makeDirectEvent("onLayout");
    return events;
  }

  static folly::dynamic makeViewManagerConfig(const std::string &name) {
    folly::dynamic nativeProps = folly::dynamic::object();
    nativeProps["backgroundColor"] = "Color";
    nativeProps["nativeID"] = "String";
    nativeProps["style"] = "Object";
    nativeProps["pointerEvents"] = "String";

    folly::dynamic config = folly::dynamic::object();
    config["uiViewClassName"] = name;
    config["baseModuleName"] = nullptr;
    config["NativeProps"] = std::move(nativeProps);
    config["bubblingEventTypes"] = folly::dynamic::object();
    config["directEventTypes"] = folly::dynamic::object();
    config["Commands"] = folly::dynamic::object();
    config["Constants"] = folly::dynamic::object();
    return config;
  }

  static const std::vector<std::string> &knownComponentNames() {
    static const std::vector<std::string> names{
        "RCTView",
        "View",
        "RootView",
        "Paragraph",
        "Text",
        "RawText",
        "Image",
        "ScrollView",
        "UnimplementedView",
        "LayoutConformance",
    };
    return names;
  }

  static bool isShellComponentName(const std::string &name) {
    const auto &names = knownComponentNames();
    if (std::find(names.begin(), names.end(), name) != names.end()) {
      return true;
    }
    return name == "RCTParagraph" || name == "RCTText" || name == "RCTRawText";
  }

  static facebook::jsi::Value getUIManagerConstants(facebook::jsi::Runtime &runtime) {
    folly::dynamic names = folly::dynamic::array;
    for (const auto &name : knownComponentNames()) {
      names.push_back(name);
    }
    folly::dynamic constants = folly::dynamic::object();
    constants["LazyViewManagersEnabled"] = true;
    constants["ViewManagerNames"] = names;
    for (const auto &name : knownComponentNames()) {
      constants[name] = makeViewManagerConfig(name);
    }
    constants["genericBubblingEventTypes"] = makeGenericBubblingEventTypes();
    constants["genericDirectEventTypes"] = makeGenericDirectEventTypes();
    return facebook::jsi::valueFromDynamic(runtime, constants);
  }

  static facebook::jsi::Value getViewManagerConfig(
      facebook::jsi::Runtime &runtime,
      const std::string &name) {
    if (!isShellComponentName(name)) {
      return facebook::jsi::Value::null();
    }
    return facebook::jsi::valueFromDynamic(runtime, makeViewManagerConfig(name));
  }

  static facebook::jsi::Value getDefaultEventTypes(facebook::jsi::Runtime &runtime) {
    folly::dynamic payload = folly::dynamic::object();
    payload["bubblingEventTypes"] = makeGenericBubblingEventTypes();
    payload["directEventTypes"] = makeGenericDirectEventTypes();
    return facebook::jsi::valueFromDynamic(runtime, payload);
  }

  void installUIManagerInteropBindings() {
    using facebook::react::LegacyUIManagerConstantsProviderBinding::install;
    install(*runtime_, "getConstants", getUIManagerConstants);
    install(*runtime_, "getConstantsForViewManager", getViewManagerConfig);
    install(*runtime_, "getDefaultEventTypes", getDefaultEventTypes);
  }

  void installNativeComponentAvailabilityBindings() {
    facebook::react::bindHasComponentProvider(
        *runtime_,
        [](const std::string &name) {
          return isShellComponentName(name);
        });
  }

  void setSourceURL(std::string url) {
    std::lock_guard<std::mutex> lock(sourceCodeState_->mutex);
    sourceCodeState_->scriptURL = std::move(url);
  }

  // Declared first so it outlives everything that refers to it: the call
  // invoker, Fabric's event beats, and the animation modules.
  JavaScriptExecutionContext executionContext_;
  // Declared before `runtime_` so it outlives the JS runtime. The
  // TurboModuleBinding lambda installed on the runtime captures a raw
  // pointer to the registry; the registry must remain valid until that
  // lambda is destroyed (which happens when `runtime_` is destroyed).
  std::shared_ptr<NetworkTransportOwner> networkTransport_;
  std::shared_ptr<BlobStore> blobStore_;
  TurboModuleRegistry turboModuleRegistry_;
  std::unique_ptr<facebook::jsi::Runtime> runtime_;
  // Declared after `runtime_` so both registries destroy their live
  // jsi::Functions before the runtime.
  std::unique_ptr<facebook::react::TimerManager> timerManager_;
  std::shared_ptr<NucleusAnimationFrameClock> animationFrameClock_;
  std::shared_ptr<RuntimeJSCallInvoker> jsInvoker_;
  std::shared_ptr<DeviceEventEmitter> deviceEventEmitter_;
  std::unique_ptr<NucleusAnimationModules> animationModules_;
  // The JS→native command handler, shared with every NucleusHostCommand instance; the
  // callback stays null (invoke is a no-op) until an embedding host installs one.
  std::shared_ptr<HostCommandHandler> commandHandler_ =
      std::make_shared<HostCommandHandler>();
  std::unique_ptr<FabricRuntime> fabric_;
  std::unordered_map<std::string, facebook::jsi::Function> callableModules_;
  std::unordered_map<std::string, facebook::jsi::Object> resolvedCallableModules_;
  std::shared_ptr<nucleus::react::MountingObserver> mountingObserver_;
  std::shared_ptr<DisplayMetricsState> displayMetricsState_;
  std::shared_ptr<SourceCodeState> sourceCodeState_;
  std::shared_ptr<AppStateState> appStateState_;
  std::shared_ptr<JavaScriptLogState> javaScriptLog_ = std::make_shared<JavaScriptLogState>();
  std::shared_ptr<facebook::react::JsErrorHandler> jsErrorHandler_;
  nucleus::react::TextMeasureFunction textMeasure_;
};

bool hermesCanCreateRuntime() noexcept {
  try {
    return facebook::hermes::makeHermesRuntime(
        ::hermes::vm::RuntimeConfig::Builder()
            .withIntl(true)
            .build()) != nullptr;
  } catch (...) {
    return false;
  }
}

unsigned int hermesBytecodeVersion() noexcept {
  try {
    auto *root = facebook::jsi::castInterface<facebook::hermes::IHermesRootAPI>(
        facebook::hermes::makeHermesRootAPI());
    if (root == nullptr) {
      throw std::runtime_error("Hermes root API is unavailable");
    }
    return root->getBytecodeVersion();
  } catch (...) {
    return 0;
  }
}

bool hermesIntlDateTimeFormatWorks() noexcept {
  try {
    auto runtime = facebook::hermes::makeHermesRuntime(
        ::hermes::vm::RuntimeConfig::Builder()
            .withIntl(true)
            .build());
    if (runtime == nullptr) {
      return false;
    }

    auto script = std::make_shared<facebook::jsi::StringBuffer>(
        R"JS(
(() => {
  if (typeof Intl !== "object" || typeof Intl.DateTimeFormat !== "function") {
    return false;
  }
  const date = new Date(Date.UTC(2020, 0, 2, 3, 4, 5));
  const time = date.toLocaleTimeString("en-US", {
    hour: "numeric",
    minute: "2-digit",
    timeZone: "UTC",
  });
  const formatted = new Intl.DateTimeFormat("en-US", {
    hour: "numeric",
    minute: "2-digit",
    timeZone: "UTC",
  }).format(date);
  const number = (1234567.5).toLocaleString("en-US");
  return typeof time === "string" &&
    typeof formatted === "string" &&
    typeof number === "string" &&
    time.length > 0 &&
    formatted.length > 0 &&
    number.length > 0 &&
    time.indexOf("not implemented") === -1 &&
    formatted.indexOf("not implemented") === -1 &&
    number.indexOf("not implemented") === -1 &&
    "a".localeCompare("b", "en-US") < 0;
})()
)JS");
    auto value = runtime->evaluateJavaScript(script, "nucleus-hermes-intl-test.js");
    return value.isBool() && value.getBool();
  } catch (...) {
    return false;
  }
}

RuntimeHostResult RuntimeHostResult::failure(const char *message) noexcept {
  RuntimeHostResult result;
  result.succeeded = false;
  if (message == nullptr) message = "unknown C++ exception";
  std::strncpy(result.errorStorage.data(), message,
               result.errorStorage.size() - 1);
  result.errorStorage.back() = '\0';
  return result;
}

ReactRuntimeHostFacade::ReactRuntimeHostFacade(
    NetworkTransport networkTransport) noexcept {
  try {
    impl_ = std::make_unique<ReactRuntimeHostImpl>(std::move(networkTransport));
  } catch (const std::exception &exception) {
    initializationResult_ = RuntimeHostResult::failure(exception.what());
  } catch (...) {
    initializationResult_ = RuntimeHostResult::failure("unknown C++ exception");
  }
}

ReactRuntimeHostFacade::~ReactRuntimeHostFacade() noexcept = default;

ReactRuntimeHostFacade::ReactRuntimeHostFacade(ReactRuntimeHostFacade &&other) noexcept
    : impl_(std::move(other.impl_)),
      initializationResult_(std::move(other.initializationResult_)) {}

ReactRuntimeHostFacade &ReactRuntimeHostFacade::operator=(
    ReactRuntimeHostFacade &&other) noexcept {
  impl_ = std::move(other.impl_);
  initializationResult_ = std::move(other.initializationResult_);
  return *this;
}

RuntimeHostResult ReactRuntimeHostFacade::initializationResult() const noexcept {
  if (impl_ != nullptr) {
    return {};
  }
  if (initializationResult_.succeeded) {
    return RuntimeHostResult::failure("React runtime host facade is moved-from");
  }
  RuntimeHostResult result;
  result.succeeded = false;
  std::memcpy(result.errorStorage.data(), initializationResult_.errorStorage.data(),
              result.errorStorage.size());
  return result;
}

RuntimeHostResult ReactRuntimeHostFacade::evaluateBytecode(const std::string &path) noexcept {
  return invokeRuntimeHostEntry([this, &path] {
    if (impl_ == nullptr) {
      throw std::runtime_error("React runtime host facade is moved-from");
    }
    const auto ownerCall = impl_->beginOwnerCall();
    impl_->evaluateBytecode(path.c_str());
  });
}

RuntimeHostResult ReactRuntimeHostFacade::evaluateJavaScriptSource(
    const std::string &source,
    const std::string &sourceUrl) noexcept {
  return invokeRuntimeHostEntry([this, &source, &sourceUrl] {
    if (impl_ == nullptr) {
      throw std::runtime_error("React runtime host facade is moved-from");
    }
    const auto ownerCall = impl_->beginOwnerCall();
    impl_->evaluateJavaScriptSource(source.c_str(), sourceUrl.c_str());
  });
}

RuntimeHostResult ReactRuntimeHostFacade::evaluateJavaScriptForString(
    const std::string &source,
    const std::string &sourceUrl) noexcept {
  return invokeRuntimeHostStringEntry([this, &source, &sourceUrl] {
    if (impl_ == nullptr) {
      throw std::runtime_error("React runtime host facade is moved-from");
    }
    const auto ownerCall = impl_->beginOwnerCall();
    return impl_->evaluateJavaScriptForString(source.c_str(), sourceUrl.c_str());
  });
}

RuntimeHostResult ReactRuntimeHostFacade::installFabric() noexcept {
  return invokeRuntimeHostEntry([this] {
    if (impl_ == nullptr) {
      throw std::runtime_error("React runtime host facade is moved-from");
    }
    const auto ownerCall = impl_->beginOwnerCall();
    impl_->installFabricRuntime();
  });
}

RuntimeHostResult ReactRuntimeHostFacade::registerSurface(int surfaceId) noexcept {
  return invokeRuntimeHostEntry([this, surfaceId] {
    if (impl_ == nullptr) {
      throw std::runtime_error("React runtime host facade is moved-from");
    }
    const auto ownerCall = impl_->beginOwnerCall();
    impl_->registerSurface(surfaceId);
  });
}

RuntimeHostResult ReactRuntimeHostFacade::configureSurface(
    int surfaceId,
    double width,
    double height) noexcept {
  return invokeRuntimeHostEntry([this, surfaceId, width, height] {
    if (impl_ == nullptr) {
      throw std::runtime_error("React runtime host facade is moved-from");
    }
    const auto ownerCall = impl_->beginOwnerCall();
    impl_->configureSurface(surfaceId, width, height);
  });
}

RuntimeHostResult ReactRuntimeHostFacade::stopSurface(int surfaceId) noexcept {
  return invokeRuntimeHostEntry([this, surfaceId] {
    if (impl_ == nullptr) {
      return;
    }
    const auto ownerCall = impl_->beginOwnerCall();
    impl_->stopSurface(surfaceId);
  });
}

RuntimeHostResult ReactRuntimeHostFacade::runApplication(
    int surfaceId,
    const std::string &appKey) noexcept {
  return invokeRuntimeHostEntry([this, surfaceId, &appKey] {
    if (impl_ == nullptr) {
      throw std::runtime_error("React runtime host facade is moved-from");
    }
    const auto ownerCall = impl_->beginOwnerCall();
    impl_->reportingJavaScriptErrors(
        [&] { impl_->runApplication(surfaceId, appKey.c_str()); });
  });
}

RuntimeHostResult ReactRuntimeHostFacade::dispatchTouch(
    TouchPhase phase,
    const TouchInput &touch) noexcept {
  return invokeRuntimeHostEntry([this, phase, &touch] {
    if (impl_ == nullptr) {
      throw std::runtime_error("React runtime host facade is moved-from");
    }
    const auto ownerCall = impl_->beginOwnerCall();
    impl_->dispatchTouch(phase, touch);
  });
}

RuntimeHostResult ReactRuntimeHostFacade::dispatchPointer(
    PointerPhase phase,
    const PointerInput &pointer) noexcept {
  return invokeRuntimeHostEntry([this, phase, &pointer] {
    if (impl_ == nullptr) {
      throw std::runtime_error("React runtime host facade is moved-from");
    }
    const auto ownerCall = impl_->beginOwnerCall();
    impl_->dispatchPointer(phase, pointer);
  });
}

RuntimeHostResult ReactRuntimeHostFacade::dispatchScrollEvent(
    int tag,
    ScrollEventType type,
    const ScrollMetrics &metrics) noexcept {
  return invokeRuntimeHostEntry([this, tag, type, &metrics] {
    if (impl_ == nullptr) {
      throw std::runtime_error("React runtime host facade is moved-from");
    }
    const auto ownerCall = impl_->beginOwnerCall();
    impl_->dispatchScrollEvent(tag, type, metrics);
  });
}

RuntimeHostResult ReactRuntimeHostFacade::updateScrollContentOffset(
    int tag,
    double x,
    double y) noexcept {
  return invokeRuntimeHostEntry([this, tag, x, y] {
    if (impl_ == nullptr) {
      throw std::runtime_error("React runtime host facade is moved-from");
    }
    const auto ownerCall = impl_->beginOwnerCall();
    impl_->updateScrollContentOffset(tag, x, y);
  });
}

ReactRuntimeHostFacade::ResponderState ReactRuntimeHostFacade::responderState(
    int surfaceId) const noexcept {
  if (impl_ == nullptr) {
    return {};
  }
  const auto ownerCall = impl_->beginOwnerCall();
  return impl_->responderState(surfaceId);
}

RuntimeHostResult ReactRuntimeHostFacade::drainPendingJSCalls() noexcept {
  return invokeRuntimeHostUnsignedEntry([this] {
    if (impl_ == nullptr) {
      return 0u;
    }
    const auto ownerCall = impl_->beginOwnerCall();
    return static_cast<unsigned int>(impl_->drainPendingJSCalls());
  });
}

RuntimeHostResult ReactRuntimeHostFacade::setJSWorkWakeHandler(JSWorkWake wake) noexcept {
  return invokeRuntimeHostEntry([this, wake = std::move(wake)]() mutable {
    if (impl_ == nullptr) {
      throw std::runtime_error("React runtime host facade is moved-from");
    }
    const auto ownerCall = impl_->beginOwnerCall();
    impl_->setJSWorkWakeHandler(std::move(wake));
  });
}

RuntimeHostResult ReactRuntimeHostFacade::setAnimationFrameScheduler(
    AnimationFrameRequest requestFrame,
    AnimationFrameCancel cancelFrame) noexcept {
  return invokeRuntimeHostEntry(
      [this,
       requestFrame = std::move(requestFrame),
       cancelFrame = std::move(cancelFrame)]() mutable {
        if (impl_ == nullptr) {
          throw std::runtime_error("React runtime host facade is moved-from");
        }
        const auto ownerCall = impl_->beginOwnerCall();
        impl_->setAnimationFrameScheduler(
            std::move(requestFrame), std::move(cancelFrame));
      });
}

RuntimeHostResult ReactRuntimeHostFacade::deliverAnimationFrame(
    unsigned long long timestampNanoseconds) noexcept {
  return invokeRuntimeHostEntry([this, timestampNanoseconds] {
    if (impl_ == nullptr) {
      throw std::runtime_error("React runtime host facade is moved-from");
    }
    const auto ownerCall = impl_->beginOwnerCall();
    impl_->reportingJavaScriptErrors([&] {
      impl_->deliverAnimationFrame(static_cast<std::uint64_t>(timestampNanoseconds));
    });
  });
}

RuntimeHostResult ReactRuntimeHostFacade::emitDeviceEvent(
    const std::string &name,
    const std::string &payloadJson) noexcept {
  // emitDeviceEvent is intentionally callable from any thread; it does not
  // touch impl_'s JSI state directly.
  if (impl_ == nullptr) {
    return RuntimeHostResult::failure("React runtime host facade is moved-from");
  }
  return invokeRuntimeHostEntry([this, &name, &payloadJson] {
    impl_->emitDeviceEvent(name.c_str(), payloadJson.c_str());
  });
}

RuntimeHostResult ReactRuntimeHostFacade::setCommandHandler(HostCommand handler) noexcept {
  return invokeRuntimeHostEntry([this, handler = std::move(handler)]() mutable {
    if (impl_ == nullptr) {
      throw std::runtime_error("React runtime host facade is moved-from");
    }
    const auto ownerCall = impl_->beginOwnerCall();
    impl_->setCommandHandler(std::move(handler));
  });
}

RuntimeHostResult ReactRuntimeHostFacade::callFunctionOnModule(
    const std::string &moduleName,
    const std::string &methodName,
    const std::string &argumentsJson) noexcept {
  return invokeRuntimeHostEntry([this, &moduleName, &methodName, &argumentsJson] {
    if (impl_ == nullptr) {
      throw std::runtime_error("React runtime host facade is moved-from");
    }
    const auto ownerCall = impl_->beginOwnerCall();
    impl_->reportingJavaScriptErrors(
        [&] { impl_->callFunctionOnModule(moduleName, methodName, argumentsJson); });
  });
}

RuntimeHostResult ReactRuntimeHostFacade::setJavaScriptLogHandler(
    JavaScriptLogHandler handler) noexcept {
  return invokeRuntimeHostEntry([this, handler = std::move(handler)]() mutable {
    if (impl_ == nullptr) {
      throw std::runtime_error("React runtime host facade is moved-from");
    }
    const auto ownerCall = impl_->beginOwnerCall();
    impl_->setJavaScriptLogHandler(std::move(handler));
  });
}

RuntimeHostResult ReactRuntimeHostFacade::enableDevelopment(DevelopmentHandler handler) noexcept {
  return invokeRuntimeHostEntry([this, handler = std::move(handler)]() mutable {
    if (impl_ == nullptr) {
      throw std::runtime_error("React runtime host facade is moved-from");
    }
    const auto ownerCall = impl_->beginOwnerCall();
    impl_->enableDevelopment(std::move(handler));
  });
}

RuntimeHostResult ReactRuntimeHostFacade::setAppState(const std::string &state) noexcept {
  return invokeRuntimeHostEntry([this, &state] {
    if (impl_ == nullptr) {
      throw std::runtime_error("React runtime host facade is moved-from");
    }
    const auto ownerCall = impl_->beginOwnerCall();
    impl_->setAppState(state.c_str());
  });
}

unsigned int ReactRuntimeHostFacade::surfaceCount() const noexcept {
  try {
    if (impl_ == nullptr) {
      return 0u;
    }
    const auto ownerCall = impl_->beginOwnerCall();
    return static_cast<unsigned int>(impl_->surfaceCount());
  } catch (...) {
    return 0u;
  }
}

FabricMountReport ReactRuntimeHostFacade::readFabricMountReport() const noexcept {
  try {
    if (impl_ == nullptr) {
      return FabricMountReport{};
    }
    const auto ownerCall = impl_->beginOwnerCall();
    return impl_->readFabricMountReport();
  } catch (...) {
    return FabricMountReport{};
  }
}

RuntimeHostResult ReactRuntimeHostFacade::setMountingObserver(
    std::shared_ptr<MountingObserver> observer) noexcept {
  return invokeRuntimeHostEntry([this, observer = std::move(observer)]() mutable {
    if (impl_ == nullptr) {
      throw std::runtime_error("React runtime host facade is moved-from");
    }
    const auto ownerCall = impl_->beginOwnerCall();
    impl_->setMountingObserver(std::move(observer));
  });
}

RuntimeHostResult ReactRuntimeHostFacade::setTextMeasureFunction(
    TextMeasureFunction measure) noexcept {
  return invokeRuntimeHostEntry([this, measure = std::move(measure)]() mutable {
    if (impl_ == nullptr) {
      throw std::runtime_error("React runtime host facade is moved-from");
    }
    const auto ownerCall = impl_->beginOwnerCall();
    impl_->setTextMeasureFunction(std::move(measure));
  });
}

RuntimeHostResult ReactRuntimeHostFacade::setDisplayMetrics(
    double width,
    double height,
    double scale,
    double fontScale) noexcept {
  if (impl_ == nullptr) {
    return RuntimeHostResult::failure("React runtime host facade is moved-from");
  }
  // Thread-safe: the impl's `displayMetricsState_` is mutex-protected
  // and the TurboModule reads it on demand. Safe to call from any
  // thread (the compositor frame-update path is main-thread today,
  // but networking-driven hot-reload may not be).
  return invokeRuntimeHostEntry([this, width, height, scale, fontScale] {
    impl_->setDisplayMetrics(width, height, scale, fontScale);
  });
}

bool ReactRuntimeHostFacade::hermesCanCreateRuntime() noexcept {
  return ::nucleus::react::hermesCanCreateRuntime();
}

unsigned int ReactRuntimeHostFacade::hermesBytecodeVersion() noexcept {
  return ::nucleus::react::hermesBytecodeVersion();
}

bool ReactRuntimeHostFacade::hermesIntlDateTimeFormatWorks() noexcept {
  return ::nucleus::react::hermesIntlDateTimeFormatWorks();
}

} // namespace nucleus::react
