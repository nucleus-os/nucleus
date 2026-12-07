#pragma once

#include <NucleusReactRuntime/Inspector.hpp>

#include <jsinspector-modern/HostTarget.h>
#include <jsinspector-modern/RuntimeTarget.h>
#include <react/threading/TaskDispatchThread.h>
#include <ReactCommon/RuntimeExecutor.h>

#include <memory>
#include <string>

namespace nucleus::react {

class InspectorPage;
class InspectorHostImpl;

// One runtime's place in an inspector page: its instance and runtime targets.
// Destroying it unregisters both, waiting for the inspector's thread, so the
// runtime it names can be destroyed after it. It is destroyed on the runtime's
// owner, never on the inspector's thread.
class InspectorRuntimeRegistration final {
 public:
  ~InspectorRuntimeRegistration();
  InspectorRuntimeRegistration(const InspectorRuntimeRegistration &) = delete;
  InspectorRuntimeRegistration &operator=(const InspectorRuntimeRegistration &) = delete;

 private:
  friend class InspectorHostImpl;
  InspectorRuntimeRegistration() = default;

  struct InstanceDelegate final
      : facebook::react::jsinspector_modern::InstanceTargetDelegate {};

  std::shared_ptr<InspectorHostImpl> host_;
  InstanceDelegate instanceDelegate_;
  facebook::react::jsinspector_modern::InstanceTarget *instance_{nullptr};
  facebook::react::jsinspector_modern::RuntimeTarget *runtime_{nullptr};
};

// The inspector page and the thread it lives on. The page is reached on that
// thread only, and through weak references, so the page and the thread are
// destroyed here, after the thread has stopped, rather than on it.
class InspectorHostImpl final : public std::enable_shared_from_this<InspectorHostImpl> {
 public:
  InspectorHostImpl(
      NetworkTransport transport,
      std::string appIdentifier,
      std::string deviceName,
      InspectorHostDelegate delegate);
  ~InspectorHostImpl();
  InspectorHostImpl(const InspectorHostImpl &) = delete;
  InspectorHostImpl &operator=(const InspectorHostImpl &) = delete;

  void connect(std::string url);
  void resume();
  void recordFrame(
      std::uint64_t predictedPresentationNanoseconds,
      std::uint64_t vsyncIntervalNanoseconds);

  // Registers a runtime and the executor that runs work in it with the page,
  // as a new instance: DevTools sees the page's next execution context.
  std::unique_ptr<InspectorRuntimeRegistration> registerRuntime(
      facebook::react::jsinspector_modern::RuntimeTargetDelegate &delegate,
      facebook::react::RuntimeExecutor executor);

 private:
  friend class InspectorRuntimeRegistration;

  // Held through a shared pointer so a transport callback that arrives after
  // the host is gone finds no thread rather than a destroyed one.
  std::shared_ptr<facebook::react::TaskDispatchThread> thread_;
  std::shared_ptr<InspectorPage> page_;
};

} // namespace nucleus::react
