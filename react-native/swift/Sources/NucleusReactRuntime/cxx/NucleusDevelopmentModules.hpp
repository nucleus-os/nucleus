#pragma once

#include <memory>
#include <optional>
#include <string>

#include <FBReactNativeSpec/FBReactNativeSpecJSI.h>
#include <NucleusReactRuntime/Development.hpp>

namespace nucleus::react {

// React Native's development modules, answered by the host's development
// handler. React Native's C++ platform has versions of these, but they hold
// its dev-server helper, which links OpenSSL and its own HTTP stack; the
// host's view owns the server connection instead, so these only forward.

class NucleusDevSettingsModule final
    : public facebook::react::NativeDevSettingsCxxSpec<NucleusDevSettingsModule> {
 public:
  NucleusDevSettingsModule(
      std::shared_ptr<facebook::react::CallInvoker> jsInvoker,
      std::shared_ptr<const DevelopmentHandler> handler);

  void reload(facebook::jsi::Runtime &rt);
  void reloadWithReason(facebook::jsi::Runtime &rt, const std::string &reason);
  void onFastRefresh(facebook::jsi::Runtime &rt);
  void setHotLoadingEnabled(facebook::jsi::Runtime &rt, bool isHotLoadingEnabled);
  void setIsDebuggingRemotely(facebook::jsi::Runtime &rt, bool isDebuggingRemotelyEnabled);
  void setProfilingEnabled(facebook::jsi::Runtime &rt, bool isProfilingEnabled);
  void toggleElementInspector(facebook::jsi::Runtime &rt);
  void addMenuItem(facebook::jsi::Runtime &rt, const std::string &title);
  void setIsShakeToShowDevMenuEnabled(facebook::jsi::Runtime &rt, bool enabled);
  void openDebugger(facebook::jsi::Runtime &rt);
  void addListener(facebook::jsi::Runtime &rt, const std::string &eventName);
  void removeListeners(facebook::jsi::Runtime &rt, double count);

 private:
  std::shared_ptr<const DevelopmentHandler> handler_;
};

class NucleusLogBoxModule final
    : public facebook::react::NativeLogBoxCxxSpec<NucleusLogBoxModule> {
 public:
  NucleusLogBoxModule(
      std::shared_ptr<facebook::react::CallInvoker> jsInvoker,
      std::shared_ptr<const DevelopmentHandler> handler);

  void show(facebook::jsi::Runtime &rt);
  void hide(facebook::jsi::Runtime &rt);

 private:
  std::shared_ptr<const DevelopmentHandler> handler_;
};

class NucleusDevLoadingViewModule final
    : public facebook::react::NativeDevLoadingViewCxxSpec<NucleusDevLoadingViewModule> {
 public:
  NucleusDevLoadingViewModule(
      std::shared_ptr<facebook::react::CallInvoker> jsInvoker,
      std::shared_ptr<const DevelopmentHandler> handler);

  void showMessage(
      facebook::jsi::Runtime &rt,
      const std::string &message,
      std::optional<std::int32_t> textColor,
      std::optional<std::int32_t> backgroundColor,
      std::optional<bool> dismissButton);
  void hide(facebook::jsi::Runtime &rt);

 private:
  std::shared_ptr<const DevelopmentHandler> handler_;
};

} // namespace nucleus::react
