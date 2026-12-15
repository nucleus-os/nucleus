#include "include/core/SkCanvas.h"
#include "include/core/SkFont.h"
#include "include/core/SkFontMgr.h"
#include "include/core/SkImage.h"
#include "include/core/SkPixmap.h"
#include "include/core/SkPathBuilder.h"
#include "include/core/SkPicture.h"
#include "include/core/SkPictureRecorder.h"
#include "include/core/SkSurface.h"
#include "include/core/SkTextBlob.h"
#include "include/core/SkTypeface.h"
#include "include/effects/SkGradient.h"
#include "include/effects/SkImageFilters.h"
#include "include/effects/SkRuntimeEffect.h"
#include "modules/skshaper/include/SkShaper_harfbuzz.h"
#include "modules/skunicode/include/SkUnicode_icu.h"

static sk_sp<SkTextBlob> text, largeText;
static bool separateText;
static sk_sp<SkShader> effect;
static sk_sp<SkImage> tile;
#if !defined(__EMSCRIPTEN__) || (defined(BROWSER_RUNTIME) && !defined(UI_TRIAL))
#include "FrameStream.hpp"
#endif
static int prepare(sk_sp<SkFontMgr>, sk_sp<SkData>);
static bool paint(SkSurface *, unsigned, int frame);

#ifdef __EMSCRIPTEN__
#include "draw.h"
#include "include/gpu/graphite/Image.h"
#include "include/gpu/graphite/BackendTexture.h"
#include "include/gpu/graphite/Context.h"
#include "include/gpu/graphite/ContextOptions.h"
#include "include/gpu/graphite/Recorder.h"
#include "include/gpu/graphite/Recording.h"
#include "include/gpu/graphite/Surface.h"
#include "include/gpu/graphite/dawn/DawnBackendContext.h"
#include "include/gpu/graphite/dawn/DawnGraphiteTypes.h"
#include "include/ports/SkFontMgr_data.h"
#include <algorithm>
#include <emscripten.h>
#include <malloc.h>

#ifdef TRIAL_RENDERER
#include "DrawingPriv.hpp"
extern "C" void paintGroup(const void *, const void *, int);
#ifndef BROWSER_RUNTIME
extern "C" __attribute__((swiftcall)) void _swift_stdlib_overrideUnsafeArgvArgc(char **, int);
#endif
#endif

extern "C" EMSCRIPTEN_KEEPALIVE unsigned allocatedBytes() { return mallinfo().uordblks; }

// One scalar import per iteration. Keep the same dependency chain in Wasm.
EM_JS(unsigned, incrementJS, (unsigned x), { return (x + 1) >>> 0; });
static __attribute__((noinline)) unsigned incrementLocal(unsigned x) {
    asm volatile("" : "+r"(x));
    return x + 1;
}
extern "C" EMSCRIPTEN_KEEPALIVE unsigned crossingCost(int imported, unsigned count) {
    unsigned value = 0;
    for (unsigned i = 0; i < count; ++i) {
        value = imported ? incrementJS(value) : incrementLocal(value);
    }
    return value;
}

using namespace skgpu::graphite;
static std::unique_ptr<Context> context;
static std::unique_ptr<Recorder> recorder;

#ifdef BROWSER_RUNTIME
extern "C" EMSCRIPTEN_KEEPALIVE unsigned recorderBytes(unsigned limit) {
    if (limit)
        recorder->setMaxBudgetedBytes(limit);
    return recorder->currentBudgetedBytes();
}
extern "C" EMSCRIPTEN_KEEPALIVE unsigned contextBytes(unsigned limit) {
    if (limit)
        context->setMaxBudgetedBytes(limit);
    return context->currentBudgetedBytes();
}
#endif

EM_JS(WGPUTexture, acquireTexture, (), { return WebGPU.importJsTexture(Module['target']); });
// emscripten_webgpu_get_device caches the first device for the module's
// lifetime. Import a reference per context so the Swift scene can survive loss.
EM_JS(WGPUDevice, acquireDevice, (), { return WebGPU.importJsDevice(Module['preinitializedWebGPUDevice']); });

static bool boundLayer;
#ifdef SHOWCASE
static bool prepareStudio(sk_sp<SkFontMgr>, sk_sp<SkData>);
#endif
static int tileWidth, frame, frameStep;
extern "C" EMSCRIPTEN_KEEPALIVE int startDrawing(int bounded, int analytic, int width, int step,
                                                 int separate) {
    tileWidth = width;
    frameStep = step;
    separateText = separate;
    boundLayer = bounded;
#ifdef TRIAL_RENDERER
#ifndef BROWSER_RUNTIME
    static char *argv[] = {nullptr};
    _swift_stdlib_overrideUnsafeArgvArgc(argv, 0);
#endif
    // Exercise the existing exception boundary, including stack unwinding.
    if (nucleus::skia::interopOr(1, []() -> int { throw 7; }) != 1)
        return 0;
#endif
    DawnBackendContext backend;
    backend.fDevice = wgpu::Device::Acquire(acquireDevice());
    backend.fQueue = backend.fDevice.GetQueue();
    ContextOptions options;
    options.fAvoidDepthMode = analytic;
    context = ContextFactory::MakeDawn(backend, options);
    if (!context)
        return 0;
#ifndef UI_TRIAL
    auto data = SkData::MakeFromFileName("/font.ttf");
    auto mgr = SkFontMgr_New_Custom_Data({&data, 1});
#ifdef SHOWCASE
    if (!prepareStudio(mgr, data))
        return 0;
#endif
#endif
    recorder = context->makeRecorder();
#ifdef UI_TRIAL
    return recorder != nullptr;
#else
    if (!prepare(mgr, data))
        return 0;
    tile = SkImages::TextureFromImage(recorder.get(), tile);
#ifdef BROWSER_RUNTIME
    streamImage = SkImages::TextureFromImage(recorder.get(), streamImage);
    if (!streamImage)
        return 0;
#endif
    return tile != nullptr;
#endif
}

static bool insert() {
    auto recording = recorder->snap();
    if (!recording)
        return false;
    InsertRecordingInfo info;
    info.fRecording = recording.get();
    return context->insertRecording(info) == InsertStatus::kSuccess;
}

// Replay a single pointwise recording under disjoint device clips. Snap
// between regions so Graphite can reuse smaller multisample attachments.
static bool playRegions(SkSurface *surface, SkPictureRecorder &group, int tileHeight = 1024) {
    auto c = surface->getCanvas();
    auto matrix = c->getLocalToDevice();
    auto picture = group.finishRecordingAsPicture();
    if (!picture || !picture->approximateOpCount())
        return false;
    if (!insert())
        return false;
    for (int y = 0; y < surface->height(); y += tileHeight) {
        for (int x = 0; x < surface->width(); x += tileWidth) {
            c->save();
            c->resetMatrix();
            c->clipIRect(SkIRect::MakeXYWH(x, y, tileWidth, tileHeight));
            c->setMatrix(matrix);
            picture->playback(c);
            c->restore();
            if (!insert())
                return false;
        }
    }
    return true;
}

#ifdef SHOWCASE
#include "Showcase.hpp"
#endif
#ifdef UI_TRIAL
#include "Backdrop.hpp"
#ifdef WEB_APPLICATION
#include "WebImage.hpp"
#include "third_party/externals/libpng/png.h"

nucleus::skia::Image uploadWebPNG(std::span<const uint8_t> bytes) noexcept {
    using nucleus::skia::Image;
    png_image png{};
    png.version = PNG_IMAGE_VERSION;
    if (!png_image_begin_read_from_memory(&png, bytes.data(), bytes.size()))
        return Image(nullptr);
    // Keep this fixture's synchronous decode bounded to thumbnail size.
    if (png.width > 256 || png.height > 256) {
        png_image_free(&png);
        return Image(nullptr);
    }
    png.format = PNG_FORMAT_RGBA;
    auto pixels = SkData::MakeUninitialized(PNG_IMAGE_SIZE(png));
    if (!png_image_finish_read(&png, nullptr, pixels->writable_data(), 0, nullptr))
        return Image(nullptr);
    auto info = SkImageInfo::Make(png.width, png.height, kRGBA_8888_SkColorType,
                                  kUnpremul_SkAlphaType);
    auto raster = SkImages::RasterFromData(info, std::move(pixels), info.minRowBytes());
    auto impl = std::make_shared<Image::Impl>();
    impl->image = SkImages::TextureFromImage(recorder.get(), raster);
    return Image(std::move(impl));
}
#endif
extern "C" EMSCRIPTEN_KEEPALIVE int uiFrame(double width, double height, double time,
                                           int action, double x, double y) {
    auto texture = wgpu::Texture::Acquire(acquireTexture());
    auto target = BackendTextures::MakeDawn(texture.Get());
    auto surface = SkSurfaces::WrapBackendTexture(recorder.get(), target, nullptr, nullptr);
    if (!surface)
        return -4;
    auto impl = std::make_shared<nucleus::skia::Surface::Impl>();
    impl->surface = surface;
    auto targetCanvas = surface->getCanvas();
    targetCanvas->clear(0xff101014);
    targetCanvas->scale(surface->width() / width, surface->height() / height);
    // Only Pelagia opts in. A backdrop needs its full source neighborhood.
    const bool tiled = tileWidth && std::max(surface->width(), surface->height()) > 2048;
    SkPictureRecorder group;
    int result;
    {
        // Borrow the canvas for this call only. Finish recording after the wrapper dies.
        auto local = std::make_shared<nucleus::skia::Canvas::Impl>();
        local->surface = impl;
        local->canvas = tiled ? group.beginRecording(width, height) : targetCanvas;
        auto canvas = nucleus::skia::Canvas(local);
        result = paintUI(&canvas, local->canvas, width, height, time, action, x, y);
    }
    if (result < 0)
        return result;
    // Balance the strips so 4K reuses 1080p attachments with no tail strip.
    const int rows = (surface->height() + 1079) / 1080;
    const int strip = (surface->height() + rows - 1) / rows;
    bool recorded = tiled ? playRegions(surface.get(), group, strip) : insert();
    return recorded && context->submit() ? result : -5;
}
#else
extern "C" EMSCRIPTEN_KEEPALIVE int draw(unsigned batch) {
    auto texture = wgpu::Texture::Acquire(acquireTexture());
    auto target = BackendTextures::MakeDawn(texture.Get());
    auto surface = SkSurfaces::WrapBackendTexture(recorder.get(), target, nullptr, nullptr);
    int x = batch & 255, y = batch >> 8 & 255;
    if (!surface || !((surface->width() == x * 16 && surface->height() == y * 16) ||
                      (surface->width() == x * 240 && surface->height() == y * 180)))
        return 0;
    if (!paint(surface.get(), batch, frame))
        return 0;
    frame = (frame + frameStep) % 32;
    return insert() && context->submit();
}

#endif
#if defined(BROWSER_RUNTIME) && !defined(UI_TRIAL)
extern "C" void recordStream(void *, void *);
extern "C" EMSCRIPTEN_KEEPALIVE int streamFrame() {
    auto texture = wgpu::Texture::Acquire(acquireTexture());
    auto target = BackendTextures::MakeDawn(texture.Get());
    auto surface = SkSurfaces::WrapBackendTexture(recorder.get(), target, nullptr, nullptr);
    if (!surface || surface->width() != 50 || surface->height() != 20)
        return 0;
    surface->getCanvas()->clear(SK_ColorTRANSPARENT);
    Stream stream{surface.get()};
    recordStream(&stream, surface->getCanvas());
    return insert() && context->submit();
}
#endif
extern "C" EMSCRIPTEN_KEEPALIVE int pollDrawing(int close) {
    context->checkAsyncWorkCompletion();
    if (context->hasUnfinishedGpuWork())
        return 0;
    if (close) {
        text.reset();
        largeText.reset();
        effect.reset();
        tile.reset();
#if defined(BROWSER_RUNTIME) && !defined(UI_TRIAL)
        streamFace.reset();
        streamImage.reset();
#endif
        recorder.reset();
        context.reset();
    }
    return 1;
}
#else
#include "include/ports/SkFontMgr_fontconfig.h"
#include "include/ports/SkFontScanner_FreeType.h"
int main() {
    auto mgr = SkFontMgr_New_FontConfig(nullptr, SkFontScanner_Make_FreeType());
    if (!prepare(mgr, SkData::MakeFromFileName("skia/resources/fonts/Roboto-Regular.ttf")))
        return 1;
    if (!referenceStream())
        return 4;
    struct Reference {
        int scale;
        int frame;
        const char *path;
    };
    const Reference references[] = {{1, 0, "one.rgba"},         {2, 0, "two.rgba"},
                                    {15, 0, "hd.rgba"},         {30, 0, "uhd.rgba"},
                                    {15, 16, "hd-motion.rgba"}, {30, 16, "uhd-motion.rgba"}};
    for (const auto &[scale, index, path] : references) {
        auto surface =
            SkSurfaces::Raster(SkImageInfo::Make(128 * scale, (scale > 2 ? 72 : 96) * scale,
                                                 kRGBA_8888_SkColorType, kPremul_SkAlphaType));
        if (!surface || !paint(surface.get(), 0x80800608, index))
            return 2;
        SkPixmap pixels;
        if (!surface->peekPixels(&pixels))
            return 2;
        auto file = fopen(path, "wb");
        if (!file || fwrite(pixels.addr(), pixels.computeByteSize(), 1, file) != 1 || fclose(file))
            return 3;
    }
}
#endif

static int prepare(sk_sp<SkFontMgr> mgr, sk_sp<SkData> data) {
    SkFont font(mgr->makeFromData(data), 16);
#if !defined(__EMSCRIPTEN__) || (defined(BROWSER_RUNTIME) && !defined(UI_TRIAL))
    prepareStream(font);
#endif
    auto shaper = SkShapers::HB::ShapeThenWrap(SkUnicodes::ICU::Make(), mgr);
    if (!shaper || !font.getTypeface())
        return 0;
    const char sample[] = "Wi office";
    auto shape = [&] {
        SkTextBlobBuilderRunHandler handler(sample, {8, 65});
        shaper->shape(sample, sizeof(sample) - 1, font, true, 118, &handler);
        return handler.makeBlob();
    };
    text = shape();
    if (separateText) {
        largeText = shape();
        if (!largeText)
            return 0;
    }
    if (!text)
        return 0;
#ifndef TRIAL_RENDERER
    auto result = SkRuntimeEffect::MakeForShader(
        SkString("half4 main(float2 p) { return half4(0, 1, 0, 1); }"));
    if (!result.effect || !text)
        return 0;
    effect = result.effect->makeShader(nullptr, nullptr, 0);
    if (!effect)
        return 0;
#endif
    uint32_t pixels[] = {0xffffffff, 0xff00ffff, 0xffff0000, 0xff00ff00};
    tile = SkImages::RasterFromPixmapCopy(
        SkPixmap(SkImageInfo::Make(2, 2, kRGBA_8888_SkColorType, kPremul_SkAlphaType), pixels, 8));
    return tile != nullptr;
}

// Only split pointwise draws. Backdrop filtering must see the complete source.
template <class F> static bool regions(SkSurface *surface, F drawGroup) {
#ifdef __EMSCRIPTEN__
    if (tileWidth && surface->width() > 2048) {
        SkPictureRecorder group;
        drawGroup(group.beginRecording(128, 96));
        return playRegions(surface, group);
    }
#endif
    drawGroup(surface->getCanvas());
    return true;
}

static bool paint(SkSurface *surface, unsigned batch, int frame) {
    auto c = surface->getCanvas();
    c->clear(SkColorSetARGB(batch >> 24, 255, 0, 0));
    c->scale(surface->width() / 128.f, surface->height() / 96.f);
    c->save();
    c->clipRect(SkRect::MakeLTRB(4, 4, 124, 92));
    SkPaint p;
    p.setAntiAlias(true);
    SkPoint points[] = {{8, 8}, {96, 48}};
    SkColor4f colors[] = {SkColors::kWhite, SkColors::kBlue};
    c->save();
    if (frame > 0 && frame < 31)
        c->scale(1.f + frame / 4096.f, 1.f);
#ifdef TRIAL_RENDERER
    auto impl = std::make_shared<nucleus::skia::Surface::Impl>();
    impl->surface = sk_ref_sp(surface);
    auto canvas = nucleus::skia::Surface(impl).getCanvas();
    auto image = nucleus::skia::wrapImage(tile, impl);
    if (!regions(surface, [&](SkCanvas *destination) {
            if (destination == c) {
                paintGroup(&canvas, &image, 0);
                return;
            }
            // The picture recorder owns this canvas only during the callback.
            auto borrowed = std::make_shared<nucleus::skia::Canvas::Impl>();
            borrowed->canvas = destination;
            auto group = nucleus::skia::Canvas(borrowed);
            paintGroup(&group, &image, 0);
        }))
        return false;
#else
    p.setShader(SkShaders::LinearGradient(points, {{colors, {}, SkTileMode::kClamp}, {}}));
    c->drawPath(
        SkPathBuilder().moveTo(5, 60).quadTo(25, -30, 118, 42).lineTo(45, 60).close().detach(), p);
    p.setShader(nullptr);
    p.setColor(SK_ColorCYAN);
    p.setBlendMode(SkBlendMode::kMultiply);
    c->drawCircle(36, 38, 22, p);
#endif
    c->restore();
    c->save();
    c->clipRect(SkRect::MakeLTRB(12, 24, 52, 48));
    auto blur = SkImageFilters::Blur(2, 2, nullptr);
    c->saveLayer(SkCanvas::SaveLayerRec(nullptr, nullptr, blur.get(), 0));
    c->restore();
    c->restore();
    p.setBlendMode(SkBlendMode::kSrcOver);
    p.setColor(SK_ColorWHITE);
    const auto &blob = separateText && surface->width() == 3840 ? largeText : text;
    if (!regions(surface, [&](SkCanvas *destination) { destination->drawTextBlob(blob, 0, 0, p); }))
        return false;
#ifdef __EMSCRIPTEN__
    const SkRect imageBounds = SkRect::MakeXYWH(70, 6, 40, 28);
    c->saveLayerAlpha(boundLayer ? &imageBounds : nullptr, 192);
#else
    c->saveLayerAlpha(nullptr, 192);
#endif
    c->translate(70, 6);
#ifdef TRIAL_RENDERER
    paintGroup(&canvas, &image, 1);
#else
    c->drawImageRect(tile, SkRect::MakeWH(40, 28), SkSamplingOptions(SkFilterMode::kLinear));
#endif
    p.setBlendMode(SkBlendMode::kDstIn);
    SkColor4f mask[] = {SkColors::kTransparent, SkColors::kWhite};
    p.setShader(SkShaders::LinearGradient(points, {{mask, {}, SkTileMode::kClamp}, {}}));
    c->drawPaint(p);
    c->restore();
    p.setBlendMode(SkBlendMode::kSrcOver);
#ifdef TRIAL_RENDERER
    paintGroup(&canvas, &image, 2);
#else
    p.setShader(effect);
    c->drawRect(SkRect::MakeXYWH(96, 64, 20, 20), p);
#endif
    c->restore();
    return true;
}
