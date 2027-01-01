#include <TextRenderingTestSupport/TextLayoutBorrowBarrier.hpp>

#include <condition_variable>
#include <mutex>
#include <thread>

namespace {

using TextLayoutBorrowBody =
    void (*)(uintptr_t picture, uintptr_t glyphs, uintptr_t paint, float width, void *bodyContext);

extern "C" bool bitmeadow_skia_borrow_text_layout(
    uint64_t handle,
    void *bodyContext,
    TextLayoutBorrowBody body);
extern "C" uint8_t
bitmeadow_skia_install_text_layout_borrow_status(
    bool (*)(
        uint64_t handle,
        void *bodyContext,
        TextLayoutBorrowBody body));

bool conflictingBorrowProvider(
    uint64_t,
    void *,
    TextLayoutBorrowBody) {
  return false;
}

} // namespace

namespace bitmeadow::text::testing {

struct TextLayoutBorrowBarrier::Impl final {
  std::mutex mutex;
  std::condition_variable condition;
  std::thread thread;
  bool entered{false};
  bool mayReturn{false};
  bool succeeded{false};
  bool completed{false};
  bool finished{false};
};

namespace {

void blockingBorrowBody(
    uintptr_t picture, uintptr_t glyphs, uintptr_t, float,
    void *rawImpl) {
  auto *impl =
      static_cast<TextLayoutBorrowBarrier::Impl *>(rawImpl);
  if ((!picture && !glyphs) || impl == nullptr) {
    return;
  }
  std::unique_lock lock(impl->mutex);
  impl->entered = true;
  impl->condition.notify_all();
  impl->condition.wait(
      lock,
      [&] { return impl->mayReturn; });
  impl->completed = true;
}

void markBorrowBody(
    uintptr_t picture, uintptr_t glyphs, uintptr_t, float,
    void *rawInvoked) {
  if ((picture || glyphs) && rawInvoked != nullptr) {
    *static_cast<bool *>(rawInvoked) = true;
  }
}

} // namespace

TextLayoutBorrowBarrier::TextLayoutBorrowBarrier(
    uint64_t handle)
    : impl_(std::make_shared<Impl>()) {
  const std::shared_ptr<Impl> impl = impl_;
  impl_->thread = std::thread([impl, handle] {
    const bool succeeded =
        bitmeadow_skia_borrow_text_layout(
            handle,
            impl.get(),
            &blockingBorrowBody);
    std::lock_guard lock(impl->mutex);
    impl->succeeded = succeeded;
    impl->finished = true;
    impl->condition.notify_all();
  });
}

TextLayoutBorrowBarrier::~TextLayoutBorrowBarrier() {
  allowBodyToReturn();
  if (impl_ && impl_->thread.joinable()) {
    impl_->thread.join();
  }
}

bool TextLayoutBorrowBarrier::waitUntilBodyEntered() const {
  if (!impl_) {
    return false;
  }
  std::unique_lock lock(impl_->mutex);
  impl_->condition.wait(
      lock,
      [&] {
        return impl_->entered
            || impl_->finished;
      });
  return impl_->entered;
}

void TextLayoutBorrowBarrier::allowBodyToReturn() const {
  if (!impl_) {
    return;
  }
  {
    std::lock_guard lock(impl_->mutex);
    impl_->mayReturn = true;
  }
  impl_->condition.notify_all();
}

bool TextLayoutBorrowBarrier::waitUntilBodyCompleted() const {
  if (!impl_) {
    return false;
  }
  // The body completes before the borrow returns its result, so waiting for
  // the borrow to finish is what makes borrowSucceeded() meaningful.
  std::unique_lock lock(impl_->mutex);
  impl_->condition.wait(
      lock,
      [&] { return impl_->finished; });
  return impl_->completed;
}

bool TextLayoutBorrowBarrier::borrowSucceeded() const {
  if (!impl_) {
    return false;
  }
  std::lock_guard lock(impl_->mutex);
  return impl_->succeeded;
}

bool TextLayoutBorrowBarrier::bodyCompleted() const {
  if (!impl_) {
    return false;
  }
  std::lock_guard lock(impl_->mutex);
  return impl_->completed;
}

bool borrowInvokesBody(uint64_t handle) {
  bool invoked = false;
  const bool borrowed = bitmeadow_skia_borrow_text_layout(
      handle,
      &invoked,
      &markBorrowBody);
  return borrowed && invoked;
}

bool missingProviderIsRejected() {
  constexpr uint8_t missingProvider = 3;
  return bitmeadow_skia_install_text_layout_borrow_status(
      nullptr) == missingProvider;
}

bool conflictingProviderIsRejected() {
  constexpr uint8_t conflictingProvider = 2;
  return bitmeadow_skia_install_text_layout_borrow_status(
      &conflictingBorrowProvider) == conflictingProvider;
}

} // namespace bitmeadow::text::testing
