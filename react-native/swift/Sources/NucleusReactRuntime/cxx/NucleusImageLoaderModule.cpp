#include <NucleusReactRuntime/NucleusImageLoaderModule.hpp>

#include <utility>

namespace nucleus::react {

namespace {

constexpr const char *kNoLoader = "The image loader is not installed";

} // namespace

NucleusImageLoaderModule::NucleusImageLoaderModule(
    std::shared_ptr<facebook::react::CallInvoker> jsInvoker,
    std::shared_ptr<ImageLoaderSlot> loader)
    : NativeImageLoaderIOSCxxSpec(std::move(jsInvoker)), loader_(std::move(loader)) {}

facebook::jsi::Object NucleusImageLoaderModule::getConstants(facebook::jsi::Runtime &rt) {
  return facebook::jsi::Object(rt);
}

facebook::react::AsyncPromise<std::vector<double>> NucleusImageLoaderModule::getSize(
    facebook::jsi::Runtime &rt,
    const std::string &uri) {
  auto promise = facebook::react::AsyncPromise<std::vector<double>>(rt, jsInvoker_);
  const auto loader = loader_->get();
  if (!loader) {
    promise.reject(kNoLoader);
    return promise;
  }
  loader.getSize(
      uri,
      {},
      ImageSizeCompletion(
          [promise](double width, double height) mutable {
            promise.resolve({width, height});
          },
          [promise](const std::string &message) mutable { promise.reject(message); }));
  return promise;
}

facebook::react::AsyncPromise<std::map<std::string, double>>
NucleusImageLoaderModule::getSizeWithHeaders(
    facebook::jsi::Runtime &rt,
    const std::string &uri,
    facebook::jsi::Object headers) {
  auto promise = facebook::react::AsyncPromise<std::map<std::string, double>>(rt, jsInvoker_);
  const auto loader = loader_->get();
  if (!loader) {
    promise.reject(kNoLoader);
    return promise;
  }
  ImageLoader::Headers requestHeaders;
  const auto names = headers.getPropertyNames(rt);
  for (std::size_t index = 0; index < names.size(rt); ++index) {
    const auto name = names.getValueAtIndex(rt, index).asString(rt).utf8(rt);
    const auto value = headers.getProperty(rt, name.c_str());
    if (value.isString()) {
      requestHeaders.push_back({.name = name, .value = value.getString(rt).utf8(rt)});
    }
  }
  loader.getSize(
      uri,
      requestHeaders,
      ImageSizeCompletion(
          [promise](double width, double height) mutable {
            promise.resolve({{"width", width}, {"height", height}});
          },
          [promise](const std::string &message) mutable { promise.reject(message); }));
  return promise;
}

facebook::react::AsyncPromise<bool> NucleusImageLoaderModule::prefetchImage(
    facebook::jsi::Runtime &rt,
    const std::string &uri) {
  auto promise = facebook::react::AsyncPromise<bool>(rt, jsInvoker_);
  const auto loader = loader_->get();
  if (!loader) {
    promise.reject(kNoLoader);
    return promise;
  }
  loader.prefetch(
      uri,
      ImagePrefetchCompletion(
          [promise]() mutable { promise.resolve(true); },
          [promise](const std::string &message) mutable { promise.reject(message); }));
  return promise;
}

facebook::react::AsyncPromise<bool> NucleusImageLoaderModule::prefetchImageWithMetadata(
    facebook::jsi::Runtime &rt,
    const std::string &uri,
    const std::string & /*queryRootName*/,
    double /*rootTag*/) {
  return prefetchImage(rt, uri);
}

facebook::react::AsyncPromise<std::map<std::string, std::string>>
NucleusImageLoaderModule::queryCache(
    facebook::jsi::Runtime &rt,
    const std::vector<std::string> &uris) {
  auto promise =
      facebook::react::AsyncPromise<std::map<std::string, std::string>>(rt, jsInvoker_);
  const auto loader = loader_->get();
  if (!loader) {
    promise.resolve({});
    return promise;
  }
  loader.queryCache(
      uris,
      ImageCacheQueryCompletion(
          [promise, uris](const std::vector<std::uint8_t> &cached) mutable {
            std::map<std::string, std::string> result;
            for (std::size_t index = 0; index < uris.size() && index < cached.size(); ++index) {
              if (cached[index] != 0) result.emplace(uris[index], "memory");
            }
            promise.resolve(std::move(result));
          }));
  return promise;
}

} // namespace nucleus::react
