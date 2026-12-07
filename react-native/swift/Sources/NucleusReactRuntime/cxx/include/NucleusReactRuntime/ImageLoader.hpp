#pragma once

#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <swift/bridging>
#include <vector>

namespace nucleus::react {

// One header an image request sends.
struct ImageHeader {
  std::string name;
  std::string value;
};

// Answers one image size request, once, from any thread.
class SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED ImageSizeCompletion final {
 public:
  using Resolve = std::function<void(double width, double height)>;
  using Reject = std::function<void(const std::string &message)>;

  ImageSizeCompletion(Resolve resolve, Reject reject) noexcept;

  void resolve(double width, double height) const noexcept;
  void reject(const std::string &message) const noexcept;

 private:
  Resolve resolve_;
  Reject reject_;
};

// Answers one prefetch, once, from any thread.
class SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED ImagePrefetchCompletion final {
 public:
  using Resolve = std::function<void()>;
  using Reject = std::function<void(const std::string &message)>;

  ImagePrefetchCompletion(Resolve resolve, Reject reject) noexcept;

  void resolve() const noexcept;
  void reject(const std::string &message) const noexcept;

 private:
  Resolve resolve_;
  Reject reject_;
};

// Answers one cache query, once, from any thread, with one flag per URI in
// the order asked: nonzero when the image is held in memory.
class SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED ImageCacheQueryCompletion final {
 public:
  using CachedFlags = std::vector<std::uint8_t>;
  using Resolve = std::function<void(const CachedFlags &cached)>;

  explicit ImageCacheQueryCompletion(Resolve resolve) noexcept;

  void resolve(const CachedFlags &cached) const noexcept;

 private:
  Resolve resolve_;
};

// The embedding host's image pipeline, which React Native's `ImageLoader`
// module reaches. Each call is made within an owner call; the host answers
// through the completion, from any thread.
class SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED ImageLoader final {
 public:
  using Headers = std::vector<ImageHeader>;
  using GetSize = std::function<void(
      const std::string &uri,
      const Headers &headers,
      ImageSizeCompletion completion)>;
  using Prefetch =
      std::function<void(const std::string &uri, ImagePrefetchCompletion completion)>;
  using QueryCache = std::function<void(
      const std::vector<std::string> &uris,
      ImageCacheQueryCompletion completion)>;

  ImageLoader() noexcept = default;
  ImageLoader(GetSize getSize, Prefetch prefetch, QueryCache queryCache) noexcept;

  explicit operator bool() const noexcept {
    return static_cast<bool>(getSize_);
  }

  void getSize(const std::string &uri, const Headers &headers, ImageSizeCompletion completion)
      const;
  void prefetch(const std::string &uri, ImagePrefetchCompletion completion) const;
  void queryCache(const std::vector<std::string> &uris, ImageCacheQueryCompletion completion)
      const;

 private:
  GetSize getSize_;
  Prefetch prefetch_;
  QueryCache queryCache_;
};

// The loader a runtime's `ImageLoader` modules share, so one installed after a
// module was created is the one it calls.
class ImageLoaderSlot final {
 public:
  void set(ImageLoader loader);
  ImageLoader get() const;

 private:
  mutable std::mutex mutex_;
  ImageLoader loader_;
};

} // namespace nucleus::react
