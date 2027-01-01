#pragma once

#include <cstdint>
#include <cstddef>
#include <optional>
#include <span>
#include <string>
#include <swift/bridging>
#include <vector>

class SkCanvas;

namespace nucleus::text {

enum : uint32_t {
  FontWidthCompressed = 0,
  FontWidthCondensed = 1,
  FontWidthStandard = 2,
  FontWidthExpanded = 3,
};

enum : uint32_t {
  FontSlantUpright = 0,
  FontSlantItalic = 1,
  FontSlantOblique = 2,
};

enum : uint32_t {
  TextAffinityUpstream = 0,
  TextAffinityDownstream = 1,
};

enum : uint32_t {
  TextDirectionLtr = 0,
  TextDirectionRtl = 1,
};

enum class TextAlignment : uint8_t {
  Leading,
  Center,
  Trailing,
};

enum class TextLineBreakMode : uint8_t {
  Clipping,
  TruncatingTail,
  WordWrapping,
};

enum class EllipsisMode : uint8_t { None, Start, Middle, End };
enum class ParagraphDirection : uint8_t { Automatic, Ltr, Rtl };

struct SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED TextStyle final {
  std::string fontFamily;
  std::string locale;
  float pointSize{14.0f};
  float lineHeight{0.0f};
  float baselineShift{0.0f};
  /// Extra advance after every character, in points.
  float letterSpacing{0.0f};
  int fontWeight{400};
  uint32_t fontWidth{FontWidthStandard};
  bool italic{false};
  bool underline{false};
  bool strikeThrough{false};
  /// Applies the OpenType `tnum` feature: every digit takes one advance.
  bool tabularDigits{false};
  float red{1.0f};
  float green{1.0f};
  float blue{1.0f};
  float alpha{1.0f};
  /// Fills behind the run's glyphs when its alpha is above zero.
  float backgroundRed{0.0f};
  float backgroundGreen{0.0f};
  float backgroundBlue{0.0f};
  float backgroundAlpha{0.0f};
  /// Colors the underline and strikethrough; the text color when false.
  bool hasDecorationColor{false};
  float decorationRed{0.0f};
  float decorationGreen{0.0f};
  float decorationBlue{0.0f};
  float decorationAlpha{0.0f};
};

struct SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED TextRun final {
  std::string text;
  TextStyle style;
};

struct SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED ParagraphStyle final {
  float width{0.0f};
  uint32_t maximumNumberOfLines{0};
  TextAlignment alignment{TextAlignment::Leading};
  bool ellipsizeTail{false};
  EllipsisMode ellipsisMode{EllipsisMode::None};
  ParagraphDirection direction{ParagraphDirection::Automatic};
};

struct SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED ParagraphMetrics final {
  float width{0.0f};
  float height{0.0f};
  float minIntrinsicWidth{0.0f};
  float maxIntrinsicWidth{0.0f};
  float inkRight{0.0f};
  float inkBottom{0.0f};
  float alphabeticBaseline{0.0f};
  float ideographicBaseline{0.0f};
  uint32_t lineCount{0};
  bool didExceedMaximumLines{false};
  /// The paragraph's resolved base direction. Only creation reports it.
  bool rightToLeft{false};
};

struct SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED TextLineMetrics final {
  float x{0.0f};
  float y{0.0f};
  float width{0.0f};
  float height{0.0f};
  float baseline{0.0f};
  float ascent{0.0f};
  float descent{0.0f};
  float unscaledAscent{0.0f};
  uint32_t startIndex{0};
  uint32_t endIndex{0};
  uint32_t endExcludingWhitespace{0};
  uint32_t endIncludingNewline{0};
  uint32_t lineNumber{0};
  bool hardBreak{false};
  bool isLastVisibleLine{false};
};

struct SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED TextPosition final {
  uint32_t utf16Offset{0};
  uint32_t affinity{TextAffinityDownstream};
};

struct SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED TextCaret final {
  float x{0.0f};
  float y{0.0f};
  float height{0.0f};
  uint32_t direction{TextDirectionLtr};
  uint32_t affinity{TextAffinityDownstream};
};

struct SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED TextRect final {
  float x{0.0f};
  float y{0.0f};
  float width{0.0f};
  float height{0.0f};
  uint32_t direction{TextDirectionLtr};
};

struct SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED FontMetrics final {
  float ascender{0.0f};
  float descender{0.0f};
  float leading{0.0f};
  float capHeight{0.0f};
  float xHeight{0.0f};
};

struct SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED ResolvedFontDescriptor final {
  char familyName[128]{};
  uint32_t familyNameLength{0};
  char postScriptName[128]{};
  uint32_t postScriptNameLength{0};
  float pointSize{0.0f};
  /// The CSS weight, 1 to 1000; 400 is regular.
  uint32_t weight{400};
  uint32_t width{FontWidthStandard};
  uint32_t slant{FontSlantUpright};
};

// The handle and the metrics of the layout pass that produced it, returned
// together so a caller cannot observe one without the other.
struct SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED CreatedLayout final {
  uint64_t handle{0};
  ParagraphMetrics metrics;
  /// Container widths already known to give these lines, from `widthsFrom`
  /// up to but not `widthsBelow`, which is infinite where no wider
  /// container changes them. Both are zero unless the layout was asked to
  /// span its widths.
  float widthsFrom{0.0f};
  float widthsBelow{0.0f};
  /// Whether `TextLayoutService::holdsWidth` can tell for any other width.
  bool asksWidths{false};
};

/// What a layout made to span its widths knows of them.
struct WidthSpan final {
  /// The width the text is laid out for: one that depends on its lines
  /// alone, so that every container that gives them gets an equal layout.
  float made{0.0f};
  /// Whole container widths known to give the lines, from `from` up to but
  /// not `below`.
  float from{0.0f};
  float below{0.0f};
  /// Whether breaking the text again can tell for a width outside them.
  bool asks{false};
};

/// An owning batch of styled UTF-8 runs. Swift constructs this value before
/// entering the layout service, so no pointer into Swift storage can escape or
/// become invalid while C++ copies nested string views. Weights are CSS
/// weights, 1 to 1000.
class SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED TextRunList final {
 public:
  TextRunList() noexcept;
  TextRunList(const TextRunList &) = delete;
  TextRunList &operator=(const TextRunList &) = delete;
  TextRunList(TextRunList &&) noexcept = default;
  TextRunList &operator=(TextRunList &&) noexcept = default;
  ~TextRunList() noexcept = default;

  bool append(
      std::span<const uint8_t> text [[clang::noescape]],
      std::span<const uint8_t> fontFamily [[clang::noescape]],
      std::span<const uint8_t> locale [[clang::noescape]],
      float pointSize,
      float lineHeight,
      float baselineShift,
      float letterSpacing,
      uint32_t weight,
      uint32_t width,
      uint32_t slant,
      bool underline,
      bool strikeThrough,
      bool tabularDigits,
      float red,
      float green,
      float blue,
      float alpha,
      float backgroundRed,
      float backgroundGreen,
      float backgroundBlue,
      float backgroundAlpha,
      bool hasDecorationColor,
      float decorationRed,
      float decorationGreen,
      float decorationBlue,
      float decorationAlpha) noexcept;

 private:
  friend class TextLayoutService;
  std::vector<TextRun> runs_;
};

class SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED TextLayoutService final {
 public:
  bool resolveFont(
      std::span<const uint8_t> familyName [[clang::noescape]],
      float pointSize,
      uint32_t weight,
      uint32_t width,
      uint32_t slant,
      ResolvedFontDescriptor &outDescriptor) const noexcept;

  bool queryFontMetrics(
      std::span<const uint8_t> familyName [[clang::noescape]],
      float pointSize,
      uint32_t weight,
      uint32_t width,
      uint32_t slant,
      FontMetrics &outMetrics) const noexcept;

  /// Lays the runs out for `style.width`. When `spansWidths` and that
  /// width holds a whole point, lays them out instead for a whole width
  /// that gives the same lines and depends on those lines alone, usually
  /// the longest line's. Every container that breaks and cuts the text
  /// alike then gets an equal layout. A paragraph lays out within the
  /// whole points of its width, so a width and its whole part always give
  /// the same lines.
  std::optional<CreatedLayout> createRuns(
      const TextRunList &runs,
      const ParagraphStyle &style,
      bool spansWidths) const noexcept;

  /// Rebreak unchanged runs on the UI thread. The caller excludes
  /// custom ellipses, which change the runs themselves.
  std::optional<CreatedLayout> reflow(uint64_t handle, float width) const noexcept;

  /// Whether a container `width` wide breaks and cuts the text of a layout
  /// that `asksWidths` as the layout does, and would be given an equal
  /// layout. Breaks the shaped text again for that width and shapes
  /// nothing. Call it where the layout's other queries are made: it
  /// leaves the retained paragraph laid out for `width`, and the next
  /// query lays it out again as made.
  bool holdsWidth(uint64_t handle, float width) const noexcept;

  bool measureRuns(
      const TextRunList &runs,
      const ParagraphStyle &style,
      std::span<TextLineMetrics> outLines [[clang::noescape]],
      ParagraphMetrics &outMetrics) const noexcept;

  void retain(uint64_t handle) const noexcept;
  void release(uint64_t handle) const noexcept;

  bool metrics(
      uint64_t handle,
      std::span<TextLineMetrics> outLines [[clang::noescape]],
      ParagraphMetrics &outMetrics) const noexcept;

  std::optional<TextPosition> glyphPositionAt(uint64_t handle, float x, float y)
      const noexcept;

  std::optional<TextCaret> caretForOffset(
      uint64_t handle,
      uint32_t utf16Offset,
      uint32_t affinity) const noexcept;

  bool rectsForRange(
      uint64_t handle,
      uint32_t startUtf16Offset,
      uint32_t endUtf16Offset,
      std::span<TextRect> outRects [[clang::noescape]],
      uint32_t &outRectCount) const noexcept;

  bool graphemeBreaks(
      std::span<const uint8_t> text [[clang::noescape]],
      std::span<uint32_t> outUtf8Offsets [[clang::noescape]],
      uint32_t &outCount) const noexcept;
  void invalidateFontCollection() const noexcept;

  bool paint(uint64_t handle, SkCanvas *canvas, float x, float y) const noexcept;
};

ParagraphMetrics measureParagraph(
    const std::vector<TextRun> &runs,
    const ParagraphStyle &style) noexcept;

/// `outSpan`, when given, asks for the layout that spans its widths.
uint64_t registerParagraph(
    const std::vector<TextRun> &runs,
    const ParagraphStyle &style,
    ParagraphMetrics *outMetrics,
    WidthSpan *outSpan = nullptr) noexcept;

} // namespace nucleus::text
