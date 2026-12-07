#include <NucleusReactRuntime/ImageLoader.hpp>

#include <utility>

namespace nucleus::react {

ImageSizeCompletion::ImageSizeCompletion(Resolve resolve, Reject reject) noexcept
    : resolve_(std::move(resolve)), reject_(std::move(reject)) {}

void ImageSizeCompletion::resolve(double width, double height) const noexcept {
  if (resolve_) resolve_(width, height);
}

void ImageSizeCompletion::reject(const std::string &message) const noexcept {
  if (reject_) reject_(message);
}

ImagePrefetchCompletion::ImagePrefetchCompletion(Resolve resolve, Reject reject) noexcept
    : resolve_(std::move(resolve)), reject_(std::move(reject)) {}

void ImagePrefetchCompletion::resolve() const noexcept {
  if (resolve_) resolve_();
}

void ImagePrefetchCompletion::reject(const std::string &message) const noexcept {
  if (reject_) reject_(message);
}

ImageCacheQueryCompletion::ImageCacheQueryCompletion(Resolve resolve) noexcept
    : resolve_(std::move(resolve)) {}

void ImageCacheQueryCompletion::resolve(const std::vector<std::uint8_t> &cached) const noexcept {
  if (resolve_) resolve_(cached);
}

ImageLoader::ImageLoader(GetSize getSize, Prefetch prefetch, QueryCache queryCache) noexcept
    : getSize_(std::move(getSize)),
      prefetch_(std::move(prefetch)),
      queryCache_(std::move(queryCache)) {}

void ImageLoader::getSize(
    const std::string &uri,
    const Headers &headers,
    ImageSizeCompletion completion) const {
  getSize_(uri, headers, std::move(completion));
}

void ImageLoader::prefetch(const std::string &uri, ImagePrefetchCompletion completion) const {
  prefetch_(uri, std::move(completion));
}

void ImageLoader::queryCache(
    const std::vector<std::string> &uris,
    ImageCacheQueryCompletion completion) const {
  queryCache_(uris, std::move(completion));
}

void ImageLoaderSlot::set(ImageLoader loader) {
  std::lock_guard<std::mutex> lock(mutex_);
  loader_ = std::move(loader);
}

ImageLoader ImageLoaderSlot::get() const {
  std::lock_guard<std::mutex> lock(mutex_);
  return loader_;
}

} // namespace nucleus::react
