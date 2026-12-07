#include <NucleusReactRuntime/MountingObserver.hpp>

#include <memory>
#include <utility>

namespace nucleus::react {

namespace {

class SwiftMountingObserverBridge final : public MountingObserver {
 public:
  SwiftMountingObserverBridge(
      MountDidMount didMount,
      MountDidFinish didFinish,
      MountDidDispatchCommand didDispatchCommand)
      : didMount_(std::move(didMount)),
        didFinish_(std::move(didFinish)),
        didDispatchCommand_(std::move(didDispatchCommand)) {}

  void didMount(const MountMutation &mutation) override {
    didMount_(mutation);
  }

  void didFinishTransaction(std::int32_t surfaceId) override {
    didFinish_(surfaceId);
  }

  void didDispatchCommand(
      std::int32_t surfaceId,
      std::int32_t tag,
      const std::string &name,
      const std::string &argumentsJson) override {
    didDispatchCommand_(surfaceId, tag, name, argumentsJson);
  }

 private:
  MountDidMount didMount_;
  MountDidFinish didFinish_;
  MountDidDispatchCommand didDispatchCommand_;
};

} // namespace

std::shared_ptr<MountingObserver> makeMountingObserver(
    MountDidMount didMount,
    MountDidFinish didFinish,
    MountDidDispatchCommand didDispatchCommand) noexcept {
  if (!didMount || !didFinish || !didDispatchCommand) {
    return {};
  }
  try {
    return std::make_shared<SwiftMountingObserverBridge>(
        std::move(didMount), std::move(didFinish), std::move(didDispatchCommand));
  } catch (...) {
    return {};
  }
}

} // namespace nucleus::react
