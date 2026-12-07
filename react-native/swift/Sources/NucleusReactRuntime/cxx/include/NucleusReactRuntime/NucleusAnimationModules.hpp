#pragma once

#include <functional>
#include <memory>

#include <ReactCommon/CallInvoker.h>
#include <ReactCommon/TurboModule.h>
#include <jsi/jsi.h>
#include <react/renderer/uimanager/UIManager.h>

#include <NucleusReactRuntime/NucleusAnimationFrameClock.hpp>


namespace nucleus::react {


// Owns the Worklets and Reanimated native module pair for one React runtime.
// Both modules share the runtime's CallInvoker, presentation clock, and Fabric
// UIManager. Worklets' UI thread is the main actor, as on iOS: UI jobs and
// Reanimated's frame callbacks run there, while the modules themselves are
// installed and called on the JavaScript thread.
class NucleusAnimationModules final {
public:
  using UIManagerProvider =
      std::function<std::shared_ptr<facebook::react::UIManager>()>;

  NucleusAnimationModules(
      facebook::jsi::Runtime &runtime,
      std::shared_ptr<facebook::react::CallInvoker> jsInvoker,
      std::shared_ptr<NucleusAnimationFrameClock> frameClock,
      AnimationThreads threads,
      UIManagerProvider uiManagerProvider);
  ~NucleusAnimationModules();

  NucleusAnimationModules(const NucleusAnimationModules &) = delete;
  NucleusAnimationModules &operator=(const NucleusAnimationModules &) = delete;

  std::shared_ptr<facebook::react::TurboModule> workletsModule();
  std::shared_ptr<facebook::react::TurboModule> reanimatedModule();
  void shutdown() noexcept;

private:
  class Impl;
  std::unique_ptr<Impl> impl_;
};

} // namespace nucleus::react
