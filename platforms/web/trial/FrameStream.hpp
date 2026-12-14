// Fixture-local execution of the portable frame's known command set.
// Native raster uses the independently specified device-space placements.
#include "draw.h"

static sk_sp<SkTypeface> streamFace;
static sk_sp<SkImage> streamImage;

static void prepareStream(const SkFont& font) {
    streamFace = font.refTypeface();
    // RGBA premultiplied. The second column makes dstIn observable.
    uint8_t pixels[] = {64, 200, 224, 255, 112, 96, 16, 128};
    streamImage = SkImages::RasterFromPixmapCopy(
        SkPixmap(SkImageInfo::Make(2, 1, kRGBA_8888_SkColorType, kPremul_SkAlphaType), pixels, 8));
}

void clientQuad(void* raw, float x, float y, float w, float h) {
    static_cast<SkCanvas*>(raw)->drawImageRect(tile, SkRect::MakeXYWH(x, y, w, h),
                                               SkSamplingOptions(), nullptr);
}

// Only the paint backing needs extended range. Resolve to SDR once.
struct Stream {
    SkSurface* output;
    sk_sp<SkSurface> backing;
    SkRect dst;
};

void* beginBacking(void* raw, float x, float y, float w, float h) {
    auto stream = static_cast<Stream*>(raw);
    stream->dst = SkRect::MakeXYWH(x, y, w, h);
    stream->backing = stream->output->makeSurface(
        SkImageInfo::Make(16, 12, kRGBA_F16_SkColorType, kPremul_SkAlphaType));
    if (!stream->backing)
        return nullptr;
    auto canvas = stream->backing->getCanvas();
    canvas->scale(2, 2);
    return canvas;
}

void imageCommand(void* raw, float w, float h, int coverage) {
    SkPaint paint;
    paint.setBlendMode(coverage ? SkBlendMode::kDstIn : SkBlendMode::kSrc);
    static_cast<SkCanvas*>(raw)->drawImageRect(streamImage, SkRect::MakeWH(w, h),
                                               SkSamplingOptions(), &paint);
}

void multiplyCommand(void* raw, float w, float h, float red) {
    SkPaint paint;
    paint.setColor4f({red, 0, 0, 1});
    paint.setBlendMode(SkBlendMode::kMultiply);
    static_cast<SkCanvas*>(raw)->drawRect(SkRect::MakeWH(w, h), paint);
}

void glyphCommand(void* raw, unsigned scalar, float x, float y) {
    SkFont font(streamFace, 5);
    font.setEdging(SkFont::Edging::kAntiAlias);
    SkGlyphID glyph = font.unicharToGlyph(scalar);
    SkPoint origin{x, y};
    SkPaint paint;
    paint.setColor(SK_ColorWHITE);
    static_cast<SkCanvas*>(raw)->drawGlyphs({&glyph, 1}, {&origin, 1}, {0, 0}, font, paint);
}

void endBacking(void* raw) {
    auto stream = static_cast<Stream*>(raw);
    stream->output->getCanvas()->drawImageRect(stream->backing->makeImageSnapshot(), stream->dst,
                                               SkSamplingOptions(), nullptr);
    stream->backing.reset();
}

#ifndef __EMSCRIPTEN__
static bool referenceStream() {
    auto surface =
        SkSurfaces::Raster(SkImageInfo::Make(50, 20, kRGBA_8888_SkColorType, kPremul_SkAlphaType));
    auto canvas = surface->getCanvas();
    canvas->clear(SK_ColorTRANSPARENT);
    clientQuad(canvas, 2, 4, 16, 12);
    Stream stream{surface.get()};
    auto paint = beginBacking(&stream, 22, 4, 16, 12);
    if (!paint)
        return false;
    imageCommand(paint, 8, 6, 0);
    imageCommand(paint, 8, 6, 1);
    multiplyCommand(paint, 5, 5, 1.2f);
    glyphCommand(paint, 'W', 1, 5);
    glyphCommand(paint, 'i', 5.5f, 5);
    endBacking(&stream);
    // The output clips the right half without rescaling the source.
    clientQuad(canvas, 42, 4, 16, 12);
    SkPixmap pixels;
    if (!surface->peekPixels(&pixels))
        return false;
    auto file = fopen("stream.rgba", "wb");
    return file && fwrite(pixels.addr(), pixels.computeByteSize(), 1, file) == 1 && !fclose(file);
}
#endif
