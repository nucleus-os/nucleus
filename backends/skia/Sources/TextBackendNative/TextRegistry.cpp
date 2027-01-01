#include <nucleus/text/TextRegistry.hpp>

#include <include/core/SkBBHFactory.h>
#include <include/core/SkFontMgr.h>
#include <include/core/SkPicture.h>
#include <include/core/SkPictureRecorder.h>
#include <include/core/SkTextBlob.h>
#include <include/utils/SkPaintFilterCanvas.h>
#if defined(__APPLE__)
#include <include/ports/SkFontMgr_mac_ct.h>
#include <TargetConditionals.h>
#if TARGET_OS_IOS
#include <include/ports/SkTypeface_mac.h>
#include <modules/skparagraph/include/TypefaceFontProvider.h>
#include <cstring>
#endif
#elif defined(_WIN32)
#include <include/ports/SkTypeface_win.h>
#elif defined(__ANDROID__)
#include <include/ports/SkFontMgr_android.h>
#include <include/ports/SkFontScanner_FreeType.h>
#else
#include <include/ports/SkFontMgr_fontconfig.h>
#include <include/ports/SkFontScanner_FreeType.h>
#endif
#include <modules/skparagraph/include/FontCollection.h>
#include <modules/skparagraph/include/Paragraph.h>
#include <modules/skparagraph/include/ParagraphPainter.h>
#include <modules/skunicode/include/SkUnicode_icu.h>

#if !defined(__ANDROID__) && !defined(__APPLE__) && !defined(_WIN32)
#include <fontconfig/fontconfig.h>
#endif

#include <array>
#include <atomic>
#include <cmath>
#include <mutex>
#include <optional>
#include <unordered_map>
#include <vector>

namespace nucleus::text {
namespace {

// Record ink on a 1/256 point grid. Adding an integer page origin to a
// float can otherwise round a glyph across Skia's subpixel mask boundary.
// Leave shaping, hit testing and the paragraph's advances untouched.
void appendGlyphs(SkTextBlobBuilder& builder, const SkTextBlob* blob, float x, float y) {
    // SkParagraph's Run::copyTo emits fully positioned glyphs. Keep each
    // run's font and fold the line offset into its local positions once.
    SkTextBlob::Iter runs(*blob);
    SkTextBlob::Iter::ExperimentalRun run;
    while (runs.experimentalNext(&run)) {
      const auto& out = builder.allocRunPos(run.font, run.count);
      for (int i = 0; i < run.count; ++i) {
        out.glyphs[i] = run.glyphs[i];
        out.points()[i] = SkPoint::Make(
            std::round((run.positions[i].x() + x) * 256) / 256,
            std::round((run.positions[i].y() + y) * 256) / 256);
      }
    }
}

class ParagraphRecorder final : public SkPaintFilterCanvas {
 public:
  using SkPaintFilterCanvas::SkPaintFilterCanvas;
  bool onFilter(SkPaint&) const override { return true; }
  void onDrawTextBlob(const SkTextBlob* blob, SkScalar x, SkScalar y,
                      const SkPaint& paint) override {
    SkTextBlobBuilder builder;
    appendGlyphs(builder, blob, x, y);
    if (auto positioned = builder.make()) {
      SkPaintFilterCanvas::onDrawTextBlob(positioned.get(), 0, 0, paint);
    }
  }
};

// A single immutable sequence can contain several lines, fallback fonts
// and ellipses. Preserve the full program if it needs canvas state.
struct ParagraphInk {
  uint64_t identity = 0;
  sk_sp<SkTextBlob> glyphs;
  SkPaint paint;
  sk_sp<SkPicture> picture;
  SkRect bounds() const { return glyphs ? glyphs->bounds() : picture->cullRect(); }
};

// Truncating different strings often leaves exactly the same glyphs. The
// table holds no resources alive. A collision only loses an opportunity
// to share: compare every font, glyph and position before using a hit.
std::shared_ptr<const ParagraphInk> shareTruncatedInk(
    std::shared_ptr<ParagraphInk> ink, uint64_t handle) {
  static thread_local std::array<std::weak_ptr<const ParagraphInk>, 64> recent;
  SkTextBlob::Iter runs(*ink->glyphs);
  SkTextBlob::Iter::ExperimentalRun a;
  uint32_t key = 0;
  int remaining = 64;
  while (runs.experimentalNext(&a)) {
    if (a.count < 1 || a.count > remaining) return ink;
    remaining -= a.count;
    for (int i = 0; i < a.count; ++i) key = key * 31 + a.glyphs[i];
  }
  auto& slot = recent[key % recent.size()];
  if (auto prior = slot.lock(); prior && prior->paint == ink->paint) {
    SkTextBlob::Iter lhs(*ink->glyphs), rhs(*prior->glyphs);
    SkTextBlob::Iter::ExperimentalRun b;
    bool equal = true;
    while (equal && lhs.experimentalNext(&a)) {
      equal = rhs.experimentalNext(&b) && a.font == b.font && a.count == b.count;
      for (int i = 0; equal && i < a.count; ++i) {
        equal = a.glyphs[i] == b.glyphs[i] && a.positions[i] == b.positions[i];
      }
    }
    if (equal && !rhs.experimentalNext(&b)) return prior;
  }
  ink->identity = handle;
  slot = ink;
  return ink;
}

class GlyphRecorder final : public skia::textlayout::ParagraphPainter {
 public:
  void drawTextBlob(const sk_sp<SkTextBlob>& blob, float x, float y,
                    const SkPaintOrID& value) override {
    auto* fill = std::get_if<SkPaint>(&value);
    if (!fill || (paint && *paint != *fill)) { valid = false; return; }
    if (!valid) return;
    paint = *fill;
    appendGlyphs(builder, blob.get(), x, y);
  }
  void drawTextShadow(const sk_sp<SkTextBlob>&, float, float, SkColor, float) override { valid = false; }
  void drawRect(const SkRect&, const SkPaintOrID&) override { valid = false; }
  void drawFilledRect(const SkRect&, const DecorationStyle&) override { valid = false; }
  void drawPath(const SkPath&, const DecorationStyle&) override { valid = false; }
  void drawLine(float, float, float, float, const DecorationStyle&) override { valid = false; }
  void clipRect(const SkRect&) override { valid = false; }
  void translate(float x, float y) override { if (x || y) valid = false; }
  void save() override {}
  void restore() override {}

  bool finish(ParagraphInk& ink) {
    if (!valid || !paint) return false;
    ink.paint = *paint;
    ink.glyphs = builder.make();
    return ink.glyphs != nullptr;
  }
 private:
  bool valid = true;
  std::optional<SkPaint> paint;
  SkTextBlobBuilder builder;
};

struct ParagraphRecord final {
  ParagraphPtr paragraph;
  std::shared_ptr<const ParagraphInk> ink;
  float layoutWidth{0.0f};
  /// The breaks `layoutWidth` gives, kept from the first question on.
  std::shared_ptr<const LineBreaks> breaks;
  uint32_t refCount{1};
};

std::mutex g_paragraph_mutex;
std::unordered_map<uint64_t, ParagraphRecord> g_paragraphs;
std::atomic<uint64_t> g_next_handle{1};

std::mutex g_font_mutex;
sk_sp<skia::textlayout::FontCollection> g_font_collection;
sk_sp<SkUnicode> g_unicode;

#if defined(__APPLE__) && TARGET_OS_IOS
// On iOS the SF family cannot be reopened by its private name. Preserve
// the system face Core Text supplies. SkParagraph caches matches by style.
class SystemFonts final : public skia::textlayout::TypefaceFontProvider {
 public:
  sk_sp<SkTypeface> onMatchFamilyStyle(const char* family,
                                      const SkFontStyle& style) const override {
    if (!family || std::strcmp(family, "System Font") != 0) return nullptr;
    CTFontRef font = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, 0, nullptr);
    if (!font) return nullptr;
    if (style.slant() != SkFontStyle::kUpright_Slant) {
      if (auto italic = CTFontCreateCopyWithSymbolicTraits(
              font, 0, nullptr, kCTFontTraitItalic, kCTFontTraitItalic)) {
        CFRelease(font);
        font = italic;
      }
    }
    auto face = SkMakeTypefaceFromCTFont(font);
    CFRelease(font);
    if (!face || (style.weight() == SkFontStyle::kNormal_Weight &&
                  style.width() == SkFontStyle::kNormal_Width)) return face;
    // OpenType wdth is a percentage of normal width.
    float width = 100;
    switch (style.width()) {
      case SkFontStyle::kExtraCondensed_Width: width = 62.5f; break;
      case SkFontStyle::kCondensed_Width: width = 75; break;
      case SkFontStyle::kExpanded_Width: width = 125; break;
    }
    SkFontArguments::VariationPosition::Coordinate axes[] = {
        {SkSetFourByteTag('w', 'g', 'h', 't'), static_cast<float>(style.weight())},
        {SkSetFourByteTag('w', 'd', 't', 'h'), width}};
    auto variant = face->makeClone(SkFontArguments().setVariationDesignPosition({axes, 2}));
    return variant ? variant : face;
  }
};
#endif

sk_sp<SkFontMgr> makePlatformFontManager() {
#if defined(__APPLE__)
  // CoreText discovers fonts, resolves fallback, and rasterizes glyphs;
  // SkParagraph still shapes with HarfBuzz and ICU on every platform.
  return SkFontMgr_New_CoreText(nullptr);
#elif defined(_WIN32)
  return SkFontMgr_New_DirectWrite();
#elif defined(__ANDROID__)
  return SkFontMgr_New_Android(
      nullptr,
      SkFontScanner_Make_FreeType());
#else
  return SkFontMgr_New_FontConfig(
      FcConfigReference(FcConfigGetCurrent()),
      SkFontScanner_Make_FreeType());
#endif
}

} // namespace

std::span<const char *const> defaultFontFamilies() noexcept {
#if defined(__APPLE__)
  // SystemFonts handles this alias before Core Text family matching on iOS.
  static constexpr const char *families[] = {"System Font"};
#elif defined(_WIN32)
  static constexpr const char *families[] = {"Segoe UI", "Arial"};
#else
  static constexpr const char *families[] = {
      "Inter", "Cantarell", "Noto Sans", "DejaVu Sans", "Liberation Sans", "sans-serif"};
#endif
  return families;
}

uint64_t registerParagraph(ParagraphPtr paragraph, float layoutWidth) noexcept {
  try {
    if (!paragraph) {
      return 0;
    }

    uint64_t handle = g_next_handle.fetch_add(1, std::memory_order_relaxed);
    if (handle == 0) {
      handle = g_next_handle.fetch_add(1, std::memory_order_relaxed);
    }

    auto ink = std::make_shared<ParagraphInk>();
    GlyphRecorder glyphs;
    paragraph->paint(&glyphs, 0, 0);
    if (!glyphs.finish(*ink)) {
      SkPictureRecorder recorder;
      SkRTreeFactory index;
      constexpr float extent = 2147483647.0f;
      const auto bounds = SkRect::MakeLTRB(-extent, -extent, extent, extent);
      {
        ParagraphRecorder canvas(recorder.beginRecording(bounds, &index));
        paragraph->paint(&canvas, 0, 0);
      }
      ink->picture = recorder.finishRecordingAsPicture();
      if (!ink->picture) return 0;
    }
    const bool truncated = ink->glyphs && paragraph->didExceedMaxLines();
    ParagraphRecord record{
        .paragraph = std::move(paragraph),
        .ink = truncated ? shareTruncatedInk(std::move(ink), handle) : std::move(ink),
        .layoutWidth = layoutWidth,
        .breaks = nullptr,
        .refCount = 1,
    };
    std::lock_guard<std::mutex> lock(g_paragraph_mutex);
    g_paragraphs.emplace(handle, std::move(record));
    return handle;
  } catch (...) {
    return 0;
  }
}

uint64_t registerParagraph(
    std::unique_ptr<skia::textlayout::Paragraph> paragraph,
    float layoutWidth) noexcept {
  try {
    return registerParagraph(ParagraphPtr(std::move(paragraph)), layoutWidth);
  } catch (...) {
    return 0;
  }
}

void retainParagraph(uint64_t handle) noexcept {
  try {
    if (handle == 0) {
      return;
    }
    std::lock_guard<std::mutex> lock(g_paragraph_mutex);
    auto it = g_paragraphs.find(handle);
    if (it != g_paragraphs.end()) {
      it->second.refCount += 1;
    }
  } catch (...) {
  }
}

void releaseParagraph(uint64_t handle) noexcept {
  try {
    decltype(g_paragraphs)::node_type retired;
    if (handle == 0) {
      return;
    }
    std::lock_guard<std::mutex> lock(g_paragraph_mutex);
    auto it = g_paragraphs.find(handle);
    if (it == g_paragraphs.end()) {
      return;
    }
    if (it->second.refCount <= 1) {
      retired = g_paragraphs.extract(it);
    } else {
      it->second.refCount -= 1;
    }
  } catch (...) {
  }
}

ParagraphPtr lookupParagraph(uint64_t handle, bool restore) noexcept {
  try {
    if (handle == 0) {
      return nullptr;
    }
    ParagraphPtr paragraph;
    float registered = 0.0f;
    {
      std::lock_guard<std::mutex> lock(g_paragraph_mutex);
      auto it = g_paragraphs.find(handle);
      if (it == g_paragraphs.end()) return nullptr;
      paragraph = it->second.paragraph;
      registered = it->second.layoutWidth;
    }
    // The shape may back several widths. Restore this handle's lines for
    // metrics or selection. Reflow continues directly from the width
    // tried by paragraphBreaksAlike. Rendering reads only immutable ink.
    if (restore && paragraph->getMaxWidth() != registered) paragraph->layout(registered);
    return paragraph;
  } catch (...) {
    return nullptr;
  }
}

LineBreaks lineBreaks(skia::textlayout::Paragraph *paragraph) {
  std::vector<skia::textlayout::LineMetrics> metrics;
  paragraph->getLineMetrics(metrics);
  LineBreaks breaks;
  breaks.exceeded = paragraph->didExceedMaxLines();
  breaks.longest = paragraph->getLongestLine();
  breaks.height = paragraph->getHeight();
  breaks.lines.reserve(metrics.size());
  for (const auto &line : metrics) {
    breaks.lines.push_back({
        .start = line.fStartIndex,
        .endExcludingWhitespaces = line.fEndExcludingWhitespaces,
        .end = line.fEndIndex,
        .endIncludingNewline = line.fEndIncludingNewline,
        .width = line.fWidth,
        .ascent = line.fAscent,
        .descent = line.fDescent,
        .baseline = line.fBaseline,
    });
  }
  return breaks;
}

bool paragraphBreaksAlike(uint64_t handle, float width) noexcept {
  try {
    if (handle == 0) {
      return false;
    }
    ParagraphPtr paragraph;
    std::shared_ptr<const LineBreaks> registered;
    {
      std::lock_guard<std::mutex> lock(g_paragraph_mutex);
      auto it = g_paragraphs.find(handle);
      if (it == g_paragraphs.end()) return false;
      paragraph = it->second.paragraph;
      registered = it->second.breaks;
    }
    if (!registered) {
      paragraph = lookupParagraph(handle);
      if (!paragraph) return false;
      registered = std::make_shared<const LineBreaks>(lineBreaks(paragraph.get()));
      std::lock_guard<std::mutex> lock(g_paragraph_mutex);
      auto it = g_paragraphs.find(handle);
      if (it == g_paragraphs.end()) return false;
      it->second.breaks = registered;
    }
    if (paragraph->getMaxWidth() != width) paragraph->layout(width);
    // Several previous cuts can share this shape. Most are rejected
    // by the line extent alone, without extracting every line again.
    if (paragraph->getLongestLine() != registered->longest ||
        paragraph->didExceedMaxLines() != registered->exceeded ||
        paragraph->getHeight() != registered->height) return false;
    return lineBreaks(paragraph.get()) == *registered;
  } catch (...) {
    return false;
  }
}

bool borrowParagraph(
    uint64_t handle,
    void *bodyContext,
    ParagraphBorrowBody body) noexcept {
  try {
    if (handle == 0 || body == nullptr) {
      return false;
    }
    std::shared_ptr<const ParagraphInk> ink;
    float width;
    {
      std::lock_guard<std::mutex> lock(g_paragraph_mutex);
      auto it = g_paragraphs.find(handle);
      if (it == g_paragraphs.end()) return false;
      ink = it->second.ink;
      width = it->second.layoutWidth;
    }
    body(reinterpret_cast<uintptr_t>(ink->picture.get()),
         reinterpret_cast<uintptr_t>(ink->glyphs.get()),
         reinterpret_cast<uintptr_t>(&ink->paint), width, bodyContext);
    return true;
  } catch (...) {
    return false;
  }
}

float paragraphLayoutWidth(uint64_t handle, float &inkRight, float &inkBottom, uint64_t* identity) noexcept {
  try {
    if (handle == 0) {
      return 0.0f;
    }
    std::lock_guard<std::mutex> lock(g_paragraph_mutex);
    auto it = g_paragraphs.find(handle);
    if (it == g_paragraphs.end()) return 0.0f;
    const auto ink = it->second.ink->bounds();
    if (identity) *identity = it->second.ink->identity;
    inkRight = ink.right();
    inkBottom = ink.bottom();
    return it->second.layoutWidth;
  } catch (...) {
    return 0.0f;
  }
}

sk_sp<skia::textlayout::FontCollection> sharedFontCollection() noexcept {
  try {
    std::lock_guard<std::mutex> lock(g_font_mutex);
    if (!g_font_collection) {
      auto collection = sk_make_sp<skia::textlayout::FontCollection>();
      std::vector<SkString> families;
      for (const char* family : defaultFontFamilies()) families.emplace_back(family);
      collection->setDefaultFontManager(makePlatformFontManager(), families);
#if defined(__APPLE__) && TARGET_OS_IOS
      collection->setAssetFontManager(sk_make_sp<SystemFonts>());
#endif
      collection->enableFontFallback();
      g_font_collection = std::move(collection);
    }
    return g_font_collection;
  } catch (...) {
    return nullptr;
  }
}

sk_sp<SkUnicode> sharedUnicode() noexcept {
  try {
    std::lock_guard<std::mutex> lock(g_font_mutex);
    if (!g_unicode) {
      g_unicode = SkUnicodes::ICU::Make();
    }
    return g_unicode;
  } catch (...) {
    return nullptr;
  }
}

void invalidateSharedFonts() noexcept {
  try {
    std::lock_guard<std::mutex> lock(g_font_mutex);
    g_font_collection.reset();
  } catch (...) {
  }
}

} // namespace nucleus::text
