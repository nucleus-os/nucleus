#pragma once

#include <cstddef>
#include <cstdint>
#include <memory>
#include <span>
#include <vector>

namespace skia::textlayout {
class FontCollection;
class Paragraph;
}

class SkUnicode;
template <typename T>
class sk_sp;

namespace bitmeadow::text {

using ParagraphPtr = std::shared_ptr<::skia::textlayout::Paragraph>;
using ParagraphBorrowBody = void (*)(uintptr_t picture, uintptr_t glyphs, uintptr_t paint, float width, void *bodyContext);

/// What a width decides about a paragraph: where each line ends, how long
/// its text and ellipsis are, and whether text is left over.
struct LineBreaks final {
    struct Line final {
        size_t start;
        size_t endExcludingWhitespaces;
        size_t end;
        size_t endIncludingNewline;
        double width;
        double ascent;
        double descent;
        double baseline;
        bool operator==(const Line&) const = default;
    };
    std::vector<Line> lines;
    bool exceeded{false};
    /// A line's metrics leave its ellipsis out. An ellipsis that a wider
    /// container admits after the same text makes its line the longest,
    /// and on an empty line changes the line's height.
    float longest{0.0f};
    float height{0.0f};
    bool matches(::skia::textlayout::Paragraph* paragraph) const;
};

/// The breaks of a paragraph as it is laid out now.
LineBreaks lineBreaks(::skia::textlayout::Paragraph *paragraph);

struct ParagraphMetrics;
/// Publish the immutable ink and return its actual bounds and identity.
uint64_t registerParagraph(ParagraphPtr paragraph, ParagraphMetrics& metrics) noexcept;
void releaseParagraph(uint64_t handle) noexcept;
/// The paragraph, laid out for the width it was registered with. Layouts
/// sharing a shaped paragraph are queried on the UI thread. Any thread
/// borrows immutable ink. Only reflow can skip restoring the width.
ParagraphPtr lookupParagraph(uint64_t handle, bool restore = true) noexcept;
/// Whether `width` breaks the paragraph as the width it was registered
/// with does. This breaks the shaped text again for `width` and leaves it
/// so: the next `lookupParagraph` lays it out as registered, and a run of
/// questions breaks the text once each.
bool paragraphBreaksAlike(uint64_t handle, float width) noexcept;
bool borrowParagraph(
    uint64_t handle,
    void *bodyContext,
    ParagraphBorrowBody body) noexcept;
/// The UI families text without an explicit family resolves through, most
/// preferred first. Apple targets name the system font; every other target
/// lists the sans families a desktop or device image is expected to carry.
std::span<const char *const> defaultFontFamilies() noexcept;
sk_sp<::skia::textlayout::FontCollection> sharedFontCollection() noexcept;
sk_sp<SkUnicode> sharedUnicode() noexcept;
void invalidateSharedFonts() noexcept;

} // namespace bitmeadow::text
