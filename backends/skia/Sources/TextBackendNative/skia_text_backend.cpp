// Skia-backed text/font backend for Nucleus.
//
// This file builds SkParagraphs for the transitional C text ABI. Retained
// paragraph handles are owned by the shared substrate text registry.

#include <nucleus/text/TextRegistry.hpp>
#include <nucleus/text/TextLayoutBuilder.hpp>

#include "include/core/SkColor.h"
#include "include/core/SkCanvas.h"
#include "include/core/SkPicture.h"
#include "include/core/SkFont.h"
#include "include/core/SkFontTypes.h"
#include "include/core/SkString.h"
#include "include/core/SkTypeface.h"
#include "modules/skparagraph/include/FontCollection.h"
#include "modules/skparagraph/include/Paragraph.h"
#include "modules/skparagraph/include/ParagraphBuilder.h"
#include "modules/skparagraph/include/ParagraphStyle.h"
#include "modules/skparagraph/include/TextStyle.h"
// Skia's own ICU, which the prebuilt links without renamed symbols. The
// build puts its headers ahead of any ICU the platform installs.
#define U_DISABLE_RENAMING 1
#include "unicode/uchar.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <limits>
#include <memory>
#include <new>
#include <string>
#include <utility>
#include <vector>

namespace {

template <typename Result, typename Body>
Result interopOr(Result fallback, Body &&body) noexcept
{
    try {
        return body();
    } catch (...) {
        return std::move(fallback);
    }
}

template <typename Body>
void interopVoid(Body &&body) noexcept
{
    try {
        body();
    } catch (...) {
    }
}

static sk_sp<SkUnicode> getTextUnicode() {
    return nucleus::text::sharedUnicode();
}

static int skiaFontWeight(uint32_t weight) {
    return static_cast<int>(std::clamp<uint32_t>(weight, 1U, 1000U));
}

static int skiaFontWidth(uint32_t width) {
    switch (width) {
        case nucleus::text::FontWidthCompressed: return SkFontStyle::kExtraCondensed_Width;
        case nucleus::text::FontWidthCondensed: return SkFontStyle::kCondensed_Width;
        case nucleus::text::FontWidthExpanded: return SkFontStyle::kExpanded_Width;
        case nucleus::text::FontWidthStandard:
        default: return SkFontStyle::kNormal_Width;
    }
}

static SkFontStyle::Slant skiaFontSlant(uint32_t slant) {
    switch (slant) {
        case nucleus::text::FontSlantItalic: return SkFontStyle::kItalic_Slant;
        case nucleus::text::FontSlantOblique: return SkFontStyle::kOblique_Slant;
        case nucleus::text::FontSlantUpright:
        default: return SkFontStyle::kUpright_Slant;
    }
}

static uint32_t nucleusFontWeight(const SkFontStyle& style) {
    return static_cast<uint32_t>(std::clamp(style.weight(), 1, 1000));
}

static uint32_t nucleusFontWidth(const SkFontStyle& style) {
    const int width = style.width();
    if (width <= SkFontStyle::kExtraCondensed_Width) return nucleus::text::FontWidthCompressed;
    if (width < SkFontStyle::kNormal_Width) return nucleus::text::FontWidthCondensed;
    if (width > SkFontStyle::kNormal_Width) return nucleus::text::FontWidthExpanded;
    return nucleus::text::FontWidthStandard;
}

static uint32_t nucleusFontSlant(const SkFontStyle& style) {
    switch (style.slant()) {
        case SkFontStyle::kItalic_Slant: return nucleus::text::FontSlantItalic;
        case SkFontStyle::kOblique_Slant: return nucleus::text::FontSlantOblique;
        case SkFontStyle::kUpright_Slant:
        default: return nucleus::text::FontSlantUpright;
    }
}

static sk_sp<SkTypeface> matchTextTypeface(const std::string& family_name, uint32_t weight, uint32_t width, uint32_t slant) {
    const SkFontStyle style(skiaFontWeight(weight), skiaFontWidth(width), skiaFontSlant(slant));
    auto collection = nucleus::text::sharedFontCollection();
    if (!collection) return nullptr;
    std::vector<SkString> families;
    if (!family_name.empty()) families.emplace_back(family_name.c_str());
    auto faces = collection->findTypefaces(families, style);
    return faces.empty() ? nullptr : faces.front();
}

static uint32_t copyFontName(uint8_t* dst, const SkString& name) {
    if (!dst) {
        return 0;
    }
    const size_t len = std::min<size_t>(name.size(), 128);
    if (len > 0) {
        std::memcpy(dst, name.c_str(), len);
    }
    if (len < 128) {
        std::memset(dst + len, 0, 128 - len);
    }
    return static_cast<uint32_t>(len);
}

static skia::textlayout::TextAlign skiaTextAlign(nucleus::text::TextAlignment alignment) {
    switch (alignment) {
        case nucleus::text::TextAlignment::Center:
            return skia::textlayout::TextAlign::kCenter;
        case nucleus::text::TextAlignment::Trailing:
            return skia::textlayout::TextAlign::kEnd;
        case nucleus::text::TextAlignment::Leading:
        default:
            return skia::textlayout::TextAlign::kStart;
    }
}

static SkColor skiaColor(float red, float green, float blue, float alpha) {
    return SkColorSetARGB(
        static_cast<U8CPU>(std::clamp(alpha, 0.0f, 1.0f) * 255.0f + 0.5f),
        static_cast<U8CPU>(std::clamp(red, 0.0f, 1.0f) * 255.0f + 0.5f),
        static_cast<U8CPU>(std::clamp(green, 0.0f, 1.0f) * 255.0f + 0.5f),
        static_cast<U8CPU>(std::clamp(blue, 0.0f, 1.0f) * 255.0f + 0.5f));
}

static SkColor skiaColor(const nucleus::text::TextStyle& text_style) {
    return skiaColor(text_style.red, text_style.green, text_style.blue, text_style.alpha);
}

static skia::textlayout::TextStyle skiaTextStyle(const nucleus::text::TextStyle& text_style)
{
    using namespace skia::textlayout;

    TextStyle style;
    const float point_size = text_style.pointSize > 1.0f ? text_style.pointSize : 1.0f;
    style.setFontSize(point_size);
    style.setBaselineShift(text_style.baselineShift);
    if (text_style.lineHeight > point_size) {
        style.setHeight(text_style.lineHeight / point_size);
        style.setHeightOverride(true);
        style.setHalfLeading(true);
    }
    style.setFontStyle(SkFontStyle(
        text_style.fontWeight > 0 ? text_style.fontWeight : SkFontStyle::kNormal_Weight,
        skiaFontWidth(text_style.fontWidth),
        text_style.italic ? SkFontStyle::kItalic_Slant : SkFontStyle::kUpright_Slant));
    style.setColor(skiaColor(text_style));
    if (text_style.letterSpacing != 0.0f && std::isfinite(text_style.letterSpacing)) {
        style.setLetterSpacing(text_style.letterSpacing);
    }
    if (text_style.backgroundAlpha > 0.0f) {
        SkPaint background;
        background.setColor(skiaColor(
            text_style.backgroundRed,
            text_style.backgroundGreen,
            text_style.backgroundBlue,
            text_style.backgroundAlpha));
        style.setBackgroundPaint(background);
    }
    int decoration = TextDecoration::kNoDecoration;
    if (text_style.underline) decoration |= TextDecoration::kUnderline;
    if (text_style.strikeThrough) decoration |= TextDecoration::kLineThrough;
    style.setDecoration(static_cast<TextDecoration>(decoration));
    style.setDecorationColor(
        text_style.hasDecorationColor
            ? skiaColor(
                  text_style.decorationRed,
                  text_style.decorationGreen,
                  text_style.decorationBlue,
                  text_style.decorationAlpha)
            : skiaColor(text_style));
    if (text_style.tabularDigits) {
        style.addFontFeature(SkString("tnum"), 1);
    }
    // Match macOS: leave outlines untouched. The surface props supply the
    // grayscale geometry and gamma; hinting off keeps stem widths from
    // snapping to the pixel grid.
    style.setFontHinting(SkFontHinting::kNone);
    std::vector<SkString> families;
    if (!text_style.fontFamily.empty()) {
        families.emplace_back(text_style.fontFamily.c_str(), text_style.fontFamily.size());
    } else {
        for (const char* family : nucleus::text::defaultFontFamilies()) {
            families.emplace_back(family);
        }
    }
    style.setFontFamilies(std::move(families));
    if (!text_style.locale.empty()) {
        style.setLocale(SkString(
            text_style.locale.c_str(),
            text_style.locale.size()));
    }
    return style;
}

static skia::textlayout::ParagraphStyle skiaParagraphStyle(
    const nucleus::text::ParagraphStyle& paragraph_style,
    const skia::textlayout::TextStyle& default_text_style)
{
    using namespace skia::textlayout;

    ParagraphStyle paragraph;
    paragraph.turnHintingOff();
    paragraph.setTextDirection(paragraph_style.direction == nucleus::text::ParagraphDirection::Rtl
        ? TextDirection::kRtl : TextDirection::kLtr);
    paragraph.setTextAlign(skiaTextAlign(paragraph_style.alignment));
    if (paragraph_style.maximumNumberOfLines > 0) {
        paragraph.setMaxLines(paragraph_style.maximumNumberOfLines);
    }
    if (paragraph_style.ellipsizeTail || paragraph_style.ellipsisMode == nucleus::text::EllipsisMode::End) {
        paragraph.setEllipsis(u"\u2026");
    }
    paragraph.setTextStyle(default_text_style);
    return paragraph;
}

static bool firstStrongIsRtl(const std::vector<nucleus::text::TextRun>& runs) {
    for (const auto& run : runs) {
        const char* cursor = run.text.data();
        const char* end = cursor + run.text.size();
        while (cursor < end) {
            const unsigned char lead = static_cast<unsigned char>(*cursor++);
            uint32_t cp = lead;
            int continuation = 0;
            if ((lead & 0xe0U) == 0xc0U) { cp = lead & 0x1fU; continuation = 1; }
            else if ((lead & 0xf0U) == 0xe0U) { cp = lead & 0x0fU; continuation = 2; }
            else if ((lead & 0xf8U) == 0xf0U) { cp = lead & 0x07U; continuation = 3; }
            for (int i = 0; i < continuation && cursor < end; ++i)
                cp = (cp << 6U) | (static_cast<unsigned char>(*cursor++) & 0x3fU);
            const UCharDirection direction = u_charDirection(static_cast<UChar32>(cp));
            if (direction == U_RIGHT_TO_LEFT || direction == U_RIGHT_TO_LEFT_ARABIC) return true;
            if (direction == U_LEFT_TO_RIGHT) return false;
        }
    }
    return false;
}

static void appendParagraphText(
    skia::textlayout::ParagraphBuilder* builder,
    const std::string& text,
    const skia::textlayout::TextStyle& style)
{
    builder->pushStyle(style);
    if (!text.empty()) {
        builder->addText(text.c_str(), text.size());
    }
    builder->pop();
}

static std::unique_ptr<skia::textlayout::Paragraph> buildParagraphRuns(
    const std::vector<nucleus::text::TextRun>& runs,
    const nucleus::text::ParagraphStyle& paragraph_style)
{
    using namespace skia::textlayout;

    nucleus::text::TextStyle fallback_style{};
    const nucleus::text::TextStyle& first_style = runs.empty() ? fallback_style : runs.front().style;
    TextStyle default_style = skiaTextStyle(first_style);
    ParagraphStyle paragraph = skiaParagraphStyle(paragraph_style, default_style);
    if (paragraph_style.direction == nucleus::text::ParagraphDirection::Automatic)
        paragraph.setTextDirection(firstStrongIsRtl(runs) ? TextDirection::kRtl : TextDirection::kLtr);
    auto builder = ParagraphBuilder::make(paragraph, nucleus::text::sharedFontCollection(), getTextUnicode());
    if (!builder) return nullptr;
    for (const auto& run : runs) {
        TextStyle style = skiaTextStyle(run.style);
        appendParagraphText(builder.get(), run.text, style);
    }
    return builder->Build();
}

static bool sameTextStyle(const nucleus::text::TextStyle& lhs, const nucleus::text::TextStyle& rhs) {
    return lhs.fontFamily == rhs.fontFamily && lhs.locale == rhs.locale
        && lhs.pointSize == rhs.pointSize && lhs.lineHeight == rhs.lineHeight
        && lhs.baselineShift == rhs.baselineShift
        && lhs.fontWeight == rhs.fontWeight && lhs.fontWidth == rhs.fontWidth
        && lhs.letterSpacing == rhs.letterSpacing
        && lhs.italic == rhs.italic && lhs.underline == rhs.underline
        && lhs.strikeThrough == rhs.strikeThrough
        && lhs.tabularDigits == rhs.tabularDigits && lhs.red == rhs.red
        && lhs.green == rhs.green && lhs.blue == rhs.blue && lhs.alpha == rhs.alpha;
}

static void appendTextRun(
    std::vector<nucleus::text::TextRun>* runs, nucleus::text::TextRun run)
{
    if (run.text.empty()) return;
    if (!runs->empty() && sameTextStyle(runs->back().style, run.style)) {
        runs->back().text += run.text;
    } else {
        runs->push_back(std::move(run));
    }
}

static std::vector<nucleus::text::TextRun> sliceTextRuns(
    const std::vector<nucleus::text::TextRun>& runs, size_t begin, size_t end)
{
    std::vector<nucleus::text::TextRun> result;
    size_t offset = 0;
    for (const auto& run : runs) {
        const size_t run_end = offset + run.text.size();
        const size_t slice_begin = std::max(begin, offset);
        const size_t slice_end = std::min(end, run_end);
        if (slice_begin < slice_end) {
            nucleus::text::TextRun slice = run;
            slice.text = run.text.substr(slice_begin - offset, slice_end - slice_begin);
            appendTextRun(&result, std::move(slice));
        }
        offset = run_end;
        if (offset >= end) break;
    }
    return result;
}

static std::vector<uint32_t> graphemeBreakOffsets(const std::string& text) {
    auto unicode = getTextUnicode();
    auto iterator = unicode ? unicode->makeBreakIterator(SkUnicode::BreakType::kGraphemes) : nullptr;
    if (!iterator || !iterator->setText(text.data(), static_cast<int>(text.size()))) return {};
    std::vector<uint32_t> offsets;
    for (auto position = iterator->first(); !iterator->isDone(); position = iterator->next()) {
        if (position >= 0) offsets.push_back(static_cast<uint32_t>(position));
    }
    if (offsets.empty() || offsets.front() != 0) offsets.insert(offsets.begin(), 0);
    if (offsets.back() != text.size()) offsets.push_back(static_cast<uint32_t>(text.size()));
    return offsets;
}

static std::vector<nucleus::text::TextRun> ellipsizedTextRuns(
    const std::vector<nucleus::text::TextRun>& runs,
    size_t text_size,
    const std::vector<uint32_t>& breaks,
    size_t keep,
    nucleus::text::EllipsisMode mode)
{
    if (mode == nucleus::text::EllipsisMode::Start) {
        auto result = sliceTextRuns(runs, breaks[breaks.size() - 1 - keep], text_size);
        nucleus::text::TextRun ellipsis = result.empty()
            ? (runs.empty() ? nucleus::text::TextRun{} : runs.back())
            : result.front();
        ellipsis.text = "\xE2\x80\xA6";
        result.insert(result.begin(), std::move(ellipsis));
        return result;
    }

    const size_t left = (keep + 1) / 2;
    const size_t right = keep / 2;
    auto result = sliceTextRuns(runs, 0, breaks[left]);
    auto suffix = sliceTextRuns(runs, breaks[breaks.size() - 1 - right], text_size);
    nucleus::text::TextRun ellipsis = !result.empty()
        ? result.back()
        : (!suffix.empty() ? suffix.front() : nucleus::text::TextRun{});
    ellipsis.text = "\xE2\x80\xA6";
    appendTextRun(&result, std::move(ellipsis));
    for (auto& run : suffix) appendTextRun(&result, std::move(run));
    return result;
}

/// The advance of the runs on one line, or infinite if they cannot be built.
static float singleLineAdvance(
    const std::vector<nucleus::text::TextRun>& runs,
    const nucleus::text::ParagraphStyle& paragraph_style)
{
    nucleus::text::ParagraphStyle probe_style = paragraph_style;
    probe_style.width = 0.0f;
    probe_style.maximumNumberOfLines = 0;
    probe_style.ellipsizeTail = false;
    probe_style.ellipsisMode = nucleus::text::EllipsisMode::None;
    auto paragraph = buildParagraphRuns(runs, probe_style);
    if (!paragraph) return std::numeric_limits<float>::infinity();
    paragraph->layout(std::numeric_limits<float>::max() / 4.0f);
    return paragraph->getMaxIntrinsicWidth();
}

/// Keep as many graphemes beside the ellipsis as fit the whole points of
/// the width, which are what the paragraph lays out within. `span` receives
/// the whole widths that keep the same graphemes: every candidate that was
/// tried fits or overflows each of them alike.
static std::vector<nucleus::text::TextRun> truncateTextRuns(
    const std::vector<nucleus::text::TextRun>& runs,
    const nucleus::text::ParagraphStyle& paragraph_style,
    nucleus::text::WidthSpan* span)
{
    const float limit = std::floor(paragraph_style.width);
    float widest_fit = 0.0f;
    float narrowest_overflow = std::numeric_limits<float>::infinity();
    const auto fits = [&](const std::vector<nucleus::text::TextRun>& candidate) {
        const float advance = singleLineAdvance(candidate, paragraph_style);
        if (advance <= limit) {
            widest_fit = std::max(widest_fit, advance);
            return true;
        }
        narrowest_overflow = std::min(narrowest_overflow, advance);
        return false;
    };
    const auto finish = [&](std::vector<nucleus::text::TextRun> result) {
        span->from = std::max(1.0f, std::ceil(widest_fit));
        span->below = std::ceil(narrowest_overflow);
        return result;
    };

    std::string text;
    for (const auto& run : runs) text += run.text;
    const auto breaks = graphemeBreakOffsets(text);
    if (text.empty() || breaks.size() <= 1 || fits(runs)) return finish(runs);

    size_t low = 0;
    size_t high = breaks.size() - 1;
    while (low < high) {
        const size_t keep = (low + high + 1) / 2;
        const auto candidate = ellipsizedTextRuns(
            runs, text.size(), breaks, keep, paragraph_style.ellipsisMode);
        if (fits(candidate)) low = keep;
        else high = keep - 1;
    }
    return finish(ellipsizedTextRuns(runs, text.size(), breaks, low, paragraph_style.ellipsisMode));
}

/// `span` is left empty unless the runs were cut here for the width.
static std::unique_ptr<skia::textlayout::Paragraph> makeParagraphRuns(
    const std::vector<nucleus::text::TextRun>& runs,
    const nucleus::text::ParagraphStyle& paragraph_style,
    nucleus::text::WidthSpan* span = nullptr)
{
    const bool custom_ellipsis = paragraph_style.ellipsisMode == nucleus::text::EllipsisMode::Start
        || paragraph_style.ellipsisMode == nucleus::text::EllipsisMode::Middle;
    if (!custom_ellipsis || paragraph_style.width <= 0.0f || paragraph_style.maximumNumberOfLines > 1) {
        return buildParagraphRuns(runs, paragraph_style);
    }
    nucleus::text::WidthSpan cut{};
    auto truncated = truncateTextRuns(runs, paragraph_style, &cut);
    if (span) *span = cut;
    nucleus::text::ParagraphStyle final_style = paragraph_style;
    final_style.ellipsizeTail = false;
    final_style.ellipsisMode = nucleus::text::EllipsisMode::None;
    return buildParagraphRuns(truncated, final_style);
}

using nucleus::text::LineBreaks;
using nucleus::text::lineBreaks;

/// A span of widths that break or cut text ends at a multiple of this
/// many points at the latest, whichever of its widths asks.
constexpr float kWidthBlock = 64.0f;

/// The width to lay a shaped paragraph out for in place of the whole
/// `width`, and what is known of the widths that break it alike. Breaking
/// the same shaped text again for another width shapes nothing.
///
/// The width made for depends on the lines alone, so that every container
/// that gives them gets an equal layout, whichever asks. Usually that is
/// the longest line's own width, and one more break confirms it. Any
/// other width is then asked as it comes, with `holdsWidth`: the widths
/// that give one set of lines are not always contiguous, since an ellipsis
/// or a space that does not break can fit a width and not the next one up.
///
/// Where the longest line's width breaks the text differently, or is wider
/// than `width`, try each neighbor of `width` in turn to the ends of its
/// block and stop at the first that differs. Every width in that span was
/// tried, and each of them finds the same span and its narrowest width.
/// Leaves the paragraph laid out for some width that was tried.
static nucleus::text::WidthSpan spannedWidths(skia::textlayout::Paragraph* paragraph, float width) {
    if (paragraph->getMaxWidth() != width) paragraph->layout(width);
    const LineBreaks made = lineBreaks(paragraph);
    const float tight = std::max(1.0f, std::ceil(made.longest));
    const auto same = [&](float candidate) {
        paragraph->layout(candidate);
        return lineBreaks(paragraph) == made;
    };

    // The narrowest of the widths that break alike one after another
    // down from `start`, no lower than `floor`.
    const auto down = [&](float start, float floor) {
        float from = start;
        while (from - 1.0f >= floor && same(from - 1.0f)) from -= 1.0f;
        return from;
    };

    const float block = std::floor(width / kWidthBlock) * kWidthBlock;
    float below = block + kWidthBlock;
    // A container that holds every line whole never meets a break. Its
    // lines stay as they are at every width that holds the longest, so
    // only the widths under that one need trying, to the start of its
    // block. A word no container breaks keeps its line below that too.
    constexpr float unbounded = 1 << 20;
    if (!made.exceeded && same(unbounded)) {
        const float open = down(
            tight, std::max(1.0f, std::floor(tight / kWidthBlock) * kWidthBlock));
        if (width >= open) {
            return {.made = open, .from = open, .below = std::numeric_limits<float>::infinity()};
        }
        below = std::min(below, open);
    } else if (tight == width || same(tight)) {
        if (tight <= width) {
            return {.made = tight, .from = width, .below = width + 1.0f, .asks = true};
        }
        // From the longest line's width up, that width is the one made for.
        below = std::min(below, tight);
    }
    nucleus::text::WidthSpan span{};
    span.from = down(width, std::max(1.0f, block));
    span.made = span.from;
    span.below = width + 1.0f;
    while (span.below < below && same(span.below)) span.below += 1.0f;
    return span;
}

static nucleus::text::ParagraphMetrics paragraphMetrics(
    skia::textlayout::Paragraph* paragraph,
    float layout_width)
{
    return {
        .width = layout_width,
        .height = paragraph->getHeight(),
        .minIntrinsicWidth = paragraph->getMinIntrinsicWidth(),
        .maxIntrinsicWidth = paragraph->getMaxIntrinsicWidth(),
        .alphabeticBaseline = paragraph->getAlphabeticBaseline(),
        .ideographicBaseline = paragraph->getIdeographicBaseline(),
        .lineCount = static_cast<uint32_t>(std::min<size_t>(paragraph->lineNumber(), std::numeric_limits<uint32_t>::max())),
        .didExceedMaximumLines = paragraph->didExceedMaxLines(),
    };
}

static void fillTextMetrics(
    skia::textlayout::Paragraph* paragraph,
    float layout_width,
    nucleus::text::TextLineMetrics* out_lines,
    size_t line_capacity,
    nucleus::text::ParagraphMetrics* out_metrics)
{
    std::vector<skia::textlayout::LineMetrics> lines;
    paragraph->getLineMetrics(lines);
    out_metrics->width = layout_width;
    out_metrics->height = paragraph->getHeight();
    out_metrics->minIntrinsicWidth = paragraph->getMinIntrinsicWidth();
    out_metrics->maxIntrinsicWidth = paragraph->getMaxIntrinsicWidth();
    out_metrics->alphabeticBaseline = paragraph->getAlphabeticBaseline();
    out_metrics->ideographicBaseline = paragraph->getIdeographicBaseline();
    out_metrics->lineCount = static_cast<uint32_t>(std::min<size_t>(lines.size(), std::numeric_limits<uint32_t>::max()));
    out_metrics->didExceedMaximumLines = paragraph->didExceedMaxLines();

    const size_t n = std::min<size_t>(lines.size(), line_capacity);
    for (size_t i = 0; i < n; i++) {
        const auto& line = lines[i];
        out_lines[i].x = static_cast<float>(line.fLeft);
        out_lines[i].y = static_cast<float>(line.fBaseline - line.fAscent);
        out_lines[i].width = static_cast<float>(line.fWidth);
        out_lines[i].height = static_cast<float>(line.fAscent + line.fDescent);
        out_lines[i].baseline = static_cast<float>(line.fBaseline);
        out_lines[i].ascent = static_cast<float>(line.fAscent);
        out_lines[i].descent = static_cast<float>(line.fDescent);
        out_lines[i].unscaledAscent = static_cast<float>(line.fUnscaledAscent);
        out_lines[i].startIndex = static_cast<uint32_t>(std::min<size_t>(line.fStartIndex, std::numeric_limits<uint32_t>::max()));
        out_lines[i].endIndex = static_cast<uint32_t>(std::min<size_t>(line.fEndIndex, std::numeric_limits<uint32_t>::max()));
        out_lines[i].endExcludingWhitespace = static_cast<uint32_t>(std::min<size_t>(line.fEndExcludingWhitespaces, std::numeric_limits<uint32_t>::max()));
        out_lines[i].endIncludingNewline = static_cast<uint32_t>(std::min<size_t>(line.fEndIncludingNewline, std::numeric_limits<uint32_t>::max()));
        out_lines[i].lineNumber = static_cast<uint32_t>(std::min<size_t>(line.fLineNumber, std::numeric_limits<uint32_t>::max()));
        out_lines[i].hardBreak = line.fHardBreak;
        out_lines[i].isLastVisibleLine = i + 1 == n;
    }
}

static float textLayoutWidth(skia::textlayout::Paragraph* paragraph, const nucleus::text::ParagraphStyle& paragraph_style) {
    paragraph->layout(std::numeric_limits<float>::max() / 4.0f);
    return paragraph_style.width > 0.0f ? paragraph_style.width : std::ceil(paragraph->getMaxIntrinsicWidth());
}

} // namespace

namespace nucleus::text {

TextRunList::TextRunList() noexcept = default;

namespace {

std::string owningUtf8(std::span<const uint8_t> bytes)
{
    if (bytes.empty()) {
        return {};
    }
    return {
        reinterpret_cast<const char *>(bytes.data()),
        bytes.size(),
    };
}

} // namespace

bool TextRunList::append(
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
    float decorationAlpha) noexcept
{
    return interopOr(false, [&] {
        TextRun run;
        run.text = owningUtf8(text);
        run.style.fontFamily = owningUtf8(fontFamily);
        run.style.locale = owningUtf8(locale);
        run.style.pointSize = pointSize;
        run.style.lineHeight = lineHeight;
        run.style.baselineShift = baselineShift;
        run.style.letterSpacing = letterSpacing;
        run.style.fontWeight = skiaFontWeight(weight);
        run.style.fontWidth = width;
        run.style.italic = slant == FontSlantItalic || slant == FontSlantOblique;
        run.style.underline = underline;
        run.style.strikeThrough = strikeThrough;
        run.style.tabularDigits = tabularDigits;
        run.style.red = red;
        run.style.green = green;
        run.style.blue = blue;
        run.style.alpha = alpha;
        run.style.backgroundRed = backgroundRed;
        run.style.backgroundGreen = backgroundGreen;
        run.style.backgroundBlue = backgroundBlue;
        run.style.backgroundAlpha = backgroundAlpha;
        run.style.hasDecorationColor = hasDecorationColor;
        run.style.decorationRed = decorationRed;
        run.style.decorationGreen = decorationGreen;
        run.style.decorationBlue = decorationBlue;
        run.style.decorationAlpha = decorationAlpha;
        runs_.push_back(std::move(run));
        return true;
    });
}

bool TextLayoutService::resolveFont(
    std::span<const uint8_t> familyNameBytes [[clang::noescape]],
    float pointSize,
    uint32_t weight,
    uint32_t width,
    uint32_t slant,
    ResolvedFontDescriptor &outDescriptor) const noexcept
{
    return interopOr(false, [&] {
        auto familyName = owningUtf8(familyNameBytes);
        const float size = pointSize > 1.0f ? pointSize : 1.0f;
        auto typeface = matchTextTypeface(familyName, weight, width, slant);
        if (!typeface) {
            return false;
        }

        SkString resolvedFamily;
        typeface->getFamilyName(&resolvedFamily);
        SkString postScriptName;
        if (!typeface->getPostScriptName(&postScriptName) || postScriptName.isEmpty()) {
            postScriptName = resolvedFamily;
        }

        ResolvedFontDescriptor descriptor{};
        descriptor.familyNameLength = copyFontName(reinterpret_cast<uint8_t *>(descriptor.familyName), resolvedFamily);
        descriptor.postScriptNameLength = copyFontName(reinterpret_cast<uint8_t *>(descriptor.postScriptName), postScriptName);
        descriptor.pointSize = size;
        const SkFontStyle resolvedStyle = typeface->fontStyle();
        descriptor.weight = nucleusFontWeight(resolvedStyle);
        descriptor.width = nucleusFontWidth(resolvedStyle);
        descriptor.slant = nucleusFontSlant(resolvedStyle);
        outDescriptor = descriptor;
        return true;
    });
}

bool TextLayoutService::queryFontMetrics(
    std::span<const uint8_t> familyNameBytes [[clang::noescape]],
    float pointSize,
    uint32_t weight,
    uint32_t width,
    uint32_t slant,
    FontMetrics &outMetrics) const noexcept
{
    return interopOr(false, [&] {
        auto familyName = owningUtf8(familyNameBytes);
        const float size = pointSize > 1.0f ? pointSize : 1.0f;
        auto typeface = matchTextTypeface(familyName, weight, width, slant);
        if (!typeface) {
            return false;
        }
        SkFont font(typeface, size);
        SkFontMetrics metrics;
        font.getMetrics(&metrics);
        FontMetrics result{};
        result.ascender = std::max(0.0f, -metrics.fAscent);
        result.descender = std::max(0.0f, metrics.fDescent);
        result.leading = std::max(0.0f, metrics.fLeading);
        result.capHeight = metrics.fCapHeight > 0.0f ? metrics.fCapHeight : size * 0.7f;
        result.xHeight = metrics.fXHeight > 0.0f ? metrics.fXHeight : size * 0.5f;
        outMetrics = result;
        return true;
    });
}

std::optional<CreatedLayout> TextLayoutService::createRuns(
    const TextRunList &runs,
    const ParagraphStyle &style,
    bool spansWidths) const noexcept
{
    return interopOr(std::optional<CreatedLayout>{}, [&]() -> std::optional<CreatedLayout> {
        CreatedLayout created;
        WidthSpan span{};
        created.handle = registerParagraph(
            runs.runs_, style, &created.metrics, spansWidths ? &span : nullptr);
        if (created.handle == 0) {
            return std::nullopt;
        }
        created.widthsFrom = span.from;
        created.widthsBelow = span.below;
        created.asksWidths = span.asks;
        return created;
    });
}

std::optional<CreatedLayout> TextLayoutService::reflow(uint64_t handle, float width) const noexcept
{
    return interopOr(std::optional<CreatedLayout>{}, [&]() -> std::optional<CreatedLayout> {
        auto paragraph = lookupParagraph(handle, false);
        if (!paragraph || !(width >= 1.0f) || !std::isfinite(width)) return std::nullopt;
        const auto span = spannedWidths(paragraph.get(), std::floor(width));
        if (paragraph->getMaxWidth() != span.made) paragraph->layout(span.made);
        CreatedLayout created;
        created.metrics = paragraphMetrics(paragraph.get(), span.made);
        created.handle = registerParagraph(std::move(paragraph), span.made);
        if (created.handle == 0) return std::nullopt;
        created.widthsFrom = span.from;
        created.widthsBelow = span.below;
        created.asksWidths = span.asks;
        return created;
    });
}

bool TextLayoutService::holdsWidth(uint64_t handle, float width) const noexcept
{
    return interopOr(false, [&] {
        float inkRight = 0.0f, inkBottom = 0.0f;
        const float made = paragraphLayoutWidth(handle, inkRight, inkBottom);
        const float whole = std::floor(width);
        // A narrower container than the one made for is given a layout of
        // its own, even where it breaks the text alike.
        if (!(made >= 1.0f) || !(whole >= made)) return false;
        return whole == made || paragraphBreaksAlike(handle, whole);
    });
}

bool TextRunList::measure(
    const ParagraphStyle &style,
    std::span<TextLineMetrics> outLines [[clang::noescape]],
    ParagraphMetrics &outMetrics) const noexcept
{
    return interopOr(false, [&] {
        auto paragraph = makeParagraphRuns(runs_, style);
        if (!paragraph) {
            return false;
        }
        const float layout_width = textLayoutWidth(paragraph.get(), style);
        paragraph->layout(layout_width);
        fillTextMetrics(paragraph.get(), layout_width, outLines.data(), outLines.size(), &outMetrics);
        return true;
    });
}

void TextLayoutService::retain(uint64_t handle) const noexcept
{
    interopVoid([&] { retainParagraph(handle); });
}

void TextLayoutService::release(uint64_t handle) const noexcept
{
    interopVoid([&] { releaseParagraph(handle); });
}

bool TextLayoutService::metrics(
    uint64_t handle,
    std::span<TextLineMetrics> outLines [[clang::noescape]],
    ParagraphMetrics &outMetrics) const noexcept
{
    return interopOr(false, [&] {
        auto paragraph = lookupParagraph(handle);
        if (!paragraph) {
            return false;
        }
        const auto width = paragraphLayoutWidth(
            handle, outMetrics.inkRight, outMetrics.inkBottom, &outMetrics.inkIdentity);
        fillTextMetrics(
            paragraph.get(), width, outLines.data(), outLines.size(),
            &outMetrics);
        return true;
    });
}

std::optional<TextPosition> TextLayoutService::glyphPositionAt(
    uint64_t handle,
    float x,
    float y) const noexcept
{
    return interopOr(std::optional<TextPosition>{}, [&]() -> std::optional<TextPosition> {
        auto paragraph = lookupParagraph(handle);
        if (!paragraph) {
            return std::nullopt;
        }
        const auto position = paragraph->getGlyphPositionAtCoordinate(x, y);
        TextPosition result;
        result.utf16Offset = static_cast<uint32_t>(std::max<int32_t>(0, position.position));
        result.affinity = position.affinity == skia::textlayout::Affinity::kUpstream
            ? TextAffinityUpstream
            : TextAffinityDownstream;
        return result;
    });
}

std::optional<TextCaret> TextLayoutService::caretForOffset(
    uint64_t handle,
    uint32_t utf16Offset,
    uint32_t affinity) const noexcept
{
    return interopOr(std::optional<TextCaret>{}, [&]() -> std::optional<TextCaret> {
        auto paragraph = lookupParagraph(handle);
        if (!paragraph) return std::nullopt;
        const bool upstream = affinity == TextAffinityUpstream;
        if (upstream && utf16Offset == 0) return std::nullopt;
        const size_t queryOffset = upstream && utf16Offset > 0 ? utf16Offset - 1 : utf16Offset;
        skia::textlayout::Paragraph::GlyphInfo glyph{};
        if (!paragraph->getGlyphInfoAtUTF16Offset(queryOffset, &glyph)) return std::nullopt;
        const bool rtl = glyph.fDirection == skia::textlayout::TextDirection::kRtl;
        const SkRect bounds = glyph.fGraphemeLayoutBounds;
        return TextCaret{
            .x = upstream ? (rtl ? bounds.left() : bounds.right())
                          : (rtl ? bounds.right() : bounds.left()),
            .y = bounds.top(),
            .height = bounds.height(),
            .direction = rtl ? TextDirectionRtl : TextDirectionLtr,
            .affinity = upstream ? TextAffinityUpstream : TextAffinityDownstream,
        };
    });
}

bool TextLayoutService::rectsForRange(
    uint64_t handle,
    uint32_t startUtf16Offset,
    uint32_t endUtf16Offset,
    std::span<TextRect> outRects [[clang::noescape]],
    uint32_t &outRectCount) const noexcept
{
    return interopOr(false, [&] {
        auto paragraph = lookupParagraph(handle);
        if (!paragraph || endUtf16Offset < startUtf16Offset) {
            return false;
        }
        const auto boxes = paragraph->getRectsForRange(
            startUtf16Offset,
            endUtf16Offset,
            skia::textlayout::RectHeightStyle::kTight,
            skia::textlayout::RectWidthStyle::kTight);
        outRectCount = static_cast<uint32_t>(
            std::min<size_t>(boxes.size(), std::numeric_limits<uint32_t>::max()));
        const size_t n = std::min<size_t>(boxes.size(), outRects.size());
        for (size_t i = 0; i < n; i++) {
            const auto& box = boxes[i];
            outRects[i].x = box.rect.x();
            outRects[i].y = box.rect.y();
            outRects[i].width = box.rect.width();
            outRects[i].height = box.rect.height();
            outRects[i].direction = box.direction == skia::textlayout::TextDirection::kRtl
                ? TextDirectionRtl
                : TextDirectionLtr;
        }
        return true;
    });
}

bool TextLayoutService::graphemeBreaks(
    std::span<const uint8_t> textBytes [[clang::noescape]],
    std::span<uint32_t> outUtf8Offsets [[clang::noescape]],
    uint32_t &outCount) const noexcept
{
    return interopOr(false, [&] {
        auto text = owningUtf8(textBytes);
        auto unicode = getTextUnicode();
        auto iterator = unicode ? unicode->makeBreakIterator(SkUnicode::BreakType::kGraphemes) : nullptr;
        if (!iterator || !iterator->setText(text.data(), static_cast<int>(text.size()))) return false;
        std::vector<uint32_t> offsets;
        for (auto position = iterator->first(); !iterator->isDone(); position = iterator->next()) {
            if (position >= 0) offsets.push_back(static_cast<uint32_t>(position));
        }
        if (offsets.empty() || offsets.back() != text.size()) {
            offsets.push_back(static_cast<uint32_t>(text.size()));
        }
        outCount = static_cast<uint32_t>(offsets.size());
        const size_t count = std::min(outUtf8Offsets.size(), offsets.size());
        for (size_t i = 0; i < count; ++i) outUtf8Offsets[i] = offsets[i];
        return true;
    });
}

void TextLayoutService::invalidateFontCollection() const noexcept
{
    interopVoid([] {
        nucleus::text::invalidateSharedFonts();
    });
}

bool TextLayoutService::paint(uint64_t handle, SkCanvas *canvas, float x, float y) const noexcept
{
    return interopOr(false, [&] {
        if (!canvas) return false;
        struct Destination { SkCanvas *canvas; float x, y; } dst{canvas, x, y};
        return borrowParagraph(handle, &dst, [](uintptr_t picture, uintptr_t glyphs, uintptr_t paint, float, void *raw) {
            auto &target = *static_cast<Destination *>(raw);
            SkAutoCanvasRestore restore(target.canvas, true);
            target.canvas->translate(target.x, target.y);
            if (glyphs) {
                target.canvas->drawTextBlob(reinterpret_cast<const SkTextBlob*>(glyphs), 0, 0,
                                            *reinterpret_cast<const SkPaint*>(paint));
            } else {
                reinterpret_cast<const SkPicture *>(picture)->playback(target.canvas);
            }
        });
    });
}

ParagraphMetrics measureParagraph(
    const std::vector<TextRun> &runs,
    const ParagraphStyle &style) noexcept
{
    return interopOr(ParagraphMetrics{}, [&] {
        auto paragraph = makeParagraphRuns(runs, style);
        if (!paragraph) {
            return ParagraphMetrics{};
        }
        const float layout_width = textLayoutWidth(paragraph.get(), style);
        paragraph->layout(layout_width);
        return paragraphMetrics(paragraph.get(), layout_width);
    });
}

uint64_t registerParagraph(
    const std::vector<TextRun> &runs,
    const ParagraphStyle &style,
    ParagraphMetrics *outMetrics,
    WidthSpan *outSpan) noexcept
{
    return interopOr(uint64_t{0}, [&] {
        WidthSpan span{};
        auto paragraph = makeParagraphRuns(runs, style, &span);
        if (!paragraph) {
            return uint64_t{0};
        }
        paragraph->layout(std::numeric_limits<float>::max() / 4.0f);
        float layout_width = style.width > 0.0f
            ? style.width
            : std::ceil(paragraph->getMaxIntrinsicWidth());
        // Every width that gives these lines shares the layout for one
        // width, whichever of them asked first.
        if (outSpan && std::floor(style.width) >= 1.0f) {
            if (span.below == 0.0f) {
                span = spannedWidths(paragraph.get(), std::floor(style.width));
            } else {
                // Text cut here holds its ellipsis, so only the widths
                // the cut tried are known, and the narrowest is made for.
                span.made = span.from;
            }
            *outSpan = span;
            layout_width = span.made;
        }
        paragraph->layout(layout_width);
        if (outMetrics) {
            *outMetrics = paragraphMetrics(paragraph.get(), layout_width);
            outMetrics->rightToLeft = style.direction == ParagraphDirection::Rtl
                || (style.direction == ParagraphDirection::Automatic && firstStrongIsRtl(runs));
        }
        return registerParagraph(std::move(paragraph), layout_width);
    });
}

} // namespace nucleus::text

extern "C" bool nucleus_text_borrow_paragraph(
    uint64_t handle,
    void *bodyContext,
    nucleus::text::ParagraphBorrowBody body) noexcept
{
    return nucleus::text::borrowParagraph(
        handle,
        bodyContext,
        body);
}
