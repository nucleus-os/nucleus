#include "NucleusDevelopmentModules.hpp"

#include <utility>

namespace nucleus::react {

namespace {

void raise(const DevelopmentHandler &handler, DevelopmentRequestKind kind, std::string message = {}) {
  DevelopmentRequest request;
  request.kind = kind;
  request.message = std::move(message);
  handler(request);
}

} // namespace

NucleusDevSettingsModule::NucleusDevSettingsModule(
    std::shared_ptr<facebook::react::CallInvoker> jsInvoker,
    std::shared_ptr<const DevelopmentHandler> handler)
    : NativeDevSettingsCxxSpec(std::move(jsInvoker)), handler_(std::move(handler)) {}

void NucleusDevSettingsModule::reload(facebook::jsi::Runtime & /*rt*/) {
  raise(*handler_, DevelopmentRequestKind::Reload);
}

void NucleusDevSettingsModule::reloadWithReason(
    facebook::jsi::Runtime & /*rt*/,
    const std::string &reason) {
  raise(*handler_, DevelopmentRequestKind::Reload, reason);
}

// Fast Refresh is always on while the view is connected to its server, and
// React Native's own HMR client reports its progress through DevLoadingView.
void NucleusDevSettingsModule::onFastRefresh(facebook::jsi::Runtime & /*rt*/) {}
void NucleusDevSettingsModule::setHotLoadingEnabled(facebook::jsi::Runtime & /*rt*/, bool) {}

// Remote debugging, the profiler toggle, the element inspector, and the
// developer menu have no Nucleus counterpart; the debugger connects through
// Metro's inspector endpoints instead.
void NucleusDevSettingsModule::setIsDebuggingRemotely(facebook::jsi::Runtime & /*rt*/, bool) {}
void NucleusDevSettingsModule::setProfilingEnabled(facebook::jsi::Runtime & /*rt*/, bool) {}
void NucleusDevSettingsModule::toggleElementInspector(facebook::jsi::Runtime & /*rt*/) {}
void NucleusDevSettingsModule::addMenuItem(facebook::jsi::Runtime & /*rt*/, const std::string &) {}
void NucleusDevSettingsModule::setIsShakeToShowDevMenuEnabled(
    facebook::jsi::Runtime & /*rt*/,
    bool) {}
void NucleusDevSettingsModule::openDebugger(facebook::jsi::Runtime & /*rt*/) {}
void NucleusDevSettingsModule::addListener(facebook::jsi::Runtime & /*rt*/, const std::string &) {}
void NucleusDevSettingsModule::removeListeners(facebook::jsi::Runtime & /*rt*/, double) {}

NucleusLogBoxModule::NucleusLogBoxModule(
    std::shared_ptr<facebook::react::CallInvoker> jsInvoker,
    std::shared_ptr<const DevelopmentHandler> handler)
    : NativeLogBoxCxxSpec(std::move(jsInvoker)), handler_(std::move(handler)) {}

void NucleusLogBoxModule::show(facebook::jsi::Runtime & /*rt*/) {
  raise(*handler_, DevelopmentRequestKind::ShowLogBox);
}

void NucleusLogBoxModule::hide(facebook::jsi::Runtime & /*rt*/) {
  raise(*handler_, DevelopmentRequestKind::HideLogBox);
}

NucleusDevLoadingViewModule::NucleusDevLoadingViewModule(
    std::shared_ptr<facebook::react::CallInvoker> jsInvoker,
    std::shared_ptr<const DevelopmentHandler> handler)
    : NativeDevLoadingViewCxxSpec(std::move(jsInvoker)), handler_(std::move(handler)) {}

void NucleusDevLoadingViewModule::showMessage(
    facebook::jsi::Runtime & /*rt*/,
    const std::string &message,
    std::optional<std::int32_t> textColor,
    std::optional<std::int32_t> backgroundColor,
    std::optional<bool> /*dismissButton*/) {
  DevelopmentRequest request;
  request.kind = DevelopmentRequestKind::ShowLoadingMessage;
  request.message = message;
  request.hasTextColor = textColor.has_value();
  request.textColor = textColor.value_or(0);
  request.hasBackgroundColor = backgroundColor.has_value();
  request.backgroundColor = backgroundColor.value_or(0);
  (*handler_)(request);
}

void NucleusDevLoadingViewModule::hide(facebook::jsi::Runtime & /*rt*/) {
  raise(*handler_, DevelopmentRequestKind::HideLoadingMessage);
}

} // namespace nucleus::react
