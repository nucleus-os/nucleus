// Included only in the browser showcase translation unit. Swift owns layout and input.
#include "show.h"
#include "include/core/SkRRect.h"
#include "include/core/SkPath.h"
#include <cmath>
#include <cstdio>
#include <cstring>

extern "C" int showPaint(const void *, const void *);
static SkCanvas *active;
static sk_sp<SkTypeface> face;
static sk_sp<SkRuntimeEffect> sky;
static sk_sp<SkImage> previews[3];
static sk_sp<SkTextBlob> titles[3];
static const char *names[] = {"Afterglow", "Blue hour", "Solstice"};

// Draw the same procedural scene into cached thumbnail images and the animated viewport.
static bool prepareStudio(sk_sp<SkFontMgr> mgr, sk_sp<SkData> data) {
    face = mgr->makeFromData(data);
    auto shaper = SkShapers::HB::ShapeThenWrap(SkUnicodes::ICU::Make(), mgr);
    if (!face || !shaper)
        return false;
    SkFont font(face, 52);
    font.setEmbolden(true);
    for (int i = 0; i < 3; i++) {
        SkTextBlobBuilderRunHandler handler(names[i], {0, 0});
        shaper->shape(names[i], strlen(names[i]), font, true, 400, &handler);
        titles[i] = handler.makeBlob();
        if (!titles[i])
            return false;
    }
    auto source = SkData::MakeFromFileName("/Terrain.sksl");
    if (!source)
        return false;
    auto result = SkRuntimeEffect::MakeForShader(
        SkString(static_cast<const char *>(source->data()), source->size()));
    if (!result.effect) {
        fprintf(stderr, "%s", result.errorText.c_str());
        return false;
    }
    sky = result.effect;
    return true;
}

static void paintSky(SkCanvas *c, float w, float h, int palette, float time, float height) {
    float uniforms[] = {w, h, time, float(palette), height};
    SkPaint p;
    p.setShader(sky->makeShader(SkData::MakeWithCopy(uniforms, sizeof(uniforms)), nullptr, 0));
    c->drawRect(SkRect::MakeWH(w, h), p);
}

// One cumulative drawing stage per isolated Chrome process.
enum class ShowStage { Clear, Layout, Landscape, Thumbnails, Complete };
static ShowStage stage;

extern "C" void landscape(float x, float y, float w, float h, int palette, float time, float height,
                          int preview) {
    if (stage < (preview ? ShowStage::Thumbnails : ShowStage::Landscape))
        return;
    active->save();
    active->translate(x, y);
    float radius = preview ? 9 : 22;
    active->clipRRect(SkRRect::MakeRectXY(SkRect::MakeWH(w, h), radius, radius), true);
    if (preview) {
        auto &image = previews[palette];
        if (!image) {
            auto target =
                SkSurfaces::RenderTarget(recorder.get(), SkImageInfo::MakeN32Premul(192, 132));
            if (target) {
                paintSky(target->getCanvas(), 192, 132, palette, time, height);
                image = target->makeImageSnapshot();
            }
        }
        if (image)
            active->drawImageRect(image, SkRect::MakeWH(w, h),
                                  SkSamplingOptions(SkFilterMode::kLinear));
        else
            paintSky(active, w, h, palette, time, height);
    } else
        paintSky(active, w, h, palette, time, height);
    active->restore();
}
extern "C" void label(const char *text, float x, float y, float size, unsigned color, int weight,
                      int align) {
    SkPaint p;
    p.setColor(color);
    if (size == 52)
        for (int i = 0; i < 3; i++)
            if (strcmp(text, names[i]) == 0) {
                active->drawTextBlob(titles[i], x, y, p);
                return;
            }
    SkFont font(face, size);
    font.setEmbolden(weight);
    font.setSubpixel(true);
    font.setEdging(SkFont::Edging::kAntiAlias);
    size_t count = strlen(text);
    if (align)
        x -= font.measureText(text, count, SkTextEncoding::kUTF8) * align * .5f;
    active->drawSimpleText(text, count, SkTextEncoding::kUTF8, x, y, font, p);
}

extern "C" void icon(int kind, float x, float y, float size, unsigned color) {
    SkPaint p;
    p.setColor(color);
    p.setAntiAlias(true);
    p.setStrokeCap(SkPaint::kRound_Cap);
    p.setStrokeWidth(2.4);
    active->save();
    active->translate(x, y);
    active->scale(size / 24, size / 24);
    auto line = [&](float x, float y, float u, float v) { active->drawLine(x, y, u, v, p); };
    if (kind == 0) {
        for (int i = 0; i < 12; i++) {
            line(0, 4.6, 0, 10.7);
            active->rotate(30);
        }
    } else if (kind == 1) {
        p.setStyle(SkPaint::kStroke_Style);
        active->drawArc(SkRect::MakeLTRB(-9, -9, 9, 9), -140, 291, false, p);
        line(-8, -10, -8, -5);
        line(-8, -5, -3, -5);
    } else if (kind == 2) {
        p.setStrokeWidth(5);
        line(-5, -8, -5, 8);
        line(5, -8, 5, 8);
    } else if (kind == 3) {
        active->drawPath(
            SkPathBuilder().moveTo(-6, -10).lineTo(10, 0).lineTo(-6, 10).close().detach(), p);
    } else if (kind == 4 || kind == 5) {
        if (kind == 4)
            active->rotate(180);
        line(-9, 0, 9, 0);
        line(2, -7, 9, 0);
        line(2, 7, 9, 0);
    } else if (kind == 6) {
        for (int i = 0; i < 4; i++) {
            line(4, 10, 10, 10);
            line(10, 4, 10, 10);
            active->rotate(90);
        }
    }
    active->restore();
}
extern "C" void glass(float x, float y, float r, float blur) {
    SkPaint p;
    p.setAntiAlias(true);
    if (blur > 0 && stage == ShowStage::Complete) {
        active->save();
        active->clipRRect(SkRRect::MakeOval(SkRect::MakeLTRB(x - r, y - r, x + r, y + r)), true);
        auto filter = SkImageFilters::Blur(blur, blur, nullptr);
        active->saveLayer(SkCanvas::SaveLayerRec(nullptr, nullptr, filter.get(), 0));
        active->restore();
        active->restore();
    }
    SkPoint ends[] = {{x - r, y - r}, {x + r, y + r}};
    SkColor4f colors[] = {{1, 1, 1, .32f}, {.78f, .79f, 1, .045f}};
    p.setShader(SkShaders::LinearGradient(ends, {{colors, {}, SkTileMode::kClamp}, {}}));
    active->drawCircle(x, y, r, p);
    p.setShader(nullptr);
    p.setColor(0x9affffff);
    p.setStyle(SkPaint::kStroke_Style);
    p.setStrokeWidth(1.4f);
    active->drawCircle(x, y, r, p);
    p.setStyle(SkPaint::kFill_Style);
    for (int i = -1; i <= 1; i++)
        for (int j = -1; j <= 1; j++)
            active->drawCircle(x + i * 6, y + j * 6, 1.35f, p);
}

extern "C" EMSCRIPTEN_KEEPALIVE int showFrame(ShowInput *input, ShowStage level) {
    stage = level;
    auto texture = wgpu::Texture::Acquire(acquireTexture());
    auto target = BackendTextures::MakeDawn(texture.Get());
    auto surface = SkSurfaces::WrapBackendTexture(recorder.get(), target, nullptr, nullptr);
    if (!surface)
        return -1;
    auto impl = std::make_shared<nucleus::skia::Surface::Impl>();
    impl->surface = surface;
    auto canvas = nucleus::skia::Surface(impl).getCanvas();
    active = surface->getCanvas();
    active->clear(stage == ShowStage::Clear ? 0xff204080 : 0xff101014);
    active->scale(surface->width() / input->width, surface->height() / input->height);
    int flags = stage == ShowStage::Clear ? 0 : showPaint(&canvas, input);
    active = nullptr;
    return insert() && context->submit() ? flags : -1;
}
