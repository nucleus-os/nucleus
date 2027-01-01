#include <TextRenderingBridge/TextRenderingBridge.hpp>

namespace {

using TextLayoutBorrowBody =
    void (*)(uintptr_t picture, uintptr_t glyphs, uintptr_t paint, float width, void *bodyContext);
using TextLayoutBorrow =
    bool (*)(
        uint64_t handle,
        void *bodyContext,
        TextLayoutBorrowBody body);

extern "C" bool bitmeadow_text_borrow_paragraph(
    uint64_t handle,
    void *bodyContext,
    TextLayoutBorrowBody body) noexcept;
extern "C" bool bitmeadow_skia_install_text_layout_borrow(
    TextLayoutBorrow borrow) noexcept;

} // namespace

namespace bitmeadow::text {

TextRenderingBridgeInstallStatus installTextRenderingBridge() noexcept {
  try {
    return bitmeadow_skia_install_text_layout_borrow(
        &bitmeadow_text_borrow_paragraph)
        ? TextRenderingBridgeInstallStatus::ready
        : TextRenderingBridgeInstallStatus::conflictingProvider;
  } catch (...) {
    return TextRenderingBridgeInstallStatus::conflictingProvider;
  }
}

} // namespace bitmeadow::text
