#include <NucleusReactRuntime/NucleusAnimationFrameClock.hpp>
#include <NucleusReactRuntime/NucleusAnimationModules.hpp>

#include <reanimated/NativeModules/ReanimatedModuleProxy.h>
#include <reanimated/RuntimeDecorators/RNRuntimeDecorator.h>
#include <reanimated/Tools/PlatformDepMethodsHolder.h>
#include <worklets/NativeModules/WorkletsModuleProxy.h>
#include <worklets/Tools/PlatformLogger.h>
#include <worklets/Tools/RNRuntimeStatus.h>
#include <worklets/Tools/UIScheduler.h>
#include <worklets/WorkletRuntime/BundleModeConfig.h>
#include <worklets/Tools/JSScheduler.h>
#include <worklets/WorkletRuntime/RuntimeBindings.h>

#include <cstdio>
#include <optional>
#include <stdexcept>
#include <utility>

namespace {

// Worklets' "UI thread" is the React runtime's owner in Nucleus: the host
// renders from the mounting layer, so worklet UI jobs drain through the JS call
// invoker. The scheduling contract follows worklets' own Apple scheduler: a job
// submitted within the owner's call with nothing queued and no drain active
// runs inline, everything else queues behind one requested drain.
class NucleusUIScheduler final
    : public worklets::UIScheduler,
      public std::enable_shared_from_this<NucleusUIScheduler> {
public:
  NucleusUIScheduler(std::shared_ptr<facebook::react::CallInvoker> jsInvoker,
                     const nucleus::react::JavaScriptExecutionContext &executionContext)
      : jsInvoker_(std::move(jsInvoker)), executionContext_(executionContext) {}

  void scheduleOnUI(std::function<void()> job) override {
    if (canInvokeSync()) {
      invokeSync(job, [this] { requestTrigger(); });
      return;
    }
    worklets::UIScheduler::scheduleOnUI(std::move(job));
    if (isOnUIThread() && drainingUI_) {
      return;
    }
    requestTrigger();
  }

protected:
  bool queryIsOnUIThread() const override {
    return executionContext_.isCurrent();
  }

private:
  void requestTrigger() {
    if (scheduledOnUI_.exchange(true)) {
      return;
    }
    jsInvoker_->invokeAsync(
        [weakSelf = weak_from_this()](facebook::jsi::Runtime &) {
          if (auto self = weakSelf.lock()) {
            self->triggerUI([self] { self->requestTrigger(); });
          }
        });
  }

  std::shared_ptr<facebook::react::CallInvoker> jsInvoker_;
  const nucleus::react::JavaScriptExecutionContext &executionContext_;
};

facebook::jsi::Value booleanResult(bool value) {
  return facebook::jsi::Value(value);
}

} // namespace

namespace nucleus::react {

class NucleusAnimationModules::Impl final {
public:
  Impl(facebook::jsi::Runtime &runtime,
       std::shared_ptr<facebook::react::CallInvoker> jsInvoker,
       std::shared_ptr<NucleusAnimationFrameClock> frameClock,
       const JavaScriptExecutionContext &executionContext,
       UIManagerProvider uiManagerProvider)
      : runtime_(runtime), jsInvoker_(std::move(jsInvoker)),
        frameClock_(std::move(frameClock)), executionContext_(executionContext),
        uiManagerProvider_(std::move(uiManagerProvider)) {}

  ~Impl() { shutdown(); }

  class WorkletsTurboModule final : public facebook::react::TurboModule {
  public:
    explicit WorkletsTurboModule(Impl &owner)
        : facebook::react::TurboModule("WorkletsModule", owner.jsInvoker_),
          owner_(owner) {}

    facebook::jsi::Value
    get(facebook::jsi::Runtime &runtime,
        const facebook::jsi::PropNameID &property) override {
      const auto name = property.utf8(runtime);
      if (name == "installTurboModule") {
        return facebook::jsi::Function::createFromHostFunction(
            runtime, property, 1,
            [this](facebook::jsi::Runtime &runtime,
                   const facebook::jsi::Value &,
                   const facebook::jsi::Value *arguments,
                   std::size_t count) -> facebook::jsi::Value {
              const bool bundleMode =
                  count > 0 && arguments[0].isBool() && arguments[0].getBool();
              if (bundleMode) {
                throw facebook::jsi::JSError(
                    runtime, "Nucleus does not support Worklets bundle mode");
              }
              owner_.installWorklets();
              return booleanResult(true);
            });
      }
      if (name == "start") {
        return facebook::jsi::Function::createFromHostFunction(
            runtime, property, 0,
            [this](facebook::jsi::Runtime &, const facebook::jsi::Value &,
                   const facebook::jsi::Value *,
                   std::size_t) -> facebook::jsi::Value {
              owner_.startWorklets();
              return booleanResult(true);
            });
      }
      if (name == "toggleSlowAnimationsOnUIRuntime") {
        return facebook::jsi::Function::createFromHostFunction(
            runtime, property, 0,
            [](facebook::jsi::Runtime &runtime, const facebook::jsi::Value &,
               const facebook::jsi::Value *,
               std::size_t) -> facebook::jsi::Value {
              throw facebook::jsi::JSError(
                  runtime,
                  "Slow Worklets animations are unsupported on Nucleus");
            });
      }
      return facebook::jsi::Value::undefined();
    }

  private:
    Impl &owner_;
  };

  class ReanimatedTurboModule final : public facebook::react::TurboModule {
  public:
    explicit ReanimatedTurboModule(Impl &owner)
        : facebook::react::TurboModule("ReanimatedModule", owner.jsInvoker_),
          owner_(owner) {}

    facebook::jsi::Value
    get(facebook::jsi::Runtime &runtime,
        const facebook::jsi::PropNameID &property) override {
      if (property.utf8(runtime) != "installTurboModule") {
        return facebook::jsi::Value::undefined();
      }
      return facebook::jsi::Function::createFromHostFunction(
          runtime, property, 0,
          [this](facebook::jsi::Runtime &, const facebook::jsi::Value &,
                 const facebook::jsi::Value *,
                 std::size_t) -> facebook::jsi::Value {
            owner_.installReanimated();
            return booleanResult(true);
          });
    }

  private:
    Impl &owner_;
  };

  std::shared_ptr<facebook::react::TurboModule> workletsModule() {
    if (workletsTurboModule_ == nullptr) {
      workletsTurboModule_ = std::make_shared<WorkletsTurboModule>(*this);
    }
    return workletsTurboModule_;
  }

  std::shared_ptr<facebook::react::TurboModule> reanimatedModule() {
    if (reanimatedTurboModule_ == nullptr) {
      reanimatedTurboModule_ = std::make_shared<ReanimatedTurboModule>(*this);
    }
    return reanimatedTurboModule_;
  }

  void shutdown() noexcept {
    if (runtimeStatus_ != nullptr) {
      runtimeStatus_->setDead();
    }
    reanimatedProxy_.reset();
    workletsProxy_.reset();
    uiScheduler_.reset();
    runtimeStatus_.reset();
  }

private:
  void requireOwnerCall(const char *operation) const {
    if (!executionContext_.isCurrent()) {
      throw std::runtime_error(std::string(operation) +
                               " must run within the React runtime owner's call");
    }
  }

  void installWorklets() {
    requireOwnerCall("Worklets installation");
    if (workletsProxy_ != nullptr) {
      return;
    }
    uiScheduler_ =
        std::make_shared<NucleusUIScheduler>(jsInvoker_, executionContext_);
    runtimeStatus_ = std::make_shared<worklets::RNRuntimeStatus>();
    std::weak_ptr<NucleusAnimationFrameClock> weakClock = frameClock_;
    auto runtimeBindings =
        std::make_shared<worklets::RuntimeBindings>(worklets::RuntimeBindings{
            .requestAnimationFrame =
                [weakClock](std::function<void(const double)> callback) {
                  if (auto clock = weakClock.lock()) {
                    clock->requestNativeFrame(std::move(callback));
                  }
                },
            .nativeLoggingHook = {},
        });
    auto jsScheduler = std::make_shared<worklets::JSScheduler>(
        runtime_, jsInvoker_, [context = &executionContext_]() {
          return context->isCurrent();
        });
    auto proxy = std::make_shared<worklets::WorkletsModuleProxy>(
        jsScheduler, uiScheduler_, runtimeBindings, runtimeStatus_);
    // Legacy mode: the UI Worklet Runtime starts from the unpacker the bundle
    // hands over, so attaching supplies the disabled Bundle Mode config.
    proxy->attachToRNRuntime(runtime_, worklets::BundleModeConfig{
                                           .enabled = false,
                                           .script = nullptr,
                                           .sourceURL = "",
                                       });
    workletsProxy_ = std::move(proxy);
  }

  void startWorklets() {
    requireOwnerCall("Worklets start");
    if (workletsProxy_ == nullptr) {
      throw std::runtime_error("Worklets must be installed before start");
    }
    workletsProxy_->start();
  }

  void installReanimated() {
    requireOwnerCall("Reanimated installation");
    if (reanimatedProxy_ != nullptr) {
      return;
    }
    if (workletsProxy_ == nullptr) {
      throw std::runtime_error("Worklets must be installed before Reanimated");
    }
    auto uiManager = uiManagerProvider_();
    if (uiManager == nullptr) {
      throw std::runtime_error("Fabric must be installed before Reanimated");
    }

    std::weak_ptr<NucleusAnimationFrameClock> weakClock = frameClock_;
    reanimated::PlatformDepMethodsHolder methods{
        .requestRender =
            [weakClock](std::function<void(const double)> callback) {
              if (auto clock = weakClock.lock()) {
                clock->requestNativeFrame(std::move(callback));
              }
            },
        .synchronouslyUpdateUIPropsFunction =
            [weakManager = std::weak_ptr<facebook::react::UIManager>(
                 uiManager)](const int tag, const folly::dynamic &props) {
              if (auto manager = weakManager.lock()) {
                manager->synchronouslyUpdateViewOnUIThread(tag, props);
              }
            },
        .getAnimationTimestamp =
            [weakClock]() {
              if (auto clock = weakClock.lock()) {
                return clock->now().count();
              }
              return 0.0;
            },
        .isSensorAvailable = [](int) { return false; },
        .registerSensor = [](int, int, int,
                             std::function<void(double[], int)>) { return -1; },
        .unregisterSensor = [](int) {},
        .setGestureStateFunction = [](int, int) {},
        .subscribeForKeyboardEvents = [](std::function<void(int, int)>, bool,
                                         bool) { return -1; },
        .unsubscribeFromKeyboardEvents = [](int) {},
        .maybeFlushUIUpdatesQueueFunction = [] {},
        .attachPseudoSelector = [](facebook::react::Tag,
                                   reanimated::PseudoSelector,
                                   std::function<void(bool)>) {},
        .detachPseudoSelector = [](facebook::react::Tag,
                                   reanimated::PseudoSelector) {},
        // Mounted-view read-back serves reanimated's runtime tests; Nucleus
        // has no platform view to read, which reanimated reports as null.
        .obtainMountedViewProps =
            [](facebook::react::Tag, bool)
                -> std::optional<reanimated::MountedViewProps> {
              return std::nullopt;
            },
        // No platform backends: CSS transitions and animations run on
        // reanimated's C++ loop and commit through the animation backend.
        .platformTransitionBackend = nullptr,
        .platformAnimationFactory = nullptr,
    };

    reanimatedProxy_ = std::make_shared<reanimated::ReanimatedModuleProxy>(
        workletsProxy_->getUIWorkletRuntime(), uiScheduler_, runtime_,
        jsInvoker_, methods, false);
    reanimatedProxy_->init(methods);
    reanimated::RNRuntimeDecorator::decorate(
        runtime_, workletsProxy_->getUIWorkletRuntime()->getJSIRuntime(),
        reanimatedProxy_);
    reanimatedProxy_->initializeFabric(uiManager);
  }

  facebook::jsi::Runtime &runtime_;
  std::shared_ptr<facebook::react::CallInvoker> jsInvoker_;
  std::shared_ptr<NucleusAnimationFrameClock> frameClock_;
  const JavaScriptExecutionContext &executionContext_;
  UIManagerProvider uiManagerProvider_;
  std::shared_ptr<NucleusUIScheduler> uiScheduler_;
  std::shared_ptr<worklets::RNRuntimeStatus> runtimeStatus_;
  std::shared_ptr<worklets::WorkletsModuleProxy> workletsProxy_;
  std::shared_ptr<reanimated::ReanimatedModuleProxy> reanimatedProxy_;
  std::shared_ptr<WorkletsTurboModule> workletsTurboModule_;
  std::shared_ptr<ReanimatedTurboModule> reanimatedTurboModule_;
};

NucleusAnimationModules::NucleusAnimationModules(
    facebook::jsi::Runtime &runtime,
    std::shared_ptr<facebook::react::CallInvoker> jsInvoker,
    std::shared_ptr<NucleusAnimationFrameClock> frameClock,
    const JavaScriptExecutionContext &executionContext,
    UIManagerProvider uiManagerProvider)
    : impl_(std::make_unique<Impl>(runtime, std::move(jsInvoker),
                                   std::move(frameClock), executionContext,
                                   std::move(uiManagerProvider))) {}

NucleusAnimationModules::~NucleusAnimationModules() = default;

std::shared_ptr<facebook::react::TurboModule>
NucleusAnimationModules::workletsModule() {
  return impl_->workletsModule();
}

std::shared_ptr<facebook::react::TurboModule>
NucleusAnimationModules::reanimatedModule() {
  return impl_->reanimatedModule();
}

void NucleusAnimationModules::shutdown() noexcept { impl_->shutdown(); }

} // namespace nucleus::react

namespace worklets {

void PlatformLogger::log(const char *value) {
  std::fprintf(stderr, "%s\n", value);
}

void PlatformLogger::log(const std::string &value) { log(value.c_str()); }

void PlatformLogger::log(const double value) {
  std::fprintf(stderr, "%f\n", value);
}

void PlatformLogger::log(const int value) {
  std::fprintf(stderr, "%d\n", value);
}

void PlatformLogger::log(const bool value) {
  std::fprintf(stderr, "%s\n", value ? "true" : "false");
}

} // namespace worklets
