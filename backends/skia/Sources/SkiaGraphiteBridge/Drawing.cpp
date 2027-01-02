// Drawing and offscreen recording are independent of device creation and presentation.
#include "DrawingPriv.hpp"
#include <cstdio>

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <limits>

#include "include/core/SkPicture.h"
#include "include/core/SkTextBlob.h"
#include "include/core/SkTypeface.h"
#include "include/utils/SkPaintFilterCanvas.h"
#include "include/core/SkColorFilter.h"
#include "include/core/SkData.h"
#include "include/core/SkMatrix.h"
#include "include/core/SkPaint.h"
#include "include/core/SkPixmap.h"
#include "include/core/SkPath.h"
#include "include/core/SkPathBuilder.h"
#include "include/core/SkRRect.h"
#include "include/core/SkSamplingOptions.h"
#include "include/core/SkString.h"
#include "include/effects/SkColorMatrix.h"
#include "include/effects/SkGradient.h"
#include "include/effects/SkImageFilters.h"
#include "include/effects/SkRuntimeEffect.h"
#include "include/gpu/graphite/Image.h"
#include "include/gpu/graphite/Surface.h"
#include "include/private/SkGainmapShader.h"
#include "include/private/SkTPin.h"

namespace bitmeadow::skia {
namespace {

std::atomic<TextLayoutBorrow> g_textLayoutBorrow{nullptr};

// Whether drawing at `headroom` shows anything but the base image: an SDR
// base needs its gain map above the SDR ratio, an HDR base below the HDR one.
bool gainmapApplies(const SkGainmapInfo &info, float headroom) {
    return info.fBaseImageType == SkGainmapInfo::BaseImageType::kHDR
        ? headroom < info.fDisplayRatioHdr
        : headroom > info.fDisplayRatioSdr;
}

SkBlendMode toSkBlendMode(BlendMode mode) {
    switch (mode) {
        case BlendMode::srcOver: return SkBlendMode::kSrcOver;
        case BlendMode::src: return SkBlendMode::kSrc;
        case BlendMode::multiply: return SkBlendMode::kMultiply;
        case BlendMode::screen: return SkBlendMode::kScreen;
        case BlendMode::plus: return SkBlendMode::kPlus;
        case BlendMode::overlay: return SkBlendMode::kOverlay;
        case BlendMode::dstIn: return SkBlendMode::kDstIn;
        case BlendMode::dstOut: return SkBlendMode::kDstOut;
    }
    std::abort();
}

SkRRect toSkRRect(RectF rect, RRectRadii radii) {
    const SkRect bounds = SkRect::MakeXYWH(rect.x, rect.y, rect.width, rect.height);
    const SkVector corners[4] = {
        {radii.topLeft, radii.topLeft},
        {radii.topRight, radii.topRight},
        {radii.bottomRight, radii.bottomRight},
        {radii.bottomLeft, radii.bottomLeft},
    };
    SkRRect rrect;
    rrect.setRectRadii(bounds, corners);
    return rrect;
}

/// The border of a styled rounded rect, shaded analytically. A pixel takes
/// the color of the edge it lies shallowest in, measured as a fraction of that
/// edge's width: the CSS corner split along the line from the outer to the
/// inner corner. Coverage is the outer rounded rect minus the inner one, in
/// device pixels. Colors are premultiplied.
const SkRuntimeEffect &borderEffect() {
    static const sk_sp<SkRuntimeEffect> effect = [] {
        auto result = SkRuntimeEffect::MakeForShader(SkString(R"(
uniform float4 outerRect;
uniform float4 outerRadii;
uniform float4 innerRect;
uniform float4 innerRadii;
uniform float4 widths;
uniform half4 topColor;
uniform half4 rightColor;
uniform half4 bottomColor;
uniform half4 leftColor;
uniform float pixelScale;
uniform float hasInner;

// How far the point `toCorner` from an arc's center lies outside the arc, or
// `sides` where it is not at that corner.
float arcDistance(float2 toCorner, float radius, float sides) {
    return min(toCorner.x, toCorner.y) > 0 ? length(toCorner) - radius : sides;
}

// Negative inside. Radii go from the top left clockwise, and those along a side
// fit it together. One can then reach past the middle of the side, so p can lie
// at any corner's arc, or two.
float roundedRectDistance(float2 p, float4 rect, float4 radii) {
    // Beyond the left, top, right and bottom side.
    float4 beyond = float4(rect.xy - p, p - rect.zw);
    float sides = max(max(beyond.x, beyond.y), max(beyond.z, beyond.w));
    float top = max(arcDistance(beyond.xy + radii.x, radii.x, sides),
                    arcDistance(beyond.zy + radii.y, radii.y, sides));
    float bottom = max(arcDistance(beyond.zw + radii.z, radii.z, sides),
                       arcDistance(beyond.xw + radii.w, radii.w, sides));
    return max(sides, max(top, bottom));
}

half4 main(float2 p) {
    float outer = saturate(0.5 - roundedRectDistance(p, outerRect, outerRadii) * pixelScale);
    float inner = hasInner > 0
        ? saturate(0.5 - roundedRectDistance(p, innerRect, innerRadii) * pixelScale) : 0;
    float coverage = outer * (1 - inner);
    if (coverage <= 0) return half4(0);
    // How deep the pixel is into each edge's band, in that band's widths.
    float4 depth = float4(
        widths.x > 0 ? (p.y - outerRect.y) / widths.x : 1e9,
        widths.y > 0 ? (outerRect.z - p.x) / widths.y : 1e9,
        widths.z > 0 ? (outerRect.w - p.y) / widths.z : 1e9,
        widths.w > 0 ? (p.x - outerRect.x) / widths.w : 1e9);
    float shallowest = min(min(depth.x, depth.y), min(depth.z, depth.w));
    // A pixel-wide blend across each corner seam.
    float4 bandPixels = max(widths * pixelScale, 1);
    float4 weight = saturate(1 - (depth - shallowest) * bandPixels);
    half4 color = topColor * weight.x + rightColor * weight.y
        + bottomColor * weight.z + leftColor * weight.w;
    return color / (weight.x + weight.y + weight.z + weight.w) * coverage;
}
)"));
        SkASSERTF(result.effect, "border effect: %s", result.errorText.c_str());
        return result.effect;
    }();
    return *effect;
}

/// A rounded rect blurred by a Gaussian: the rectangle's own blur, which is
/// exact, less what each corner takes from it. Only pixels near a corner pay
/// for one, in eight steps along each half of its arc. `scale` takes pixels to
/// deviations of the blur, and then the units of the radii. The composition
/// shaders of the native renderers do the same arithmetic.
const SkRuntimeEffect &shadowEffect() {
    static const sk_sp<SkRuntimeEffect> effect = [] {
        auto result = SkRuntimeEffect::MakeForShader(SkString(R"(
uniform float4 rect;
uniform float4 radii;
uniform float4 scale;
uniform float4 color;

// How far from a point, in deviations, a shape still matters to it.
const float blurReach = 3.5;
// The part of a corner's radius before its arc leans by 45 degrees.
const float arcMiddle = 0.29289322;
// Gauss-Legendre steps between -1 and 1: these and their negatives.
const float4 arcSteps = float4(0.18343464, 0.52553241, 0.79666648, 0.96028986);
const float4 arcWeights = float4(0.36268378, 0.31370665, 0.22238103, 0.10122854);

// The share of a Gaussian of deviation one that lies below t (Abramowitz and
// Stegun 7.1.28). Past eight deviations nothing is left to tell apart.
float4 below(float4 t) {
    float4 a = min(abs(t), 8) * 0.70710678;
    float4 p = 1 + a * (0.0705230784 + a * (0.0422820123 + a * (0.0092705272
        + a * (0.0001520143 + a * (0.0002765672 + a * 0.0000430638)))));
    p *= p;
    p *= p;
    p *= p;
    p *= p;
    float4 tail = 0.5 / p;
    return mix(tail, 1 - tail, step(0, t));
}

// What a corner's arc takes away beside the side p.x is measured from, where it
// leans by less than 45 degrees and so changes slowly from step to step.
float besideArc(float2 p, float2 radius) {
    float first = clamp(p.y - blurReach, radius.y * arcMiddle, radius.y);
    float last = clamp(p.y + blurReach, radius.y * arcMiddle, radius.y);
    float middle = (first + last) * 0.5;
    float reach = (last - first) * 0.5;
    if (reach <= 0) return 0;
    float4 whole = below(float4(p.x));
    float sum = 0;
    for (int side = 0; side < 2; ++side) {
        float4 at = middle + arcSteps * (side == 0 ? -reach : reach);
        float4 up = 1 - at / radius.y;
        float4 gap = radius.x * (1 - sqrt(max(1 - up * up, 0)));
        float4 away = p.y - at;
        sum += dot(arcWeights, exp(-0.5 * away * away) * (whole - below(p.x - gap)));
    }
    return sum * reach * 0.39894228;
}

// How much less a rounded corner covers at p than a square one. p goes inward
// from the corner. All of it is in deviations.
float cornerLoss(float2 p, float2 radius) {
    float2 past = p - radius;
    if (radius.x <= 0 || min(p.x, p.y) <= -blurReach || max(past.x, past.y) >= blurReach) {
        return 0;
    }
    float4 ends = below(float4(p, p - radius * arcMiddle));
    return (ends.x - ends.z) * (ends.y - ends.w) + besideArc(p, radius)
        + besideArc(p.yx, radius.yx);
}

half4 main(float2 p) {
    float2 from = (p - rect.xy) * scale.xy;
    float2 to = (rect.zw - p) * scale.xy;
    float4 inside = below(float4(from, to));
    float2 within = inside.xy + inside.zw - 1;
    float covered = within.x * within.y - cornerLoss(from, radii.x * scale.zw)
        - cornerLoss(float2(to.x, from.y), radii.y * scale.zw)
        - cornerLoss(to, radii.z * scale.zw)
        - cornerLoss(float2(from.x, to.y), radii.w * scale.zw);
    return half4(color * saturate(covered));
}
)"));
        SkASSERTF(result.effect, "shadow effect: %s", result.errorText.c_str());
        return result.effect;
    }();
    return *effect;
}

/// The most source pixels one destination pixel averages along an axis is
/// twice this: a tent this many pixels to each side.
constexpr float kMaximumShrink = 4;

/// Shrinks an image with a tent as wide as the shrink: each source pixel
/// weighs by its distance from the destination pixel's center, so none is
/// skipped. At no shrink the tent is linear filtering itself. A linear sample
/// between two neighbours takes both at their weights, so a pair costs one.
/// Samples clamp to the centers of `edges`' outermost pixels.
const SkRuntimeEffect &shrinkEffect() {
    static const sk_sp<SkRuntimeEffect> effect = [] {
        auto result = SkRuntimeEffect::MakeForShader(SkString(R"(
uniform shader image;
uniform float4 edges;
uniform float2 destination;
uniform float2 source;
uniform float2 ratio;
uniform float2 reach;

half4 main(float2 p) {
    float2 center = source + (p - destination) * ratio;
    float2 first = floor(center - reach + 0.5) + 0.5;
    float4 sum = float4(0);
    float total = 0;
    for (int row = 0; row < 4; ++row) {
        float y = first.y + 2 * float(row);
        float2 down = max(1 - abs(float2(y, y + 1) - center.y) / reach.y, 0);
        float height = down.x + down.y;
        if (height > 0) {
            float sampleY = y + down.y / height;
            for (int column = 0; column < 4; ++column) {
                float x = first.x + 2 * float(column);
                float2 across = max(1 - abs(float2(x, x + 1) - center.x) / reach.x, 0);
                float width = across.x + across.y;
                if (width > 0) {
                    float2 at = float2(x + across.y / width, sampleY);
                    sum += float4(image.eval(clamp(at, edges.xy, edges.zw))) * (width * height);
                    total += width * height;
                }
            }
        }
    }
    return half4(sum / total);
}
)"));
        SkASSERTF(result.effect, "shrink effect: %s", result.errorText.c_str());
        return result.effect;
    }();
    return *effect;
}

/// A shader of `image`'s `src` shrunk onto `dst`, its colors premultiplied like
/// the working space's, or null when it is not shrunk by more than a pixel
/// along either axis.
sk_sp<SkShader> shrunkImage(const Image::Impl &image, const SkRect &src, const SkRect &dst) {
    if (src.isEmpty() || dst.isEmpty()) return nullptr;
    if (src.width() - dst.width() <= 1 && src.height() - dst.height() <= 1) return nullptr;
    sk_sp<SkShader> pixels = image.image->makeShader(
        SkTileMode::kClamp, SkTileMode::kClamp, SkSamplingOptions(SkFilterMode::kLinear));
    if (!pixels) return nullptr;
    const float ratioX = src.width() / dst.width();
    const float ratioY = src.height() / dst.height();
    // A source narrower than a pixel has only its center to sample.
    const float insetX = std::min(0.5f, src.width() / 2);
    const float insetY = std::min(0.5f, src.height() / 2);
    const float uniforms[] = {
        src.left() + insetX, src.top() + insetY, src.right() - insetX, src.bottom() - insetY,
        dst.left(), dst.top(), src.left(), src.top(), ratioX, ratioY,
        SkTPin(ratioX, 1.0f, kMaximumShrink), SkTPin(ratioY, 1.0f, kMaximumShrink)};
    SkRuntimeEffect::ChildPtr children[] = {SkRuntimeEffect::ChildPtr(std::move(pixels))};
    return shrinkEffect().makeShader(
        SkData::MakeWithCopy(uniforms, sizeof(uniforms)), SkSpan(children));
}

/// Lower a façade `Paint` to an `SkPaint`, attaching the saturation color matrix
/// and Gaussian blur image filter when requested.
SkPaint toSkPaint(Paint paint) {
    SkPaint sk;
    sk.setColor(SkColor4f{paint.color.r, paint.color.g, paint.color.b, paint.color.a}, nullptr);
    sk.setAlphaf(SkTPin(paint.color.a * paint.alpha, 0.0f, 1.0f));
    sk.setBlendMode(toSkBlendMode(paint.blend));
    sk.setAntiAlias(paint.antialias);
    sk_sp<SkColorFilter> colorFilter;
    if (paint.saturation != 1.0f) {
        SkColorMatrix m;
        m.setSaturation(paint.saturation);
        colorFilter = SkColorFilters::Matrix(m);
    }
    if (paint.tintsImage) {
        // kSrcIn keeps the source alpha and replaces the colour, which recolours
        // a glyph-like icon by its shape. Composed *after* any saturation so a
        // desaturate-then-tint reads in that order rather than the reverse.
        sk_sp<SkColorFilter> tint = SkColorFilters::Blend(
            SkColor4f{paint.color.r, paint.color.g, paint.color.b, paint.color.a},
            nullptr, SkBlendMode::kSrcIn);
        colorFilter = colorFilter ? tint->makeComposed(std::move(colorFilter))
                                  : std::move(tint);
    }
    if (colorFilter) sk.setColorFilter(std::move(colorFilter));
    if (paint.blurSigma > 0.0f) {
        sk.setImageFilter(SkImageFilters::Blur(paint.blurSigma, paint.blurSigma, nullptr));
    }
    switch (paint.style) {
        case PaintStyle::fill: sk.setStyle(SkPaint::kFill_Style); break;
        case PaintStyle::stroke: sk.setStyle(SkPaint::kStroke_Style); break;
        case PaintStyle::strokeAndFill: sk.setStyle(SkPaint::kStrokeAndFill_Style); break;
    }
    if (paint.style != PaintStyle::fill) {
        sk.setStrokeWidth(paint.strokeWidth);
        sk.setStrokeMiter(paint.miter);
        switch (paint.strokeCap) {
            case StrokeCap::butt: sk.setStrokeCap(SkPaint::kButt_Cap); break;
            case StrokeCap::round: sk.setStrokeCap(SkPaint::kRound_Cap); break;
            case StrokeCap::square: sk.setStrokeCap(SkPaint::kSquare_Cap); break;
        }
        switch (paint.strokeJoin) {
            case StrokeJoin::miter: sk.setStrokeJoin(SkPaint::kMiter_Join); break;
            case StrokeJoin::round: sk.setStrokeJoin(SkPaint::kRound_Join); break;
            case StrokeJoin::bevel: sk.setStrokeJoin(SkPaint::kBevel_Join); break;
        }
    }
    return sk;
}

SkTileMode toSkTileMode(TileMode tile) {
    switch (tile) {
        case TileMode::clamp: return SkTileMode::kClamp;
        case TileMode::repeatTile: return SkTileMode::kRepeat;
        case TileMode::mirror: return SkTileMode::kMirror;
        case TileMode::decal: return SkTileMode::kDecal;
    }
    return SkTileMode::kClamp;
}

/// Shared validation + color conversion for the three gradient factories.
/// `stops` is optional; when supplied it must be one position per color, which
/// is also what `SkGradient::Colors` requires (it silently drops a mismatched
/// position span, so the check is enforced here where it can fail visibly).
bool gradientColors(
    std::span<const Color> colors, std::vector<SkColor4f> &out) {
    if (colors.size() < 2) return false;
    out.reserve(colors.size());
    for (const Color &color : colors) {
        out.push_back(SkColor4f{color.r, color.g, color.b, color.a});
    }
    return true;
}

SkGradient makeSkGradient(
    const std::vector<SkColor4f> &colors, std::span<const float> stops, TileMode tile) {
    SkSpan<const SkColor4f> colorSpan(colors.data(), colors.size());
    if (!stops.empty()) {
        return SkGradient(
            SkGradient::Colors(
                colorSpan, SkSpan<const float>(stops.data(), stops.size()), toSkTileMode(tile)),
            SkGradient::Interpolation{});
    }
    return SkGradient(
        SkGradient::Colors(colorSpan, toSkTileMode(tile)), SkGradient::Interpolation{});
}

}  // namespace

bool setPaintBlend(Paint &paint, int32_t raw) noexcept {
    switch (raw) {
        case 0: paint.blend = BlendMode::srcOver; return true;
        case 1: paint.blend = BlendMode::src; return true;
        case 2: paint.blend = BlendMode::multiply; return true;
        case 3: paint.blend = BlendMode::screen; return true;
        case 4: paint.blend = BlendMode::plus; return true;
        case 5: paint.blend = BlendMode::overlay; return true;
        case 6: paint.blend = BlendMode::dstIn; return true;
        case 7: paint.blend = BlendMode::dstOut; return true;
        default: return false;
    }
}

bool setPaintStyle(Paint &paint, int32_t raw) noexcept {
    switch (raw) {
        case 0: paint.style = PaintStyle::fill; return true;
        case 1: paint.style = PaintStyle::stroke; return true;
        case 2: paint.style = PaintStyle::strokeAndFill; return true;
        default: return false;
    }
}

bool setPaintStrokeCap(Paint &paint, int32_t raw) noexcept {
    switch (raw) {
        case 0: paint.strokeCap = StrokeCap::butt; return true;
        case 1: paint.strokeCap = StrokeCap::round; return true;
        case 2: paint.strokeCap = StrokeCap::square; return true;
        default: return false;
    }
}

bool setPaintStrokeJoin(Paint &paint, int32_t raw) noexcept {
    switch (raw) {
        case 0: paint.strokeJoin = StrokeJoin::miter; return true;
        case 1: paint.strokeJoin = StrokeJoin::round; return true;
        case 2: paint.strokeJoin = StrokeJoin::bevel; return true;
        default: return false;
    }
}

struct Shader::Impl {
    sk_sp<SkShader> shader;
};

struct Path::Impl {
    SkPath path;
};

struct RuntimeEffect::Impl {
    sk_sp<SkRuntimeEffect> effect;
};

struct RuntimeChildren::Impl {
    std::vector<sk_sp<SkShader>> shaders;
    // The images' owners, which keep their contexts alive while bound.
    std::vector<std::shared_ptr<void>> owners;
    bool valid = true;
};

// MARK: - Shader

Shader::Shader(std::shared_ptr<Impl> impl) noexcept : impl_(std::move(impl)) {}
bool Shader::isValid() const noexcept { return impl_ && impl_->shader != nullptr; }

// MARK: - Path

Path::Path(std::shared_ptr<Impl> impl) noexcept : impl_(std::move(impl)) {}
bool Path::isValid() const noexcept { return impl_ != nullptr; }

Path makePath(
    std::span<const uint8_t> verbs [[clang::noescape]],
    std::span<const float> points [[clang::noescape]], bool evenOdd) noexcept {
    return interopOr(Path(nullptr), [&] {

    SkPathBuilder builder;
    builder.setFillType(evenOdd ? SkPathFillType::kEvenOdd : SkPathFillType::kWinding);

    size_t f = 0;  // cursor into the flat float array
    // Each verb consumes a fixed number of floats; running past the supplied
    // points means the encoding is malformed, so fail rather than emit partial
    // geometry that would silently render wrong.
    auto take = [&](size_t floats) -> const float * {
        if (f + floats > points.size()) return nullptr;
        const float *p = points.data() + f;
        f += floats;
        return p;
    };

    for (uint8_t verb : verbs) {
        switch (static_cast<PathVerb>(verb)) {
            case PathVerb::move: {
                const float *p = take(2);
                if (!p) return Path(nullptr);
                builder.moveTo(p[0], p[1]);
                break;
            }
            case PathVerb::line: {
                const float *p = take(2);
                if (!p) return Path(nullptr);
                builder.lineTo(p[0], p[1]);
                break;
            }
            case PathVerb::quad: {
                const float *p = take(4);
                if (!p) return Path(nullptr);
                builder.quadTo(p[0], p[1], p[2], p[3]);
                break;
            }
            case PathVerb::cubic: {
                const float *p = take(6);
                if (!p) return Path(nullptr);
                builder.cubicTo(p[0], p[1], p[2], p[3], p[4], p[5]);
                break;
            }
            case PathVerb::arcTo: {
                const float *p = take(6);
                if (!p) return Path(nullptr);
                const SkRect oval = SkRect::MakeXYWH(p[0], p[1], p[2], p[3]);
                // A full sweep is emitted as two connected half-arcs. `arcTo`
                // degenerates at 360 degrees, while `addOval` discards the
                // authored start angle and therefore changes the current point
                // seen by a following segment.
                if (std::abs(p[5]) >= 360.0f) {
                    const float halfSweep = p[5] < 0 ? -180.0f : 180.0f;
                    builder.arcTo(oval, p[4], halfSweep, /*forceMoveTo=*/false);
                    builder.arcTo(
                        oval, p[4] + halfSweep, halfSweep,
                        /*forceMoveTo=*/false);
                } else {
                    builder.arcTo(oval, p[4], p[5], /*forceMoveTo=*/false);
                }
                break;
            }
            case PathVerb::close:
                builder.close();
                break;
            default:
                return Path(nullptr);  // unknown verb: malformed encoding
        }
    }

    auto impl = std::make_shared<Path::Impl>();
    impl->path = builder.detach();
    return Path(std::move(impl));
    });
}

// MARK: - Gradients

Shader makeLinearGradient(
    float x0, float y0, float x1, float y1,
    std::span<const Color> colors [[clang::noescape]],
    std::span<const float> stops [[clang::noescape]], TileMode tile) noexcept {
    return interopOr(Shader(nullptr), [&] {
        std::vector<SkColor4f> cs;
        if (!gradientColors(colors, cs) || (!stops.empty() && stops.size() != colors.size())) {
            return Shader(nullptr);
        }
        const SkPoint pts[2] = {{x0, y0}, {x1, y1}};
        auto impl = std::make_shared<Shader::Impl>();
        impl->shader = SkShaders::LinearGradient(pts, makeSkGradient(cs, stops, tile));
        if (!impl->shader) return Shader(nullptr);
        return Shader(std::move(impl));
    });
}

Shader makeRadialGradient(
    float centerX, float centerY, float radius,
    std::span<const Color> colors [[clang::noescape]],
    std::span<const float> stops [[clang::noescape]], TileMode tile) noexcept {
    return interopOr(Shader(nullptr), [&] {
        std::vector<SkColor4f> cs;
        if (!gradientColors(colors, cs) || (!stops.empty() && stops.size() != colors.size())) {
            return Shader(nullptr);
        }
        if (!(radius > 0)) return Shader(nullptr);
        auto impl = std::make_shared<Shader::Impl>();
        impl->shader = SkShaders::RadialGradient(
            SkPoint{centerX, centerY}, radius, makeSkGradient(cs, stops, tile));
        if (!impl->shader) return Shader(nullptr);
        return Shader(std::move(impl));
    });
}

Shader makeSweepGradient(
    float centerX, float centerY, float startAngle, float endAngle,
    std::span<const Color> colors [[clang::noescape]],
    std::span<const float> stops [[clang::noescape]], TileMode tile) noexcept {
    return interopOr(Shader(nullptr), [&] {
        std::vector<SkColor4f> cs;
        if (!gradientColors(colors, cs) || (!stops.empty() && stops.size() != colors.size())) {
            return Shader(nullptr);
        }
        // SkShaders::SweepGradient returns null unless startAngle < endAngle.
        if (!(startAngle < endAngle)) return Shader(nullptr);
        auto impl = std::make_shared<Shader::Impl>();
        impl->shader = SkShaders::SweepGradient(
            SkPoint{centerX, centerY}, startAngle, endAngle,
            makeSkGradient(cs, stops, tile));
        if (!impl->shader) return Shader(nullptr);
        return Shader(std::move(impl));
    });
}

// MARK: - RuntimeEffect

RuntimeEffect::RuntimeEffect(std::shared_ptr<Impl> impl) noexcept : impl_(std::move(impl)) {}
bool RuntimeEffect::isValid() const noexcept { return impl_ && impl_->effect != nullptr; }

RuntimeEffect makeRuntimeEffect(
    std::span<const uint8_t> sksl [[clang::noescape]]) noexcept {
    return interopOr(RuntimeEffect(nullptr), [&] {
        const auto *source = reinterpret_cast<const char *>(sksl.data());
        auto result = SkRuntimeEffect::MakeForShader(
            sksl.empty() ? SkString() : SkString(source, sksl.size()));
        if (!result.effect) {
            std::fprintf(stderr, "SkSL shader: %s\n", result.errorText.c_str());
            return RuntimeEffect(nullptr);
        }
        auto impl = std::make_shared<RuntimeEffect::Impl>();
        impl->effect = result.effect;
        return RuntimeEffect(std::move(impl));
    });
}

namespace {
sk_sp<SkData> uniformDataFor(
    const SkRuntimeEffect &effect, std::span<const float> uniforms) {
    sk_sp<SkData> data;
    if (!uniforms.empty()) {
        data = SkData::MakeWithCopy(uniforms.data(), uniforms.size_bytes());
    } else {
        data = SkData::MakeEmpty();
    }
    if (data->size() != effect.uniformSize()) {
        std::fprintf(stderr, "SkSL expected %zu uniform bytes, received %zu\n",
                     effect.uniformSize(), data->size());
        return nullptr;
    }
    return data;
}
}  // namespace

Shader RuntimeEffect::makeShader(
    std::span<const float> uniforms [[clang::noescape]]) const noexcept {
    return interopOr(Shader(nullptr), [&] {
        if (!isValid()) return Shader(nullptr);
        if (!impl_->effect->children().empty()) {
            std::fprintf(stderr, "SkSL requires child effects for this shader\n");
            return Shader(nullptr);
        }
        sk_sp<SkData> data = uniformDataFor(*impl_->effect, uniforms);
        if (!data) return Shader(nullptr);
        auto impl = std::make_shared<Shader::Impl>();
        impl->shader = impl_->effect->makeShader(std::move(data), {});
        if (!impl->shader) return Shader(nullptr);
        return Shader(std::move(impl));
    });
}

Shader RuntimeEffect::makeShaderWithImage(
    std::span<const float> uniforms [[clang::noescape]],
    const Image &child) const noexcept {
    return interopOr(Shader(nullptr), [&] {
        if (!isValid()) return Shader(nullptr);
        Image::Impl *childImpl = GraphiteInternalAccess::get(child);
        if (childImpl == nullptr || childImpl->image == nullptr) return Shader(nullptr);
        if (impl_->effect->children().size() != 1) return Shader(nullptr);
        sk_sp<SkData> data = uniformDataFor(*impl_->effect, uniforms);
        if (!data) return Shader(nullptr);
        sk_sp<SkShader> childShader = childImpl->image->makeShader(
            SkTileMode::kClamp, SkTileMode::kClamp, SkSamplingOptions(SkFilterMode::kLinear));
        if (!childShader) return Shader(nullptr);
        SkRuntimeEffect::ChildPtr children[] = {SkRuntimeEffect::ChildPtr(childShader)};
        auto impl = std::make_shared<Shader::Impl>();
        impl->shader = impl_->effect->makeShader(std::move(data), SkSpan(children));
        if (!impl->shader) return Shader(nullptr);
        return Shader(std::move(impl));
    });
}

RuntimeChildren::RuntimeChildren() noexcept : impl_(std::make_shared<Impl>()) {}

void RuntimeChildren::addImage(const Image &image, bool linear, bool repeat) noexcept {
    interopOr(0, [&] {
        Image::Impl *source = GraphiteInternalAccess::get(image);
        if (source == nullptr || source->image == nullptr) {
            impl_->valid = false;
            return 0;
        }
        const SkTileMode tile = repeat ? SkTileMode::kRepeat : SkTileMode::kClamp;
        sk_sp<SkShader> shader = source->image->makeShader(
            tile, tile, SkSamplingOptions(linear ? SkFilterMode::kLinear : SkFilterMode::kNearest));
        if (!shader) {
            impl_->valid = false;
            return 0;
        }
        impl_->shaders.push_back(std::move(shader));
        impl_->owners.push_back(source->owner);
        return 0;
    });
}

Shader RuntimeEffect::makeShaderWithChildren(
    std::span<const float> uniforms [[clang::noescape]],
    const RuntimeChildren &children) const noexcept {
    return interopOr(Shader(nullptr), [&] {
        if (!isValid()) return Shader(nullptr);
        RuntimeChildren::Impl *bound = GraphiteInternalAccess::get(children);
        if (bound == nullptr || !bound->valid
            || impl_->effect->children().size() != bound->shaders.size()) {
            return Shader(nullptr);
        }
        sk_sp<SkData> data = uniformDataFor(*impl_->effect, uniforms);
        if (!data) return Shader(nullptr);
        std::vector<SkRuntimeEffect::ChildPtr> pointers;
        pointers.reserve(bound->shaders.size());
        for (const auto &shader : bound->shaders) pointers.emplace_back(shader);
        auto impl = std::make_shared<Shader::Impl>();
        impl->shader = impl_->effect->makeShader(std::move(data), SkSpan(pointers));
        if (!impl->shader) return Shader(nullptr);
        return Shader(std::move(impl));
    });
}

Shader makeRuntimeShader(
    std::span<const uint8_t> sksl [[clang::noescape]],
    std::span<const float> uniforms [[clang::noescape]]) noexcept {
    return makeRuntimeEffect(sksl).makeShader(uniforms);
}

// MARK: - Canvas

Canvas::Canvas(std::shared_ptr<Impl> impl) noexcept : impl_(std::move(impl)) {}
bool Canvas::isValid() const noexcept { return impl_ && impl_->canvas != nullptr; }

void Canvas::clear(Color color) const noexcept {
    interopVoid([&] {
        if (!isValid()) return;
        SkPaint paint;
        paint.setColor(SkColor4f{color.r, color.g, color.b, color.a}, nullptr);
        paint.setBlendMode(SkBlendMode::kSrc);
        impl_->canvas->drawPaint(paint);
    });
}

// --- Save / clip stack ---

void Canvas::save() const noexcept {
    interopVoid([&] {
        if (!isValid()) return;
        impl_->canvas->save();
    });
}

void Canvas::restore() const noexcept {
    interopVoid([&] {
        if (!isValid()) return;
        impl_->canvas->restore();
    });
}

void Canvas::clipRect(RectF rect, bool antialias) const noexcept {
    interopVoid([&] {
        if (!isValid()) return;
        impl_->canvas->clipRect(
            SkRect::MakeXYWH(rect.x, rect.y, rect.width, rect.height), antialias);
    });
}

void Canvas::blurBackdrop(float sigma, float opacity) const noexcept {
    interopVoid([&] {
        if (!isValid() || !(sigma > 0) || !std::isfinite(sigma) || !(opacity > 0)) return;
        SkAutoCanvasRestore restore(impl_->canvas, false);
        auto filter = SkImageFilters::Blur(sigma, sigma, nullptr);
        SkPaint paint;
        paint.setAlphaf(std::min(opacity, 1.f));
        impl_->canvas->saveLayer(SkCanvas::SaveLayerRec(nullptr, &paint, filter.get(), 0));
    });
}

void Canvas::clipRRect(RectF rect, RRectRadii radii, bool antialias) const noexcept {
    interopVoid([&] {
        if (!isValid()) return;
        impl_->canvas->clipRRect(toSkRRect(rect, radii), antialias);
    });
}

// --- Draws (Paint-carrying) ---

void Canvas::drawRect(RectF rect, Paint paint) const noexcept {
    interopVoid([&] {
        if (!isValid()) return;
        impl_->canvas->drawRect(
            SkRect::MakeXYWH(rect.x, rect.y, rect.width, rect.height), toSkPaint(paint));
    });
}

void Canvas::drawRRect(RectF rect, RRectRadii radii, Paint paint) const noexcept {
    interopVoid([&] {
        if (!isValid()) return;
        impl_->canvas->drawRRect(toSkRRect(rect, radii), toSkPaint(paint));
    });
}

void Canvas::drawStyledRRect(StyledRRect style, float alpha) const noexcept {
    interopVoid([&] {
    if (!isValid() || style.rect.width <= 0 || style.rect.height <= 0 || alpha <= 0) return;

    const SkRect outerRect = SkRect::MakeXYWH(
        style.rect.x, style.rect.y, style.rect.width, style.rect.height);
    const SkRRect outer = toSkRRect(style.rect, style.radii);
    SkPaint background;
    background.setAntiAlias(true);
    background.setColor4f(SkColor4f{style.background.r, style.background.g,
                                    style.background.b, style.background.a}, nullptr);
    background.setAlphaf(SkTPin(style.background.a * alpha, 0.0f, 1.0f));
    impl_->canvas->drawRRect(outer, background);

    const float top = SkTPin(style.borderTopWidth, 0.0f, style.rect.height);
    const float right = SkTPin(style.borderRightWidth, 0.0f, style.rect.width);
    const float bottom = SkTPin(style.borderBottomWidth, 0.0f, style.rect.height);
    const float left = SkTPin(style.borderLeftWidth, 0.0f, style.rect.width);
    if (top <= 0 && right <= 0 && bottom <= 0 && left <= 0) return;

    const SkRect innerRect = SkRect::MakeLTRB(
        outerRect.left() + left, outerRect.top() + top,
        std::max(outerRect.left() + left, outerRect.right() - right),
        std::max(outerRect.top() + top, outerRect.bottom() - bottom));
    // Corners that overlap shrink together, as the background's did.
    const RRectRadii radii{
        outer.radii(SkRRect::kUpperLeft_Corner).x(), outer.radii(SkRRect::kUpperRight_Corner).x(),
        outer.radii(SkRRect::kLowerRight_Corner).x(), outer.radii(SkRRect::kLowerLeft_Corner).x()};
    const RRectRadii innerRadii{
        std::max(0.0f, radii.topLeft - std::max(top, left)),
        std::max(0.0f, radii.topRight - std::max(top, right)),
        std::max(0.0f, radii.bottomRight - std::max(bottom, right)),
        std::max(0.0f, radii.bottomLeft - std::max(bottom, left))};

    // The border is one analytic draw: no difference clip and no paths, so
    // the pass it lands in stays single-sampled.
    SkScalar scales[2] = {1, 1};
    const SkMatrix toDevice = impl_->canvas->getLocalToDeviceAs3x3();
    if (!toDevice.getMinMaxScales(scales)) scales[0] = scales[1] = 1;
    const float pixelScale = std::max(scales[1], 1e-3f);
    auto premultiplied = [&](Color color) {
        const float a = SkTPin(color.a * alpha, 0.0f, 1.0f);
        return std::array<float, 4>{color.r * a, color.g * a, color.b * a, a};
    };
    const std::array<std::array<float, 4>, 4> colors = {
        premultiplied(top > 0 ? style.borderTopColor : Color{}),
        premultiplied(right > 0 ? style.borderRightColor : Color{}),
        premultiplied(bottom > 0 ? style.borderBottomColor : Color{}),
        premultiplied(left > 0 ? style.borderLeftColor : Color{})};
    const float uniforms[] = {
        outerRect.left(), outerRect.top(), outerRect.right(), outerRect.bottom(),
        radii.topLeft, radii.topRight, radii.bottomRight, radii.bottomLeft,
        innerRect.left(), innerRect.top(), innerRect.right(), innerRect.bottom(),
        innerRadii.topLeft, innerRadii.topRight, innerRadii.bottomRight, innerRadii.bottomLeft,
        top, right, bottom, left,
        colors[0][0], colors[0][1], colors[0][2], colors[0][3],
        colors[1][0], colors[1][1], colors[1][2], colors[1][3],
        colors[2][0], colors[2][1], colors[2][2], colors[2][3],
        colors[3][0], colors[3][1], colors[3][2], colors[3][3],
        pixelScale, innerRect.isEmpty() ? 0.0f : 1.0f};
    const SkRuntimeEffect &effect = borderEffect();
    SkPaint border;
    border.setShader(effect.makeShader(
        SkData::MakeWithCopy(uniforms, sizeof(uniforms)), nullptr, 0, nullptr));
    border.setBlendMode(SkBlendMode::kSrcOver);
    impl_->canvas->drawRect(outerRect, border);
    });
}

void Canvas::drawBlurredRRect(BlurredRRect shape, RectF area) const noexcept {
    interopVoid([&] {
    if (!isValid() || shape.rect.width <= 0 || shape.rect.height <= 0) return;
    if (shape.deviationX <= 0 || shape.deviationY <= 0) return;
    if (shape.radiusScaleX <= 0 || shape.radiusScaleY <= 0) return;
    const float alpha = SkTPin(shape.color.a, 0.0f, 1.0f);
    if (alpha <= 0) return;
    // Corners that overlap shrink together, in the units they are given in.
    const SkRRect fitted = toSkRRect(
        RectF{0, 0, shape.rect.width / shape.radiusScaleX,
              shape.rect.height / shape.radiusScaleY},
        shape.radii);
    const float uniforms[] = {
        shape.rect.x, shape.rect.y, shape.rect.x + shape.rect.width,
        shape.rect.y + shape.rect.height,
        fitted.radii(SkRRect::kUpperLeft_Corner).x(),
        fitted.radii(SkRRect::kUpperRight_Corner).x(),
        fitted.radii(SkRRect::kLowerRight_Corner).x(),
        fitted.radii(SkRRect::kLowerLeft_Corner).x(),
        1 / shape.deviationX, 1 / shape.deviationY,
        shape.radiusScaleX / shape.deviationX, shape.radiusScaleY / shape.deviationY,
        shape.color.r * alpha, shape.color.g * alpha, shape.color.b * alpha, alpha};
    SkPaint paint;
    paint.setShader(shadowEffect().makeShader(
        SkData::MakeWithCopy(uniforms, sizeof(uniforms)), nullptr, 0, nullptr));
    paint.setBlendMode(SkBlendMode::kSrcOver);
    impl_->canvas->drawRect(SkRect::MakeXYWH(area.x, area.y, area.width, area.height), paint);
    });
}

void Canvas::drawImageRect(
    const Image &image, RectF src, RectF dst, Paint paint) const noexcept {
    interopVoid([&] {
        if (isValid()) impl_->drawImage(image, &src, dst, paint);
    });
}

void Canvas::drawImage(const Image &image, RectF dst, Paint paint) const noexcept {
    interopVoid([&] {
        if (isValid()) impl_->drawImage(image, nullptr, dst, paint);
    });
}

void Canvas::Impl::drawImage(
    const Image &image, const RectF *src, RectF dst, const Paint &paint) const {
    if (src != nullptr && !(src->width > 0 && src->height > 0)) return;
    Image::Impl *im = GraphiteInternalAccess::get(image);
    if (im == nullptr || im->image == nullptr) return;
    SkPaint sk = toSkPaint(paint);
    // The fill color is irrelevant for an image draw; carry only alpha/blend/filters.
    sk.setColor(SkColors::kTransparent);
    sk.setAlphaf(SkTPin(paint.alpha, 0.0f, 1.0f));
    const SkRect srcRect = src ? SkRect::MakeXYWH(src->x, src->y, src->width, src->height)
                               : SkRect::Make(im->image->dimensions());
    const SkRect dstRect = SkRect::MakeXYWH(dst.x, dst.y, dst.width, dst.height);
    const SkSamplingOptions sampling(
        paint.nearestImage ? SkFilterMode::kNearest : SkFilterMode::kLinear);
    const bool hasGainmap = im->gainmap && gainmapApplies(im->gainmapInfo, headroom);
    if (paint.averagesWhenShrunk && !paint.nearestImage && !hasGainmap) {
        if (sk_sp<SkShader> shrunk = shrunkImage(*im, srcRect, dstRect)) {
            sk.setShader(std::move(shrunk));
            canvas->drawRect(dstRect, sk);
            return;
        }
    }
    if (hasGainmap) {
        const float sx = static_cast<float>(im->gainmap->width()) / im->image->width();
        const float sy = static_cast<float>(im->gainmap->height()) / im->image->height();
        const SkRect gainmapRect = SkRect::MakeXYWH(
            srcRect.x() * sx, srcRect.y() * sy, srcRect.width() * sx, srcRect.height() * sy);
        sk.setShader(SkGainmapShader::Make(
            im->image, srcRect, sampling, im->gainmap, gainmapRect, sampling,
            im->gainmapInfo, dstRect, headroom));
        canvas->drawRect(dstRect, sk);
        return;
    }
    if (src != nullptr) {
        canvas->drawImageRect(
            im->image, srcRect, dstRect, sampling, &sk,
            SkCanvas::kStrict_SrcRectConstraint);
    } else {
        canvas->drawImageRect(im->image, dstRect, sampling, &sk);
    }
}

void Canvas::drawShaderRect(RectF rect, const Shader &shader, Paint paint) const noexcept {
    interopVoid([&] {
    if (!isValid()) return;
    Shader::Impl *sh = GraphiteInternalAccess::get(shader);
    if (sh == nullptr || sh->shader == nullptr) return;
    SkPaint sk = toSkPaint(paint);
    sk.setShader(sh->shader);
    impl_->canvas->drawRect(
        SkRect::MakeXYWH(rect.x, rect.y, rect.width, rect.height), sk);
    });
}

void Canvas::drawPath(const Path &path, Paint paint) const noexcept {
    interopVoid([&] {
    if (!isValid()) return;
    Path::Impl *p = GraphiteInternalAccess::get(path);
    if (p == nullptr) return;
    impl_->canvas->drawPath(p->path, toSkPaint(paint));
    });
}

void Canvas::drawPathWithShader(
    const Path &path, const Shader &shader, Paint paint) const noexcept {
    interopVoid([&] {
    if (!isValid()) return;
    Path::Impl *p = GraphiteInternalAccess::get(path);
    Shader::Impl *sh = GraphiteInternalAccess::get(shader);
    if (p == nullptr || sh == nullptr || sh->shader == nullptr) return;
    SkPaint sk = toSkPaint(paint);
    sk.setShader(sh->shader);
    impl_->canvas->drawPath(p->path, sk);
    });
}

void Canvas::clipPath(const Path &path, bool antialias) const noexcept {
    interopVoid([&] {
    if (!isValid()) return;
    Path::Impl *p = GraphiteInternalAccess::get(path);
    if (p == nullptr) return;
    impl_->canvas->clipPath(p->path, SkClipOp::kIntersect, antialias);
    });
}

void Canvas::clipPathTransformed(
    const Path &path,
    std::span<const float> matrix [[clang::noescape]],
    bool antialias) const noexcept {
    interopVoid([&] {
    if (!isValid() || matrix.size() != 9) return;
    Path::Impl *p = GraphiteInternalAccess::get(path);
    if (p == nullptr) return;
    const SkMatrix transform = SkMatrix::MakeAll(
        matrix[0], matrix[1], matrix[2],
        matrix[3], matrix[4], matrix[5],
        matrix[6], matrix[7], matrix[8]);
    const SkPath mapped = p->path.makeTransform(transform);
    impl_->canvas->clipPath(mapped, SkClipOp::kIntersect, antialias);
    });
}

void Canvas::concat(
    std::span<const float> matrix [[clang::noescape]]) const noexcept {
    interopVoid([&] {
        if (!isValid() || matrix.size() != 9) return;
        impl_->canvas->concat(SkMatrix::MakeAll(
            matrix[0], matrix[1], matrix[2], matrix[3], matrix[4],
            matrix[5], matrix[6], matrix[7], matrix[8]));
    });
}

TextLayoutBorrowInstallStatus installTextLayoutBorrow(
    TextLayoutBorrow borrow) noexcept {
    if (borrow == nullptr) {
        return TextLayoutBorrowInstallStatus::missingProvider;
    }
    TextLayoutBorrow expected = nullptr;
    if (g_textLayoutBorrow.compare_exchange_strong(
            expected,
            borrow,
            std::memory_order_release,
            std::memory_order_acquire)) {
        return TextLayoutBorrowInstallStatus::installed;
    }
    return expected == borrow
        ? TextLayoutBorrowInstallStatus::alreadyInstalled
        : TextLayoutBorrowInstallStatus::conflictingProvider;
}

bool hasTextLayoutBorrow() noexcept {
    return g_textLayoutBorrow.load(std::memory_order_acquire) != nullptr;
}

extern "C" bool bitmeadow_skia_install_text_layout_borrow(
    TextLayoutBorrow borrow) noexcept {
    const TextLayoutBorrowInstallStatus status =
        installTextLayoutBorrow(borrow);
    return status == TextLayoutBorrowInstallStatus::installed
        || status
            == TextLayoutBorrowInstallStatus::alreadyInstalled;
}

extern "C" uint8_t
bitmeadow_skia_install_text_layout_borrow_status(
    TextLayoutBorrow borrow) noexcept {
    return static_cast<uint8_t>(
        installTextLayoutBorrow(borrow));
}

extern "C" bool bitmeadow_skia_borrow_text_layout(
    uint64_t handle,
    void *bodyContext,
    TextLayoutBorrowBody body) noexcept {
    return interopOr(false, [&] {
        TextLayoutBorrow borrow =
            g_textLayoutBorrow.load(std::memory_order_acquire);
        return borrow != nullptr
            && body != nullptr
            && borrow(handle, bodyContext, body);
    });
}

struct LabelRun::Impl {
    std::vector<SkFont> fonts;
    std::vector<uint8_t> fontIndices;
    SkPaint paint;
    float scale;
    float width;
    std::vector<PositionedGlyph> glyphs;
    std::vector<SkPoint> positions;
};

namespace {
bool readGlyphs(LabelRun::Impl& out, const SkTextBlob* blob, const SkPaint& paint) {
    if (paint.getStyle() != SkPaint::kFill_Style || !paint.isSrcOver() ||
            paint.getShader() || paint.getMaskFilter() || paint.getColorFilter() ||
            paint.getPathEffect() || paint.getImageFilter()) return false;
    SkTextBlob::Iter iter(*blob);
    SkTextBlob::Iter::ExperimentalRun run;
    int remaining = 64;
    out.paint = paint;
    while (iter.experimentalNext(&run)) {
        if (run.count < 1 || run.count > remaining) return false;
        remaining -= run.count;
        const auto& font = run.font;
        if (!font.getTypeface() || font.getScaleX() != 1 || font.getSkewX() != 0 ||
            !(font.getSize() > 0 && font.getSize() * out.scale <= 96)) return false;
        const uint32_t flags = uint32_t(font.getEdging()) | (uint32_t(font.getHinting()) << 2)
            | (font.isForceAutoHinting() << 4) | (font.isEmbeddedBitmaps() << 5)
            | (font.isSubpixel() << 6) | (font.isLinearMetrics() << 7)
            | (font.isEmbolden() << 8) | (font.isBaselineSnap() << 9)
            | (paint.isAntiAlias() << 10) | (paint.isDither() << 11);
        out.fonts.push_back(font);
        auto scaled = font;
        scaled.setSize(font.getSize() * out.scale);
        std::array<SkRect, 64> bounds;
        const auto n = static_cast<size_t>(run.count);
        scaled.getBounds({run.glyphs, n}, {bounds.data(), n}, &paint);
        for (size_t i = 0; i < n; ++i) {
            const auto position = run.positions[i];
            const float px = position.x() * out.scale, py = position.y() * out.scale;
            const auto box = bounds[i];
            if (!(std::abs(px) <= 16384 && std::abs(py) <= 16384) ||
                !box.isFinite() || box.width() > 128 || box.height() > 128 ||
                std::abs(box.left()) > 256 || std::abs(box.top()) > 256) {
                return false;
            }
            if (box.isEmpty()) continue;
            // Skia's direct masks round horizontal positions before splitting
            // integer placement from the two subpixel bits. Round the slot
            // origin with the key so the last phase can carry into the next
            // pixel. Draw at the original shaped position.
            const float x = font.isSubpixel() ? std::floor(px * 4 + 0.5f) * 0.25f
                                               : std::floor(px + 0.5f);
            const auto area = box.makeOffset(x, py).makeOutset(2, 2).roundOut();
            out.positions.push_back(position);
            out.fontIndices.push_back(static_cast<uint8_t>(out.fonts.size() - 1));
            out.glyphs.push_back({
                font.getTypeface()->uniqueID(), flags, run.glyphs[i],
                font.getSize(), x - std::floor(x), py - std::floor(py),
                area.left(), area.top(), area.width(), area.height()});
        }
    }

    return true;
}

void readLabel(uintptr_t, uintptr_t glyphs, uintptr_t paint, float width, void* context) noexcept {
    auto& result = *static_cast<LabelRun::Impl*>(context);
    if (!glyphs || !(width > 0) || result.width / width != result.scale) return;
    if (!interopOr(false, [&] {
        return readGlyphs(result, reinterpret_cast<const SkTextBlob*>(glyphs),
                          *reinterpret_cast<const SkPaint*>(paint));
    })) result.glyphs.clear();
}
} // namespace

LabelRun::LabelRun(uint64_t layout, float width, float scale) noexcept {
    interopVoid([&] {
        auto result = std::make_shared<Impl>();
        result->width = width;
        result->scale = scale;
        if (bitmeadow_skia_borrow_text_layout(layout, result.get(), &readLabel) &&
            !result->glyphs.empty()) impl_ = std::move(result);
    });
}

int32_t LabelRun::count() const noexcept {
    return impl_ ? static_cast<int32_t>(impl_->glyphs.size()) : 0;
}

PositionedGlyph LabelRun::at(int32_t index) const noexcept {
    return index >= 0 && index < count() ? impl_->glyphs[index] : PositionedGlyph{};
}

bool LabelRun::inkRows(int32_t index, Color color,
                       std::span<uint8_t> rows [[clang::noescape]]) const noexcept {
    const auto slot = at(index);
    if (slot.width <= 0 || slot.width > 255 || slot.height <= 0 ||
        rows.size() != static_cast<size_t>(slot.height * 2)) return false;
    return interopOr(false, [&] {
        // Measure once per new slot without a device readback. Use the
        // same integer translation and paint as the atlas writer.
        std::vector<uint32_t> pixels(slot.width * slot.height);
        auto surface = makeRasterSurface(pixels.data(), slot.width, slot.height, slot.width * 4);
        if (!surface.isValid() || !surface.getCanvas().drawGlyph(*this, index, 0, 0, color))
            return false;
        for (int y = 0; y < slot.height; ++y) {
            int left = slot.width, right = 0;
            for (int x = 0; x < slot.width; ++x) {
                if (!pixels[y * slot.width + x]) continue;
                if (!x || !y || x == slot.width - 1 || y == slot.height - 1) return false;
                left = std::min(left, x);
                right = x + 1;
            }
            rows[2 * y] = static_cast<uint8_t>(left);
            rows[2 * y + 1] = static_cast<uint8_t>(right);
        }
        return true;
    });
}

bool Canvas::drawGlyph(const LabelRun &run, int32_t index, int32_t x, int32_t y,
                       Color color) const noexcept {
    if (!isValid() || index < 0 || index >= run.count()) return false;
    return interopOr(false, [&] {
        auto& data = *run.impl_;
        const auto& slot = data.glyphs[index];
        const SkGlyphID glyph = slot.glyph;
        auto paint = data.paint;
        paint.setColor(SkColor4f{color.r, color.g, color.b, color.a}, nullptr);
        auto* canvas = impl_->canvas;
        SkAutoCanvasRestore saved(canvas, true);
        canvas->clipIRect(SkIRect::MakeXYWH(x, y, slot.width, slot.height));
        canvas->translate(x - slot.x, y - slot.y);
        canvas->scale(data.scale, data.scale);
        canvas->drawGlyphs({&glyph, 1}, {&data.positions[index], 1}, {0, 0},
                           data.fonts[data.fontIndices[index]], paint);
        return true;
    });
}

namespace {
// Only plain, single-foreground runs use this filter.
class ForegroundPainter final : public SkPaintFilterCanvas {
public:
    ForegroundPainter(SkCanvas *canvas, Color color)
        : SkPaintFilterCanvas(canvas), target_(canvas), color_{color.r, color.g, color.b, color.a} {}

    void onDrawTextBlob(const SkTextBlob* blob, SkScalar x, SkScalar y,
                        const SkPaint& original) override {
        // The same positioned blob can be replayed in many foregrounds.
        // Submit the recorded positions with the current foreground just
        // as the atlas does, without reusing a prior blob's coverage.
        auto paint = original;
        paint.setColor(color_, nullptr);
        SkTextBlob::Iter runs(*blob);
        SkTextBlob::Iter::ExperimentalRun run;
        while (runs.experimentalNext(&run)) {
            const auto n = static_cast<size_t>(run.count);
            target_->drawGlyphs({run.glyphs, n}, {run.positions, n}, {x, y}, run.font, paint);
        }
    }

    bool onFilter(SkPaint& paint) const override {
        paint.setColor(color_, nullptr);
        return true;
    }

private:
    SkCanvas* target_;
    SkColor4f color_;
};

struct TextLayoutPaintContext final {
    SkCanvas *canvas;
    RectF dst;
    Color color;
    bool overrideForeground;
    float groupOpacity;
};

void paintBorrowedTextLayout(
    uintptr_t borrowedPicture,
    uintptr_t borrowedGlyphs, uintptr_t borrowedPaint,
    float layoutWidth,
    void *rawContext) noexcept {
    interopVoid([&] {
    auto *picture = reinterpret_cast<const SkPicture *>(borrowedPicture);
    auto *context =
        static_cast<TextLayoutPaintContext *>(rawContext);
    auto *glyphs = reinterpret_cast<const SkTextBlob *>(borrowedGlyphs);
    if ((!picture && !glyphs) || context == nullptr) {
        return;
    }

    const float scale =
        (layoutWidth > 0.0f && context->dst.width > 0.0f)
        ? context->dst.width / layoutWidth
        : 1.0f;
    context->canvas->save();
    context->canvas->translate(context->dst.x, context->dst.y);
    if (scale > 0.0f && scale != 1.0f) {
        context->canvas->scale(scale, scale);
    }
    if (context->groupOpacity < 1.0f) {
        const auto bounds = glyphs ? glyphs->bounds() : picture->cullRect();
        context->canvas->saveLayerAlphaf(&bounds, context->groupOpacity);
    }
    auto draw = [&](SkCanvas* canvas) {
        if (glyphs) canvas->drawTextBlob(glyphs, 0, 0, *reinterpret_cast<const SkPaint*>(borrowedPaint));
        else picture->playback(canvas);
    };
    if (context->overrideForeground) {
        ForegroundPainter filtered(context->canvas, context->color);
        draw(&filtered);
    } else {
        draw(context->canvas);
    }
    if (context->groupOpacity < 1.0f) {
        context->canvas->restore();
    }
    context->canvas->restore();
    });
}
} // namespace

void Canvas::drawTextLayout(
    uint64_t handle,
    RectF dst,
    Color color,
    bool overrideForeground,
    float groupOpacity) const noexcept {
    interopVoid([&] {
        if (!isValid() || handle == 0 || groupOpacity <= 0 ||
            (overrideForeground && color.a <= 0)) {
            return;
        }
        TextLayoutPaintContext context{impl_->canvas, dst, color, overrideForeground, groupOpacity};
        (void)bitmeadow_skia_borrow_text_layout(
            handle,
            &context,
            &paintBorrowedTextLayout);
    });
}

void Canvas::drawRect(RectF rect, Color color) const noexcept {
    drawRect(rect, Paint{color, 1, BlendMode::srcOver, true, 0, 1});
}

void Canvas::setHeadroom(float headroom) const noexcept {
    if (isValid() && std::isfinite(headroom)) impl_->headroom = std::max(1.0f, headroom);
}

void Canvas::drawImage(const Image &image, RectF dst, float alpha) const noexcept {
    drawImage(image, dst, Paint{Color{}, alpha, BlendMode::srcOver, true, 0, 1});
}

// MARK: - Surface

// The working space: extended sRGB, which Skia spells as sRGB. Every surface,
// wrapped texture, image, and readback carries it, so Skia converts only what
// is tagged otherwise; an RGBA8888 target clamps it to sRGB, and a half-float
// target keeps the values beyond it.
sk_sp<SkColorSpace> workingColorSpace() {
    static const sk_sp<SkColorSpace> space = SkColorSpace::MakeSRGB();
    return space;
}

Surface makeRasterSurface(int32_t width, int32_t height) noexcept {
    return interopOr(Surface(nullptr), [&] {
        if (width <= 0 || height <= 0) return Surface(nullptr);
        const SkImageInfo info = SkImageInfo::Make(
            width, height, kRGBA_8888_SkColorType, kPremul_SkAlphaType, workingColorSpace());
        auto impl = std::make_shared<Surface::Impl>();
        impl->surface = SkSurfaces::Raster(info);
        if (!impl->surface) return Surface(nullptr);
        return Surface(std::move(impl));
    });
}

Surface makeRasterSurface(
    void *pixels, int32_t width, int32_t height, int32_t rowBytes) noexcept {
    return interopOr(Surface(nullptr), [&] {
        if (pixels == nullptr || width <= 0 || height <= 0 || rowBytes <= 0) {
            return Surface(nullptr);
        }
        const SkImageInfo info = SkImageInfo::Make(
            width, height, kBGRA_8888_SkColorType, kPremul_SkAlphaType, workingColorSpace());
        auto impl = std::make_shared<Surface::Impl>();
        impl->surface = SkSurfaces::WrapPixels(info, pixels, static_cast<size_t>(rowBytes));
        if (!impl->surface) return Surface(nullptr);
        return Surface(std::move(impl));
    });
}

/// Wraps a Graphite image made through `owner`, a recorder or surface, which it
/// retains so the context and device outlive it.
Image wrapImage(sk_sp<SkImage> image, std::shared_ptr<void> owner) {
    if (!image) return Image(nullptr);
    auto impl = std::make_shared<Image::Impl>();
    impl->image = std::move(image);
    impl->owner = std::move(owner);
    return Image(std::move(impl));
}

RasterImage::RasterImage() noexcept = default;
RasterImage::RasterImage(std::shared_ptr<Impl> impl) noexcept : impl_(std::move(impl)) {}
bool RasterImage::isValid() const noexcept { return impl_ && impl_->image != nullptr; }
bool RasterImage::isExtendedRange() const noexcept {
    return isValid()
        && (impl_->image->colorType() == kRGBA_F16_SkColorType || impl_->gainmap != nullptr);
}
int32_t RasterImage::width() const noexcept { return isValid() ? impl_->image->width() : 0; }
int32_t RasterImage::height() const noexcept { return isValid() ? impl_->image->height() : 0; }

constexpr int32_t kMaximumRasterDimension = 32768;
constexpr uint64_t kMaximumDecodedPixels = 64ull * 1000ull * 1000ull;
constexpr uint64_t kMaximumDecodedBytes = 256ull * 1024ull * 1024ull;

RasterDecodeStatus validateRasterDimensions(
    int32_t width,
    int32_t height,
    uint64_t bytesPerPixel) {
    if (width <= 0 || height <= 0 || bytesPerPixel == 0) {
        return RasterDecodeStatus::invalidDimensions;
    }
    if (width > kMaximumRasterDimension
        || height > kMaximumRasterDimension) {
        return RasterDecodeStatus::limitExceeded;
    }
    const uint64_t pixelCount =
        static_cast<uint64_t>(width) * static_cast<uint64_t>(height);
    if (pixelCount > kMaximumDecodedPixels
        || pixelCount > kMaximumDecodedBytes / bytesPerPixel) {
        return RasterDecodeStatus::limitExceeded;
    }
    return RasterDecodeStatus::success;
}

RasterImage makeRasterImageRGBA(
    int32_t width, int32_t height,
    std::span<const uint8_t> pixels [[clang::noescape]]) noexcept {
    return interopOr(RasterImage(nullptr), [&] {
        if (validateRasterDimensions(width, height)
                != RasterDecodeStatus::success
            || pixels.empty()) {
            return RasterImage(nullptr);
        }
        SkImageInfo info = SkImageInfo::Make(
            width, height, kRGBA_8888_SkColorType, kPremul_SkAlphaType, workingColorSpace());
        if (pixels.size() < info.computeMinByteSize()) return RasterImage(nullptr);
        SkPixmap pixmap(info, pixels.data(), info.minRowBytes());
        auto impl = std::make_shared<RasterImage::Impl>();
        impl->image = SkImages::RasterFromPixmapCopy(pixmap);
        return RasterImage(std::move(impl));
    });
}

struct RasterPixels::Impl {
    SkImageInfo info;
    sk_sp<SkData> data;
};

RasterPixels::RasterPixels() noexcept = default;
RasterPixels::RasterPixels(std::shared_ptr<Impl> impl) noexcept : impl_(std::move(impl)) {}
bool RasterPixels::isValid() const noexcept { return impl_ && impl_->data != nullptr; }

std::span<uint8_t> RasterPixels::bytes() noexcept {
    if (!isValid()) return {};
    return {static_cast<uint8_t *>(impl_->data->writable_data()), impl_->data->size()};
}

RasterImage RasterPixels::finish() noexcept {
    return interopOr(RasterImage(nullptr), [&] {
        if (!isValid()) return RasterImage(nullptr);
        auto image = std::make_shared<RasterImage::Impl>();
        image->image = SkImages::RasterFromData(
            impl_->info, std::exchange(impl_->data, nullptr), impl_->info.minRowBytes());
        return RasterImage(std::move(image));
    });
}

RasterPixels makeRasterPixelsRGBA(int32_t width, int32_t height) noexcept {
    return interopOr(RasterPixels(), [&] {
        if (validateRasterDimensions(width, height) != RasterDecodeStatus::success) {
            return RasterPixels();
        }
        auto impl = std::make_shared<RasterPixels::Impl>();
        impl->info = SkImageInfo::Make(
            width, height, kRGBA_8888_SkColorType, kPremul_SkAlphaType, workingColorSpace());
        const size_t size = impl->info.computeMinByteSize();
        // calloc, not an allocation the façade fills: a large image's zero
        // pages come from the kernel as its writer first touches them, so
        // zeroing is not a second pass over the memory.
        void *memory = std::calloc(size, 1);
        if (memory == nullptr) return RasterPixels();
        impl->data = SkData::MakeWithProc(
            memory, size,
            [](const void *pixels, void *) { std::free(const_cast<void *>(pixels)); }, nullptr);
        return RasterPixels(std::move(impl));
    });
}

Image Recorder::makeTextureImage(const RasterImage &image) const noexcept {
    return interopOr(Image(nullptr), [&] {
        if (!isValid()) return Image(nullptr);
        RasterImage::Impl *source = GraphiteInternalAccess::get(image);
        if (source == nullptr || source->image == nullptr) return Image(nullptr);
        Image uploaded = wrapImage(
            SkImages::TextureFromImage(
                impl_->recorder.get(), source->image.get(), {/*fMipmapped=*/false}),
            impl_);
        if (uploaded.isValid() && source->gainmap) {
            Image::Impl *target = GraphiteInternalAccess::get(uploaded);
            target->gainmap = SkImages::TextureFromImage(
                impl_->recorder.get(), source->gainmap.get(), {/*fMipmapped=*/false});
            if (!target->gainmap) return Image(nullptr);
            target->gainmapInfo = source->gainmapInfo;
        }
        return uploaded;
    });
}

Image::Image(std::shared_ptr<Impl> impl) noexcept : impl_(std::move(impl)) {}
bool Image::isValid() const noexcept { return impl_ && impl_->image != nullptr; }
int32_t Image::width() const noexcept { return isValid() ? impl_->image->width() : 0; }
int32_t Image::height() const noexcept { return isValid() ? impl_->image->height() : 0; }
bool Image::isExtendedRange() const noexcept {
    return isValid()
        && (impl_->image->colorType() == kRGBA_F16_SkColorType || impl_->gainmap != nullptr);
}

bool Image::hasGainmap() const noexcept {
    return isValid() && impl_->gainmap != nullptr;
}

Recorder::Recorder(std::shared_ptr<Impl> impl) noexcept : impl_(std::move(impl)) {}
bool Recorder::isValid() const noexcept { return impl_ && impl_->recorder != nullptr; }
int32_t Recorder::maxTextureSize() const noexcept {
    return isValid() ? impl_->recorder->maxTextureSize() : 0;
}

Surface Recorder::makeOffscreenSurface(
    int32_t width, int32_t height, SurfaceRange range) const noexcept {
    return interopOr(Surface(nullptr), [&] {
        if (!isValid() || width <= 0 || height <= 0) return Surface(nullptr);
        // Displays take 8-bit images as BGRA. One order for every surface
        // lets the same pipelines draw into them and into kept images.
        const SkColorType colorType =
            range == SurfaceRange::extended ? kRGBA_F16_SkColorType : kBGRA_8888_SkColorType;
        SkImageInfo info = SkImageInfo::Make(
            width, height, colorType, kPremul_SkAlphaType, workingColorSpace());
        sk_sp<SkSurface> surface = SkSurfaces::RenderTarget(impl_->recorder.get(), info);
        if (!surface) return Surface(nullptr);
        auto impl = std::make_shared<Surface::Impl>();
        impl->recorder = impl_;
        impl->surface = std::move(surface);
        return Surface(std::move(impl));
    });
}

Image Surface::snapshotImage() const noexcept {
    return interopOr(Image(nullptr), [&] {
        if (!isValid()) return Image(nullptr);
        return wrapImage(impl_->surface->makeImageSnapshot(), impl_);
    });
}

Image Surface::imageView() const noexcept {
    return interopOr(Image(nullptr), [&] {
        if (!isValid() || !impl_->recorder) return Image(nullptr);
        // Not the surface, which the view would keep open.
        return wrapImage(SkSurfaces::AsImage(impl_->surface), impl_->recorder);
    });
}

Image Surface::imageCopy() const noexcept {
    return imageCopy(0, 0, width(), height());
}

Image Surface::imageCopy(int32_t x, int32_t y, int32_t w, int32_t h) const noexcept {
    return interopOr(Image(nullptr), [&] {
        if (!isValid() || !impl_->recorder) return Image(nullptr);
        if (x < 0 || y < 0 || w <= 0 || h <= 0 || w > width() - x || h > height() - y)
            return Image(nullptr);
        const auto subset = SkIRect::MakeXYWH(x, y, w, h);
        return wrapImage(SkSurfaces::AsImageCopy(impl_->surface, &subset), impl_);
    });
}

bool Surface::write(const RasterImage &image) const noexcept {
    return interopOr(false, [&] {
        const RasterImage::Impl *source = GraphiteInternalAccess::get(image);
        SkPixmap pixels;
        if (!isValid() || !source || !source->image || source->gainmap ||
            source->image->width() != width() || source->image->height() != height() ||
            !source->image->peekPixels(&pixels)) return false;
        // The surface's own call does not say whether it could.
        return impl_->surface->getCanvas()->writePixels(
            pixels.info(), pixels.addr(), pixels.rowBytes(), 0, 0);
    });
}

Surface::Surface(std::shared_ptr<Impl> impl) noexcept : impl_(std::move(impl)) {}
bool Surface::isValid() const noexcept { return impl_ && impl_->surface != nullptr; }
int32_t Surface::width() const noexcept { return isValid() ? impl_->surface->width() : 0; }
int32_t Surface::height() const noexcept { return isValid() ? impl_->surface->height() : 0; }

Canvas Surface::getCanvas() const noexcept {
    return interopOr(Canvas(nullptr), [&] {
        if (!isValid()) return Canvas(nullptr);
        auto impl = std::make_shared<Canvas::Impl>();
        impl->surface = impl_;
        impl->canvas = impl_->surface->getCanvas();
        return Canvas(std::move(impl));
    });
}

}  // namespace bitmeadow::skia
