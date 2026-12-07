#include "NucleusDevelopmentModules.hpp"

#include <filesystem>
#include <fstream>
#include <iterator>
#include <system_error>
#include <utility>

namespace nucleus::react {

namespace {

void raise(
    const DevelopmentHandler &handler,
    DevelopmentRequestKind kind,
    std::string message = {},
    bool enabled = false) {
  DevelopmentRequest request;
  request.kind = kind;
  request.message = std::move(message);
  request.enabled = enabled;
  handler(request);
}

} // namespace

NucleusDevSettingsModule::NucleusDevSettingsModule(
    std::shared_ptr<facebook::react::CallInvoker> jsInvoker,
    std::shared_ptr<const DevelopmentHandler> handler)
    : NativeDevSettingsCxxSpec(std::move(jsInvoker)), handler_(std::move(handler)) {}

NucleusReactDevToolsSettingsManagerModule::NucleusReactDevToolsSettingsManagerModule(
    std::shared_ptr<facebook::react::CallInvoker> jsInvoker,
    std::string storageDirectory)
    : NativeReactDevToolsSettingsManagerCxxSpec(std::move(jsInvoker)),
      path_((std::filesystem::path(storageDirectory) / "react-devtools-hook-settings.json")
                .string()) {}

void NucleusReactDevToolsSettingsManagerModule::setGlobalHookSettings(
    facebook::jsi::Runtime &rt,
    facebook::jsi::String settings) {
  const auto path = std::filesystem::path(path_);
  std::error_code error;
  std::filesystem::create_directories(path.parent_path(), error);
  std::ofstream out(path, std::ios::binary | std::ios::trunc);
  if (error || !out) {
    throw facebook::jsi::JSError(rt, "could not store React DevTools settings at " + path_);
  }
  out << settings.utf8(rt);
}

std::optional<facebook::jsi::String> NucleusReactDevToolsSettingsManagerModule::getGlobalHookSettings(
    facebook::jsi::Runtime &rt) {
  std::ifstream in(path_, std::ios::binary);
  if (!in) {
    // Nothing stored yet: React DevTools starts with its defaults.
    return std::nullopt;
  }
  std::string settings{std::istreambuf_iterator<char>(in), std::istreambuf_iterator<char>()};
  return facebook::jsi::String::createFromUtf8(rt, settings);
}

void NucleusDevSettingsModule::reload(facebook::jsi::Runtime & /*rt*/) {
  raise(*handler_, DevelopmentRequestKind::Reload);
}

void NucleusDevSettingsModule::reloadWithReason(
    facebook::jsi::Runtime & /*rt*/,
    const std::string &reason) {
  raise(*handler_, DevelopmentRequestKind::Reload, reason);
}

void NucleusDevSettingsModule::onFastRefresh(facebook::jsi::Runtime & /*rt*/) {
  raise(*handler_, DevelopmentRequestKind::FastRefreshApplied);
}

void NucleusDevSettingsModule::setHotLoadingEnabled(
    facebook::jsi::Runtime & /*rt*/,
    bool isHotLoadingEnabled) {
  raise(*handler_, DevelopmentRequestKind::SetHotLoadingEnabled, {}, isHotLoadingEnabled);
}

// Remote debugging ran the bundle in a browser, which React Native removed;
// DevTools attaches to the runtime itself.
void NucleusDevSettingsModule::setIsDebuggingRemotely(facebook::jsi::Runtime & /*rt*/, bool) {}

void NucleusDevSettingsModule::setProfilingEnabled(
    facebook::jsi::Runtime & /*rt*/,
    bool isProfilingEnabled) {
  raise(*handler_, DevelopmentRequestKind::SetProfilingEnabled, {}, isProfilingEnabled);
}

void NucleusDevSettingsModule::toggleElementInspector(facebook::jsi::Runtime & /*rt*/) {
  raise(*handler_, DevelopmentRequestKind::ToggleElementInspector);
}

void NucleusDevSettingsModule::addMenuItem(facebook::jsi::Runtime & /*rt*/, const std::string &title) {
  raise(*handler_, DevelopmentRequestKind::AddMenuItem, title);
}

// No Nucleus host has a shake gesture.
void NucleusDevSettingsModule::setIsShakeToShowDevMenuEnabled(
    facebook::jsi::Runtime & /*rt*/,
    bool) {}

void NucleusDevSettingsModule::openDebugger(facebook::jsi::Runtime & /*rt*/) {
  raise(*handler_, DevelopmentRequestKind::OpenDebugger);
}

// `didPressMenuItem` reaches JavaScript through the device event emitter,
// which keeps its own listeners.
void NucleusDevSettingsModule::addListener(facebook::jsi::Runtime & /*rt*/, const std::string &) {}
void NucleusDevSettingsModule::removeListeners(facebook::jsi::Runtime & /*rt*/, double) {}

NucleusDevMenuModule::NucleusDevMenuModule(
    std::shared_ptr<facebook::react::CallInvoker> jsInvoker,
    std::shared_ptr<const DevelopmentHandler> handler)
    : NativeDevMenuCxxSpec(std::move(jsInvoker)), handler_(std::move(handler)) {}

void NucleusDevMenuModule::show(facebook::jsi::Runtime & /*rt*/) {
  raise(*handler_, DevelopmentRequestKind::ShowDevMenu);
}

void NucleusDevMenuModule::reload(facebook::jsi::Runtime & /*rt*/) {
  raise(*handler_, DevelopmentRequestKind::Reload, "DevMenu.reload");
}

void NucleusDevMenuModule::setProfilingEnabled(facebook::jsi::Runtime & /*rt*/, bool enabled) {
  raise(*handler_, DevelopmentRequestKind::SetProfilingEnabled, {}, enabled);
}

void NucleusDevMenuModule::setHotLoadingEnabled(facebook::jsi::Runtime & /*rt*/, bool enabled) {
  raise(*handler_, DevelopmentRequestKind::SetHotLoadingEnabled, {}, enabled);
}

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
