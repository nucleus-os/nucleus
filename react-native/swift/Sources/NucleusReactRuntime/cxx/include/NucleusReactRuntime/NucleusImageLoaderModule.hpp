#pragma once

#include <memory>
#include <string>

#include <FBReactNativeSpec/FBReactNativeSpecJSI.h>
#include <react/bridging/Promise.h>

#include <NucleusReactRuntime/ImageLoader.hpp>

namespace nucleus::react {

// React Native's `ImageLoader` module, as its iOS `Image` calls it, over the
// embedding host's image pipeline: `getSize` reports an image's pixel
// dimensions, `prefetchImage` loads it into the pipeline's cache, and
// `queryCache` reports which images the cache holds.
class NucleusImageLoaderModule final
    : public facebook::react::NativeImageLoaderIOSCxxSpec<NucleusImageLoaderModule> {
 public:
  NucleusImageLoaderModule(
      std::shared_ptr<facebook::react::CallInvoker> jsInvoker,
      std::shared_ptr<ImageLoaderSlot> loader);

  facebook::jsi::Object getConstants(facebook::jsi::Runtime &rt);
  facebook::react::AsyncPromise<std::vector<double>> getSize(
      facebook::jsi::Runtime &rt,
      const std::string &uri);
  facebook::react::AsyncPromise<std::map<std::string, double>> getSizeWithHeaders(
      facebook::jsi::Runtime &rt,
      const std::string &uri,
      facebook::jsi::Object headers);
  facebook::react::AsyncPromise<bool> prefetchImage(
      facebook::jsi::Runtime &rt,
      const std::string &uri);
  facebook::react::AsyncPromise<bool> prefetchImageWithMetadata(
      facebook::jsi::Runtime &rt,
      const std::string &uri,
      const std::string &queryRootName,
      double rootTag);
  facebook::react::AsyncPromise<std::map<std::string, std::string>> queryCache(
      facebook::jsi::Runtime &rt,
      const std::vector<std::string> &uris);

 private:
  std::shared_ptr<ImageLoaderSlot> loader_;
};

} // namespace nucleus::react
