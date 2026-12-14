#include "../Frame.hpp"
#include "DrawingPriv.hpp"
#include "Graphite.hpp"
#include "Launch.hpp"
#include "include/core/SkBitmap.h"
#include "include/core/SkFont.h"
#include "include/core/SkFontMgr.h"
#include "include/core/SkPathBuilder.h"
#include "include/core/SkTypeface.h"
#include "include/gpu/graphite/Image.h"
#include "include/ports/SkTypeface_win.h"
#include "modules/skparagraph/include/FontCollection.h"
#include "modules/skparagraph/include/Paragraph.h"
#include "modules/skparagraph/include/ParagraphBuilder.h"
#include "modules/skparagraph/include/TypefaceFontProvider.h"
#include "modules/skunicode/include/SkUnicode.h"
#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <dawn/dawn_proc.h>
#include <dawn/native/DawnNative.h>
#include <nucleus/text/TextRegistry.hpp>
#include <string_view>
#ifdef SK_VULKAN
#include "include/gpu/graphite/vk/VulkanGraphiteContext.h"
#include "include/gpu/vk/VulkanBackendContext.h"
#include "include/gpu/vk/VulkanExtensions.h"
#include "src/gpu/GpuTypesPriv.h"
#include "src/gpu/vk/vulkanmemoryallocator/VulkanMemoryAllocatorPriv.h"
#endif

namespace {
using namespace skgpu::graphite;
std::atomic<bool> failed{false};
#define REQUIRE(expr)                                                          \
  do {                                                                         \
    if (!(expr)) {                                                             \
      std::fprintf(stderr, "failed at %d: %s\n", __LINE__, #expr);             \
      return false;                                                            \
    }                                                                          \
  } while (0)

constexpr unsigned w = 128, h = 64, pitch = w * 4;
using Pixels = std::array<unsigned char, pitch * h>;

template <class Read>
bool sceneTest(Context &context, Recorder *recorder, SkSurface *surface,
               Read read) {
  auto fonts = SkFontMgr_New_DirectWrite();
  REQUIRE(fonts);
  auto face = fonts->makeFromFile("Z:\\tmp\\app\\Roboto-Regular.ttf");
  REQUIRE(face && face->unicharToGlyph('N'));
  SkFont font(face, 24);
  font.setEdging(SkFont::Edging::kAlias);
  auto scene = [&](SkCanvas *canvas) {
    canvas->clear(SK_ColorBLACK);
    SkPaint paint;
    paint.setColor(SK_ColorRED);
    canvas->drawRect(SkRect::MakeXYWH(8, 8, 24, 16), paint);
    paint.setColor(SK_ColorGREEN);
    SkPathBuilder path;
    path.moveTo(48, 8).lineTo(96, 8).lineTo(48, 32).close();
    canvas->drawPath(path.detach(), paint);
    paint.setColor(SK_ColorWHITE);
    canvas->drawString("Nucleus", 8, 56, font, paint);
  };
  SkBitmap tile;
  tile.allocN32Pixels(8, 8);
  tile.eraseColor(SK_ColorBLUE);
  tile.erase(SK_ColorYELLOW, SkIRect::MakeWH(4, 4));
  tile.setImmutable();
  auto image =
      SkImages::TextureFromImage(recorder, SkImages::RasterFromBitmap(tile));
  REQUIRE(image);
  scene(surface->getCanvas());
  surface->getCanvas()->drawImage(image, 104, 8);
  auto recording = recorder->snap();
  REQUIRE(recording);
  InsertRecordingInfo info{};
  info.fRecording = recording.get();
  REQUIRE(context.insertRecording(info));
  REQUIRE(context.submit(SyncToCpu::kYes));
  REQUIRE(!context.hasUnfinishedGpuWork());
  surface->getCanvas()->clear(SK_ColorBLUE);
  auto cancelled = recorder->snap();
  REQUIRE(cancelled);
  cancelled.reset();

  // An ordered recorder cannot skip its cancelled predecessor. Verify that
  // the failed insertion reports failure once and leaves the old pixels.
  surface->getCanvas()->clear(SK_ColorRED);
  auto skipped = recorder->snap();
  REQUIRE(skipped);
  struct Completion {
    unsigned calls = 0;
    skgpu::CallbackResult result = skgpu::CallbackResult::kSuccess;
  } completion;
  info.fRecording = skipped.get();
  info.fFinishedContext = &completion;
  info.fFinishedProc = [](void *data, skgpu::CallbackResult result) {
    auto &state = *static_cast<Completion *>(data);
    ++state.calls;
    state.result = result;
  };
  auto status = context.insertRecording(info);
  REQUIRE(context.submit(SyncToCpu::kYes));
  REQUIRE(status == InsertStatus::kOutOfOrderRecording);
  REQUIRE(completion.calls == 1 &&
          completion.result == skgpu::CallbackResult::kFailed);
  std::puts("Ordered recording gap rejected once");

  Pixels data{};
  REQUIRE(read(data));
  SkBitmap bitmap;
  bitmap.allocPixels(
      SkImageInfo::Make(w, h, kRGBA_8888_SkColorType, kPremul_SkAlphaType));
  SkCanvas cpu(bitmap);
  scene(&cpu);
  unsigned ink = 0, diff = 0;
  for (unsigned y = 0; y < h; ++y) {
    for (unsigned x = 0; x < w; ++x) {
      auto pixel = data.data() + pitch * y + 4 * x;
      if (y >= 32 && pixel[0])
        ++ink;
      // The diagonal x+2y=112 cuts the two edge pixels in each
      // scanline into 3/4 and 1/4 coverage. Text uses CPU raster as oracle.
      unsigned char expected[4] = {0, 0, 0, 255};
      if (x >= 8 && x < 32 && y >= 8 && y < 24)
        expected[0] = 255;
      if (x >= 104 && x < 112 && y >= 8 && y < 16) {
        if (x < 108 && y < 12)
          expected[0] = expected[1] = 255;
        else
          expected[2] = 255;
      }
      if (x >= 48 && y >= 8 && x + 2 * y < 112)
        expected[1] = x + 2 * y == 111 ? 64 : x + 2 * y == 110 ? 191 : 255;
      if (y >= 32)
        std::memcpy(expected, bitmap.getAddr32(x, y), 4);
      if (std::memcmp(pixel, expected, 4)) {
        if (!diff)
          std::fprintf(stderr, "first mismatch %u,%u RGBA %u %u %u %u\n", x, y,
                       pixel[0], pixel[1], pixel[2], pixel[3]);
        ++diff;
      }
    }
  }
  std::printf("Offscreen: %u differing pixels, %u text pixels\n", diff, ink);
  REQUIRE(diff == 0 && ink > 100);
  return true;
}

bool draw(Context &context, const wgpu::Instance &instance,
          const wgpu::Device &device) {
  wgpu::TextureDescriptor desc{};
  desc.size = {w, h, 1};
  desc.format = wgpu::TextureFormat::RGBA8Unorm;
  desc.usage = wgpu::TextureUsage::RenderAttachment |
               wgpu::TextureUsage::CopySrc |
               wgpu::TextureUsage::TextureBinding | wgpu::TextureUsage::CopyDst;
  auto texture = device.CreateTexture(&desc);
  RecorderOptions options;
  options.fRequireOrderedRecordings = true;
  auto recorder = context.makeRecorder(options);
  REQUIRE(texture && recorder);
  auto backend = BackendTextures::MakeDawn(texture.Get());
  auto surface =
      SkSurfaces::WrapBackendTexture(recorder.get(), backend, nullptr, nullptr);
  REQUIRE(surface);
  return sceneTest(context, recorder.get(), surface.get(), [&](Pixels &pixels) {
    wgpu::BufferDescriptor bufferDesc{};
    bufferDesc.size = pitch * h;
    bufferDesc.usage = wgpu::BufferUsage::CopyDst | wgpu::BufferUsage::MapRead;
    auto buffer = device.CreateBuffer(&bufferDesc);
    auto encoder = device.CreateCommandEncoder();
    wgpu::TexelCopyTextureInfo src{};
    src.texture = texture;
    wgpu::TexelCopyBufferInfo dst{};
    dst.buffer = buffer;
    dst.layout.bytesPerRow = pitch;
    encoder.CopyTextureToBuffer(&src, &dst, &desc.size);
    auto cmd = encoder.Finish();
    device.GetQueue().Submit(1, &cmd);
    bool mapped = false;
    auto future = buffer.MapAsync(
        wgpu::MapMode::Read, 0, pitch * h, wgpu::CallbackMode::WaitAnyOnly,
        [&mapped](wgpu::MapAsyncStatus status, wgpu::StringView) {
          mapped = status == wgpu::MapAsyncStatus::Success;
        });
    REQUIRE(instance.WaitAny(future, UINT64_MAX) == wgpu::WaitStatus::Success &&
            mapped);
    auto data =
        static_cast<const unsigned char *>(buffer.GetConstMappedRange());
    REQUIRE(data);
    std::memcpy(pixels.data(), data, pixels.size());
    buffer.Unmap();
    return true;
  });
}

// Owned by one Dawn device generation. Retain the WebGPU object so a
// recycled DXGI handle cannot masquerade as the same fence.
struct ReturnFence {
  wgpu::SharedFence identity;
  ComPtr<ID3D12Fence> native;
  unsigned opens = 0;
};

struct QueueTrace {
  struct FrameTiming {
    uint64_t elapsedNS = 0;
    double hostUS = 0, producerUS = 0;
  };
  std::array<FrameTiming, 8> frames{};
  unsigned count = 0;
};

struct PanelBatch {
  const graphics::PreparePanel &prepare;
  const graphics::PaintPanel &paint;
  const graphics::PanelCallback &accept;
  const graphics::PanelCallback &retire;
  std::shared_ptr<nucleus::skia::Recorder::Impl> recorder;
  unsigned submitted = 0, verified = 0;
};

struct GraphiteOverlay {
  // The observer holds the final presented image of each device until both
  // compositor and virtual display captures have completed. Keep pumping
  // the owning thread while the observer samples the output.
  static bool observePresentation(unsigned generationColor) {
    if (!GetEnvironmentVariableW(L"NUCLEUS_WINDOWS_CAPTURE", nullptr, 0))
      return true;
    char path[96];
    std::snprintf(path, sizeof(path), "Z:\\tmp\\capture\\ready-%u", generationColor);
    HANDLE ready = CreateFileA(path, GENERIC_WRITE, 0, nullptr, CREATE_NEW,
                               FILE_ATTRIBUTE_NORMAL, nullptr);
    REQUIRE(ready != INVALID_HANDLE_VALUE);
    CloseHandle(ready);
    std::snprintf(path, sizeof(path), "Z:\\tmp\\capture\\ack-%u", generationColor);
    const auto deadline = GetTickCount64() + 20000;
    while (GetTickCount64() < deadline) {
      if (GetFileAttributesA(path) != INVALID_FILE_ATTRIBUTES)
        return true;
      MSG message;
      while (PeekMessageW(&message, nullptr, 0, 0, PM_REMOVE)) {
        if (message.message == WM_QUIT) {
          PostQuitMessage(static_cast<int>(message.wParam));
          return false;
        }
        TranslateMessage(&message);
        DispatchMessageW(&message);
      }
      MsgWaitForMultipleObjects(0, nullptr, FALSE, 20, QS_ALLINPUT);
    }
    std::fprintf(stderr, "Timed out waiting for %s\n", path);
    return false;
  }

  static constexpr unsigned panelWidth = 384, panelHeight = 224, panelLeft = 80;
  using ImportedFence = wgpu::SharedFence;
  static constexpr bool blended = true;
  Context &context;
  const wgpu::Device &device;
  ReturnFence &returned;
  PanelBatch &panels;
  QueueTrace *trace;
  bool showPanel = false;
  unsigned panelIndex = 0;
  QueueTrace::FrameTiming *frame = nullptr;
  wgpu::SharedTextureMemory memory;
  wgpu::Texture texture;
  wgpu::SharedTextureMemoryEndAccessState end;
  ComPtr<ID3D12Fence> finished;
  trial::OverlayTiming sample;

  bool acceptPanel(unsigned index) {
    return panelIndex == index && panels.accept(index);
  }

  bool preparePanel(unsigned index) {
    return panels.submitted == index &&
           panels.prepare(nucleus::skia::Recorder(panels.recorder), index);
  }

  int importFence(ID3D12Device *, HANDLE shared, ImportedFence &imported) {
    wgpu::SharedFenceDXGISharedHandleDescriptor handle{};
    handle.handle = shared;
    wgpu::SharedFenceDescriptor desc{};
    desc.nextInChain = &handle;
    imported = device.ImportSharedFence(&desc);
    return imported ? 0 : __LINE__;
  }

  int prepare(ID3D12Device *, ID3D12Resource *target,
              D3D12_CPU_DESCRIPTOR_HANDLE) {
    memory = trial::importTarget(device, target);
    wgpu::SharedTextureMemoryProperties props{};
    if (!memory || memory.GetProperties(&props) != wgpu::Status::Success ||
        props.format != wgpu::TextureFormat::RGBA8Unorm ||
        !(props.usage & wgpu::TextureUsage::RenderAttachment))
      return __LINE__;
    texture = memory.CreateTexture();
    return texture ? 0 : __LINE__;
  }

  int submit(ID3D12CommandQueue *queue, const ImportedFence &ready,
             uint64_t value, bool measure) {
    using Clock = trial::OverlayTiming::Clock;
    if (showPanel &&
        (panels.submitted >= 8 || texture.GetWidth() != panelWidth ||
         texture.GetHeight() != panelHeight))
      return __LINE__;
    if (measure && trace) {
      if (trace->count >= trace->frames.size())
        return __LINE__;
      frame = &trace->frames[trace->count++];
      sample.elapsedNS = &frame->elapsedNS;
    }
    if (measure)
      sample.start = Clock::now();
    // Keep this slot's references through retirement even if the other
    // slot receives a different fence.
    finished.Reset();
    end = {};
    if (measure)
      sample.released = Clock::now();
    wgpu::SharedTextureMemoryBeginAccessDescriptor begin{};
    begin.initialized = true;
    begin.fenceCount = begin.signaledValueCount = 1;
    begin.fences = &ready;
    begin.signaledValues = &value;
    if (memory.BeginAccess(texture, &begin) != wgpu::Status::Success)
      return __LINE__;
    if (measure)
      sample.access = Clock::now();
    std::optional<trial::PanelDraw> panel;
    if (showPanel) {
      panelIndex = panels.submitted++;
      panel.emplace(trial::PanelDraw{panels.paint, panelIndex, panels.recorder});
    }
    bool submitted = trial::submitOverlay(context, texture,
                                          measure ? &sample : nullptr, panel);
    if (measure)
      sample.submit = Clock::now();
    if (memory.EndAccess(texture, &end) != wgpu::Status::Success ||
        !submitted || !end.initialized || end.fenceCount != 1 ||
        end.signaledValueCount != 1 || !end.signaledValues[0])
      return __LINE__;
    if (measure)
      sample.end = Clock::now();
    if (!end.fences[0])
      return __LINE__;
    if (returned.identity.Get() != end.fences[0].Get()) {
      ComPtr<ID3D12Device> owner;
      CHECK(queue->GetDevice(IID_PPV_ARGS(&owner)));
      wgpu::SharedFenceDXGISharedHandleExportInfo result{};
      wgpu::SharedFenceExportInfo exported{};
      exported.nextInChain = &result;
      end.fences[0].ExportInfo(&exported);
      if (exported.type != wgpu::SharedFenceType::DXGISharedHandle ||
          !result.handle)
        return __LINE__;
      // The exported handle is borrowed from end.fences[0].
      if (measure)
        sample.exported = Clock::now();
      CHECK(owner->OpenSharedHandle(result.handle, IID_PPV_ARGS(&finished)));
      returned.identity = end.fences[0];
      returned.native = finished;
      ++returned.opens;
    } else {
      if (measure)
        sample.exported = Clock::now();
      finished = returned.native;
    }
    if (measure)
      sample.opened = Clock::now();
    CHECK(queue->Wait(finished.Get(), end.signaledValues[0]));
    if (measure)
      sample.wait = Clock::now();
    return 0;
  }

  bool verifyPanel(const void *bytes, unsigned stride, unsigned char red,
                   unsigned char green, unsigned char blue) {
    // Build the CPU reference from retirement order, independently of Swift
    // geometry, frame slot and uploaded colors. Never replay the submitted
    // list.
    const unsigned index = panels.verified;
    REQUIRE(index < 8);
    constexpr int progress[] = {0, 3, 48, 105, 135, 192, 192, 240};
    SkBitmap bitmap;
    bitmap.allocPixels(SkImageInfo::Make(
        panelWidth, panelHeight, kRGBA_8888_SkColorType, kPremul_SkAlphaType));
    SkCanvas cpu(bitmap);
    cpu.clear(SkColorSetRGB(red, green, blue));
    std::array<bool, panelWidth * panelHeight> edges{};
    auto rect = [&](int l, int t, int r, int b, int radius, SkColor color,
                    int clip = panelWidth) {
      const unsigned rgb[] = {SkColorGetR(color), SkColorGetG(color),
                              SkColorGetB(color)};
      for (int y = t; y < b; ++y) {
        for (int x = l; x < r && x < clip; ++x) {
          float dx = std::max(0.f, radius - 0.5f - std::min(x - l, r - 1 - x));
          float dy = std::max(0.f, radius - 0.5f - std::min(y - t, b - 1 - y));
          float distance = std::sqrt(dx * dx + dy * dy);
          float coverage = std::clamp(radius + 0.5f - distance, 0.f, 1.f);
          // Graphite can soften the straight parts of a rounded outline
          // as well as its corners. Mark only the one-pixel contour.
          if (std::abs(distance - radius) < 1)
            edges[y * panelWidth + x] = true;
          auto pixel = static_cast<unsigned char *>(bitmap.getAddr(x, y));
          for (unsigned channel = 0; channel < 3; ++channel)
            pixel[channel] = std::lround(coverage * rgb[channel] +
                                         (1 - coverage) * pixel[channel]);
        }
      }
    };
    rect(80, 12, 368, 212, 16, 0xff182234);
    // The two halves of the badge change independently. Source replacement
    // and local paint damage coincide only at frame four.
    for (int y = 32; y < 40; ++y) {
      for (int x = 288; x < 304; ++x) {
        bool bright = ((x < 296) == (y < 36)) != (index == 4 || index == 5);
        *bitmap.getAddr32(x, y) = bright ? 0xff00ffffu : 0xffff00ffu;
      }
    }
    const bool active = index == 1 || index == 2 || (index >= 4 && index <= 6);
    for (int y = 32; y < 40; ++y)
      for (int x = 312; x < 328; ++x)
        *bitmap.getAddr32(x, y) = active ? 0xff00ff00u : 0xff0000ffu;
    // Frame six changes only the image resource, keeping frame five's UI.
    int top = (index & 1) || index == 6 ? 100 : 60;
    rect(96, top, 352, top + 38, 8, 0xff2e405a);
    const bool on = index == 2 || index == 3 || index == 7;
    const SkColor track = on ? 0xff38bda6 : 0xff53647b;
    rect(302, 68, 340, 90, 11, track);
    int thumb = on ? 321 : 305;
    rect(thumb, 71, thumb + 16, 87, 8, SK_ColorWHITE);
    rect(104, 176, 344, 188, 6, 0xff53647b);
    rect(104, 176, 344, 188, 6, 0xff38bda6, 104 + progress[index]);
    std::vector<unsigned char> background(bitmap.computeByteSize());
    std::memcpy(background.data(), bitmap.getPixels(), background.size());
    // Shape separate CPU paragraphs without reading Swift commands, metrics
    // or handles. Both paths use the same bundled typeface and shaping engine.
    auto label = [&](const char *value, float x, float baseline) {
      using namespace skia::textlayout;
      TextStyle style;
      style.setFontFamilies({SkString("Panel Roboto")});
      style.setFontSize(16);
      style.setColor(SK_ColorWHITE);
      style.setLocale(SkString("en"));
      style.setFontHinting(SkFontHinting::kNone);
      ParagraphStyle paragraph;
      paragraph.turnHintingOff();
      paragraph.setTextStyle(style);
      auto builder = ParagraphBuilder::make(
          paragraph, nucleus::text::sharedFontCollection(),
          nucleus::text::sharedUnicode());
      REQUIRE(builder);
      builder->addText(value);
      auto reference = builder->Build();
      REQUIRE(reference);
      reference->layout(180);
      REQUIRE(reference->lineNumber() == 1 && !reference->unresolvedGlyphs());
      reference->paint(&cpu, x, baseline - reference->getAlphabeticBaseline());
      return true;
    };
    REQUIRE(label("Transfers", 104, 44));
    REQUIRE(label("Automatic sync", 108, 85));
    REQUIRE(label("Downloads", 108, 125));
    unsigned mismatches = 0, ink = 0, peak = 0, deviations = 0, clipPeak = 0;
    unsigned glyphPeak = 0, glyphDifferences = 0, togglePeak = 0;
    for (unsigned y = 0; y < panelHeight; ++y) {
      auto row = static_cast<const unsigned char *>(bytes) + stride * y;
      for (unsigned x = panelLeft; x < panelWidth; ++x) {
        const auto *pixel = row + 4 * x;
        const auto *expected =
            static_cast<const unsigned char *>(bitmap.getAddr(x, y));
        if (x < 290 && pixel[0] == 255 && pixel[1] == 255 && pixel[2] == 255)
          ++ink;
        if (std::memcmp(pixel, expected, 4)) {
          unsigned delta = 0;
          for (unsigned i = 0; i < 3; ++i)
            delta = std::max(delta,
                             unsigned(std::abs(int(pixel[i]) - expected[i])));
          if (std::memcmp(expected,
                          background.data() + y * bitmap.rowBytes() + 4 * x,
                          4)) {
            glyphPeak = std::max(glyphPeak, delta);
            ++glyphDifferences;
            // Grayscale glyph blends round differently on the CPU and GPU.
            // Keep solid interiors and all alpha channels exact.
            if (delta == 1 && pixel[3] == 255 &&
                (expected[0] != 255 || expected[1] != 255 ||
                 expected[2] != 255))
              continue;
          }
          // A rounded draw clipped by Graphite can soften the last included
          // column. The first excluded column must still match the rail.
          if (progress[index] > 0 && progress[index] < 240 &&
              x == 103u + progress[index] && y >= 176 && y < 188 &&
              delta <= 16 && pixel[3] == 255 && !edges[y * panelWidth + x]) {
            clipPeak = std::max(clipPeak, delta);
            continue;
          }
          // Toggle draws two paths. Test their partially covered pixels
          // against the known foreground/background colors at quarter
          // coverage steps. Keep all fully covered pixels exact.
          if (x >= 302 && x < 340 && y >= 68 && y < 90 && pixel[3] == 255) {
            const float cx = float(x) + 0.5f, cy = float(y) + 0.5f;
            const float thumbCoverage =
                8.5f - std::hypot(cx - thumb - 8, cy - 79);
            const bool onThumb = thumbCoverage > 0;
            const float coverage =
                onThumb ? thumbCoverage
                        : 11.5f - std::hypot(cx - std::clamp(cx, 313.f, 329.f),
                                             cy - 79);
            const SkColor under = onThumb       ? track
                                  : top == 100  ? 0xff182234
                                                : 0xff2e405a;
            const SkColor over = onThumb ? SK_ColorWHITE : track;
            bool matched = false;
            for (int step = 0; coverage > 0 && coverage < 1 && step <= 4;
                 ++step) {
              float a = step * 0.25f;
              if (std::abs(a - coverage) > 0.25f)
                continue;
              matched = true;
              for (int i = 0; i < 3; ++i) {
                int shift = 16 - i * 8;
                float bg = (under >> shift) & 255, fg = (over >> shift) & 255;
                matched &=
                    std::abs(pixel[i] - std::lround(bg + (fg - bg) * a)) <= 1;
              }
              if (matched)
                break;
            }
            if (matched) {
              togglePeak = std::max(togglePeak, delta);
              continue;
            }
          } else if (edges[y * panelWidth + x] && delta <= 32 &&
                     pixel[3] == 255) {
            peak = std::max(peak, delta);
            ++deviations;
            continue;
          }
          if (mismatches++ < 4)
            std::fprintf(stderr,
                         "Panel %u mismatch %u,%u RGB delta %u alpha %u actual "
                         "%u %u %u expected %u %u %u\n",
                         index, x, y, delta, pixel[3], pixel[0], pixel[1],
                         pixel[2], expected[0], expected[1], expected[2]);
        }
      }
    }
    std::printf("Text: %u differences, peak %u, toggle peak %u\n",
                glyphDifferences, glyphPeak, togglePeak);
    std::printf("Panel %u: %u errors, %u text pixels, %u contour differences, "
                "peak %u, clip peak %u\n",
                index, mismatches, ink, deviations, peak, clipPeak);
    REQUIRE(!mismatches && ink > 100);
    if (index == 7 &&
        GetEnvironmentVariableW(L"NUCLEUS_WINDOWS_CAPTURE", nullptr, 0)) {
      char path[96];
      std::snprintf(path, sizeof(path), "Z:\\tmp\\capture\\panel-%u.rgba",
                    unsigned(red));
      FILE *file = nullptr;
      REQUIRE(!fopen_s(&file, path, "wb") && file);
      bool written = true;
      for (unsigned y = 0; y < panelHeight && written; ++y) {
        auto *row = static_cast<const unsigned char *>(bytes) + stride * y;
        written = std::fwrite(row, 4, panelWidth, file) == panelWidth;
      }
      REQUIRE(!std::fclose(file) && written);
    }
    REQUIRE(panelIndex == index && panels.retire(panelIndex));
    ++panels.verified;
    return true;
  }

  void report(double hostUS, double producerUS) const {
    if (frame) {
      frame->hostUS = hostUS;
      frame->producerUS = producerUS;
    }
    using Micros = std::chrono::duration<double, std::micro>;
    std::printf("Fence CPU us %.3f %.3f %.3f %.3f\n",
                Micros(sample.released - sample.start).count(),
                Micros(sample.exported - sample.end).count(),
                Micros(sample.opened - sample.exported).count(),
                Micros(sample.wait - sample.opened).count());
    auto us = [](auto delta) {
      return std::chrono::duration<double, std::micro>(delta).count();
    };
    std::printf(
        "Overlay CPU us %.3f %.3f %.3f %.3f %.3f %.3f %.3f\n",
        us(sample.access - sample.start), us(sample.record - sample.access),
        us(sample.insert - sample.record), us(sample.submit - sample.insert),
        us(sample.end - sample.submit), us(sample.wait - sample.end),
        us(sample.wait - sample.start));
  }
};

bool rejectUnsupported(const wgpu::Instance &instance,
                       const wgpu::Device &device,
                       dawn::native::Adapter &adapter) {
  auto owner = dawn::native::d3d12::GetD3D12Device(device.Get());
  D3D12_HEAP_PROPERTIES heap{};
  heap.Type = D3D12_HEAP_TYPE_DEFAULT;
  D3D12_RESOURCE_DESC desc{};
  desc.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
  desc.Width = desc.Height = 16;
  desc.DepthOrArraySize = desc.MipLevels = desc.SampleDesc.Count = 1;
  desc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
  desc.Flags = D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET;
  ComPtr<ID3D12Resource> target;
  REQUIRE(SUCCEEDED(owner->CreateCommittedResource(
      &heap, D3D12_HEAP_FLAG_NONE, &desc, D3D12_RESOURCE_STATE_COMMON, nullptr,
      IID_PPV_ARGS(&target))));
  REQUIRE(!trial::importTarget(device, target.Get()));
  // Reproduce the underlying failure separately from the live frame device.
  auto rejected = std::make_shared<bool>(false);
  wgpu::DeviceDescriptor request{};
  const auto feature = wgpu::FeatureName::SharedTextureMemoryD3D12Resource;
  request.requiredFeatures = &feature;
  request.requiredFeatureCount = 1;
  request.SetDeviceLostCallback(
      wgpu::CallbackMode::WaitAnyOnly,
      [rejected](const wgpu::Device &, wgpu::DeviceLostReason reason,
                 wgpu::StringView msg) {
        *rejected = reason == wgpu::DeviceLostReason::Unknown &&
                    std::string_view(msg.data, msg.length)
                            .find("ALLOW_SIMULTANEOUS_ACCESS") !=
                        std::string_view::npos;
      });
  auto disposable = wgpu::Device::Acquire(adapter.CreateDevice(&request));
  REQUIRE(disposable);
  auto other = dawn::native::d3d12::GetD3D12Device(disposable.Get());
  ComPtr<ID3D12Resource> bad;
  REQUIRE(SUCCEEDED(other->CreateCommittedResource(
      &heap, D3D12_HEAP_FLAG_NONE, &desc, D3D12_RESOURCE_STATE_COMMON, nullptr,
      IID_PPV_ARGS(&bad))));
  dawn::native::d3d12::SharedTextureMemoryD3D12ResourceDescriptor resource;
  resource.resource = bad;
  wgpu::SharedTextureMemoryDescriptor invalid{};
  invalid.nextInChain = &resource;
  auto loss = disposable.GetLostFuture();
  auto unused = disposable.ImportSharedTextureMemory(&invalid);
  REQUIRE(instance.WaitAny(loss, 5000000000ULL) == wgpu::WaitStatus::Success &&
          *rejected);
  REQUIRE(SUCCEEDED(other->GetDeviceRemovedReason()));
  std::puts(
      "Rejected non-shareable texture; raw import lost disposable Dawn device");
  return true;
}

#ifdef SK_VULKAN
struct VulkanSession {
  HMODULE loader = LoadLibraryW(L"vulkan-1.dll");
  VkInstance instance{};
  VkDevice device{};
  PFN_vkDestroyInstance destroyInstance{};
  PFN_vkDestroyDevice destroyDevice{};
  ~VulkanSession() {
    if (device && destroyDevice)
      destroyDevice(device, nullptr);
    if (instance && destroyInstance)
      destroyInstance(instance, nullptr);
    if (loader)
      FreeLibrary(loader);
  }
};

bool vulkan() {
  REQUIRE(!GetModuleHandleW(L"d3d12.dll"));
  VulkanSession session;
  REQUIRE(session.loader);
  auto get = reinterpret_cast<PFN_vkGetInstanceProcAddr>(
      GetProcAddress(session.loader, "vkGetInstanceProcAddr"));
  REQUIRE(get);
  auto &instance = session.instance;
  auto &device = session.device;
#define PROC(fn)                                                               \
  auto fn = reinterpret_cast<PFN_##fn>(get(instance, #fn));                    \
  REQUIRE(fn)
  PROC(vkCreateInstance);
  VkApplicationInfo app{VK_STRUCTURE_TYPE_APPLICATION_INFO};
  app.apiVersion = VK_API_VERSION_1_3;
  VkInstanceCreateInfo create{VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO};
  create.pApplicationInfo = &app;
  REQUIRE(vkCreateInstance(&create, nullptr, &instance) == VK_SUCCESS);
  PROC(vkDestroyInstance);
  session.destroyInstance = vkDestroyInstance;
  PROC(vkEnumeratePhysicalDevices);
  PROC(vkGetPhysicalDeviceProperties);
  PROC(vkGetPhysicalDeviceQueueFamilyProperties);
  PROC(vkGetPhysicalDeviceFeatures2);
  PROC(vkCreateDevice);
  PROC(vkGetDeviceProcAddr);
  PROC(vkDestroyDevice);
  PROC(vkGetDeviceQueue);
#undef PROC
  VkPhysicalDevice gpu{};
  uint32_t count = 1;
  REQUIRE(vkEnumeratePhysicalDevices(instance, &count, &gpu) == VK_SUCCESS &&
          count == 1);
  VkPhysicalDeviceProperties properties{};
  vkGetPhysicalDeviceProperties(gpu, &properties);
  REQUIRE(properties.vendorID == 0x10de &&
          properties.apiVersion >= app.apiVersion);
  vkGetPhysicalDeviceQueueFamilyProperties(gpu, &count, nullptr);
  std::vector<VkQueueFamilyProperties> queues(count);
  vkGetPhysicalDeviceQueueFamilyProperties(gpu, &count, queues.data());
  uint32_t index = 0;
  while (index < count && !(queues[index].queueFlags & VK_QUEUE_GRAPHICS_BIT))
    ++index;
  REQUIRE(index < count);
  VkPhysicalDeviceFeatures2 features{
      VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2};
  vkGetPhysicalDeviceFeatures2(gpu, &features);
  float priority = 1;
  VkDeviceQueueCreateInfo q{VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO};
  q.queueFamilyIndex = index;
  q.queueCount = 1;
  q.pQueuePriorities = &priority;
  VkDeviceCreateInfo dev{VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, &features};
  dev.queueCreateInfoCount = 1;
  dev.pQueueCreateInfos = &q;
  REQUIRE(vkCreateDevice(gpu, &dev, nullptr, &device) == VK_SUCCESS);
  session.destroyDevice = vkDestroyDevice;
  skgpu::VulkanExtensions extensions;
  skgpu::VulkanBackendContext backend{};
  backend.fInstance = instance;
  backend.fPhysicalDevice = gpu;
  backend.fDevice = device;
  backend.fGraphicsQueueIndex = index;
  vkGetDeviceQueue(device, index, 0, &backend.fQueue);
  backend.fDeviceFeatures2 = &features;
  backend.fMaxAPIVersion = app.apiVersion;
  backend.fGetProc = [=](const char *name, VkInstance i, VkDevice d) {
    return d ? vkGetDeviceProcAddr(d, name) : get(i, name);
  };
  extensions.init(backend.fGetProc, instance, gpu, 0, nullptr, 0, nullptr);
  backend.fVkExtensions = &extensions;
  backend.fMemoryAllocator =
      skgpu::VulkanMemoryAllocators::Make(backend, skgpu::ThreadSafe::kNo);
  REQUIRE(backend.fMemoryAllocator);
  auto context = ContextFactory::MakeVulkan(backend, ContextOptions{});
  REQUIRE(context);
  RecorderOptions options;
  options.fRequireOrderedRecordings = true;
  auto recorder = context->makeRecorder(options);
  REQUIRE(recorder);
  auto info =
      SkImageInfo::Make(w, h, kRGBA_8888_SkColorType, kPremul_SkAlphaType);
  auto surface = SkSurfaces::RenderTarget(recorder.get(), info);
  REQUIRE(surface);
  std::printf("Vulkan adapter %s\n", properties.deviceName);
  REQUIRE(
      sceneTest(*context, recorder.get(), surface.get(), [&](Pixels &pixels) {
        std::unique_ptr<const SkImage::AsyncReadResult> result;
        context->asyncRescaleAndReadPixels(
            surface.get(), info, SkIRect::MakeWH(w, h),
            SkImage::RescaleGamma::kSrc, SkImage::RescaleMode::kNearest,
            [](void *p, std::unique_ptr<const SkImage::AsyncReadResult> data) {
              *static_cast<decltype(result) *>(p) = std::move(data);
            },
            &result);
        REQUIRE(context->submit(SyncToCpu::kYes) && result);
        for (unsigned y = 0; y < h; ++y)
          std::memcpy(pixels.data() + y * pitch,
                      static_cast<const char *>(result->data(0)) +
                          y * result->rowBytes(0),
                      pitch);
        return true;
      }));
  return !GetModuleHandleW(L"d3d12.dll");
}
#endif

bool probe(const graphics::PreparePanel &preparePanel,
           const graphics::PaintPanel &paintPanel,
           const graphics::PanelCallback &acceptPanel,
           const graphics::PanelCallback &retirePanel,
           const graphics::ReleasePanel &releasePanel) {
  wgpu::InstanceDescriptor desc{};
  // Dawn guards raw D3D12 resource imports. Only pass our own device's
  // resources.
  const char *enabled[] = {"allow_unsafe_apis"};
  wgpu::DawnTogglesDescriptor toggles{};
  toggles.enabledToggles = enabled;
  toggles.enabledToggleCount = 1;
  desc.nextInChain = &toggles;
  const auto timed = wgpu::InstanceFeatureName::TimedWaitAny;
  desc.requiredFeatures = &timed;
  desc.requiredFeatureCount = 1;
  dawn::native::Instance native(&desc);
  wgpu::Instance instance(native.Get());
  wgpu::RequestAdapterOptions options{};
  options.backendType = wgpu::BackendType::D3D12;
  // WaitAnyOnly callbacks run on the thread draining this generation.
  struct Lifetime {
    unsigned generation = 1;
    unsigned retired = 0;
    unsigned published = 0;
  };
  auto lifetime = std::make_shared<Lifetime>();
  wgpu::Future stale{};
  constexpr char graphite[] = "graphite";
  char mode[sizeof(graphite)]{};
  const auto length = GetEnvironmentVariableA("NUCLEUS_WINDOWS_COPY_TIMING",
                                              mode, sizeof(mode));
  const bool traceGPU =
      length == sizeof(graphite) - 1 && std::strcmp(mode, graphite) == 0;
  for (unsigned generation = 1; generation <= 2; ++generation) {
    REQUIRE(lifetime->generation == generation);
    auto adapters = native.EnumerateAdapters(&options);
    REQUIRE(!adapters.empty());
    wgpu::Adapter adapter(adapters.front().Get());
    wgpu::AdapterInfo props{};
    REQUIRE(adapter.GetInfo(&props) == wgpu::Status::Success);
    std::printf("Adapter %.*s\n", int(props.device.length), props.device.data);
    REQUIRE(props.backendType == wgpu::BackendType::D3D12 &&
            props.vendorID == 0x10de);
    wgpu::DeviceDescriptor request{};
    const wgpu::FeatureName features[] = {
        wgpu::FeatureName::SharedTextureMemoryD3D12Resource,
        wgpu::FeatureName::SharedFenceDXGISharedHandle,
        wgpu::FeatureName::TimestampQuery};
    request.requiredFeatures = features;
    request.requiredFeatureCount = std::size(features) - (traceGPU ? 0 : 1);
    for (size_t i = 0; i < request.requiredFeatureCount; ++i)
      REQUIRE(adapter.HasFeature(features[i]));
    wgpu::DawnTogglesDescriptor precision{};
    const char *disabled[] = {"timestamp_quantization"};
    if (traceGPU) {
      precision.disabledToggles = disabled;
      precision.disabledToggleCount = 1;
      request.nextInChain = &precision;
    }
    request.SetDeviceLostCallback(
        wgpu::CallbackMode::WaitAnyOnly,
        [lifetime, generation](const wgpu::Device &,
                               wgpu::DeviceLostReason reason,
                               wgpu::StringView msg) {
          std::printf("Device loss %u: %.*s\n", unsigned(reason),
                      int(msg.length), msg.data);
          if (reason == wgpu::DeviceLostReason::Unknown &&
              lifetime->generation == generation)
            ++lifetime->generation;
        });
    request.SetUncapturedErrorCallback([](const wgpu::Device &, wgpu::ErrorType,
                                          wgpu::StringView msg) {
      failed = true;
      std::fprintf(stderr, "WebGPU error: %.*s\n", int(msg.length), msg.data);
    });
    auto device =
        wgpu::Device::Acquire(adapters.front().CreateDevice(&request));
    REQUIRE(device);
    bool dxc = false;
    for (auto toggle : dawn::native::GetTogglesUsed(device.Get()))
      if (!std::strcmp(toggle, "use_dxc"))
        dxc = true;
    REQUIRE(dxc && GetModuleHandleW(L"dxcompiler.dll"));
    std::puts("Dawn DXC active");
    // Completion can outlive a frame slot. Keep storage through context
    // teardown.
    QueueTrace trace;
    auto context = trial::create(instance, device);
    REQUIRE(context);
    REQUIRE(draw(*context, instance, device));
    if (generation == 1) {
      auto controlAdapters = native.EnumerateAdapters(&options);
      REQUIRE(!controlAdapters.empty());
      REQUIRE(rejectUnsupported(instance, device, controlAdapters.front()));
    }
    {
      auto owner = dawn::native::d3d12::GetD3D12Device(device.Get());
      REQUIRE(owner);
      ReturnFence returned;
      PanelBatch panels{preparePanel, paintPanel, acceptPanel, retirePanel,
                        std::make_shared<nucleus::skia::Recorder::Impl>()};
      panels.recorder->recorder = context->makeRecorder();
      REQUIRE(panels.recorder->recorder);
      int status = nucleus::skia::interopOr(-1, [&] {
        return verifyFrame(
            owner.Get(),
            [&] {
              return GraphiteOverlay{*context, device, returned, panels,
                                     traceGPU ? &trace : nullptr};
            },
            generation == 1 ? 37 : 67, 113, 201);
      });
      // Drain and release cached images before destroying this generation,
      // including when recording or verification failed.
      bool drained = nucleus::skia::interopOr(
          false, [&] { return context->submit(SyncToCpu::kYes); });
      bool released = releasePanel();
      if (status)
        std::fprintf(stderr, "frame failed at %d\n", status);
      REQUIRE(drained && released);
      REQUIRE(!status && !context->hasUnfinishedGpuWork());
      REQUIRE(panels.submitted == 8 && panels.verified == 8);
      if (traceGPU) {
        REQUIRE(trace.count == trace.frames.size());
        for (unsigned i = 0; i < trace.count; ++i) {
          const auto &frame = trace.frames[i];
          REQUIRE(frame.elapsedNS && frame.producerUS > 0 && frame.hostUS > 0);
          std::printf("Graphite trace us %u %u %.3f %.3f %.3f\n", generation,
                      i + 1, frame.hostUS, frame.elapsedNS / 1000.0,
                      frame.producerUS);
        }
      }
      std::printf("Generation %u opened %u return fences\n", generation,
                  returned.opens);
      REQUIRE(returned.opens == 1);
    }
    // Force a logical loss after queueing work, before polling its completion.
    wgpu::TextureDescriptor target{};
    target.format = wgpu::TextureFormat::RGBA8Unorm;
    target.size = {16, 16, 1};
    target.usage = wgpu::TextureUsage::RenderAttachment |
                   wgpu::TextureUsage::TextureBinding;
    auto pending = device.CreateTexture(&target);
    REQUIRE(trial::submitOverlay(*context, pending));
    auto complete = device.GetQueue().OnSubmittedWorkDone(
        wgpu::CallbackMode::WaitAnyOnly,
        [lifetime, generation = lifetime->generation,
         held = pending](wgpu::QueueWorkDoneStatus status, wgpu::StringView) {
          if (held)
            ++lifetime->retired;
          if (lifetime->generation == generation &&
              status == wgpu::QueueWorkDoneStatus::Success)
            ++lifetime->published;
        });
    pending = nullptr;
    auto loss = device.GetLostFuture();
    if (generation == 1) {
      device.ForceLoss(wgpu::DeviceLostReason::Unknown, "fixture loss");
      REQUIRE(instance.WaitAny(loss, UINT64_MAX) == wgpu::WaitStatus::Success &&
              lifetime->generation == 2);
      stale = complete;
      std::puts("Received forced device loss");
    } else {
      // The old future still owns its texture. Drain it only after the
      // replacement drew.
      REQUIRE(!lifetime->retired && !lifetime->published);
      REQUIRE(instance.WaitAny(stale, UINT64_MAX) == wgpu::WaitStatus::Success);
      REQUIRE(lifetime->retired == 1 && !lifetime->published);
      REQUIRE(instance.WaitAny(complete, UINT64_MAX) ==
              wgpu::WaitStatus::Success);
      REQUIRE(lifetime->retired == 2 && lifetime->published == 1);
      std::puts("Replacement device rendered and retired both generations");
    }
    context.reset();
    device.Destroy();
    if (generation == 2) {
      REQUIRE(instance.WaitAny(loss, UINT64_MAX) == wgpu::WaitStatus::Success);
      REQUIRE(lifetime->generation == 2);
    }
    instance.ProcessEvents();
  }
  return !failed;
}
} // namespace

bool graphics::hasCompiler() noexcept {
  return GetFileAttributesW(L"Z:\\tmp\\app\\dxcompiler.dll") !=
             INVALID_FILE_ATTRIBUTES &&
         GetFileAttributesW(L"Z:\\tmp\\app\\dxil.dll") !=
             INVALID_FILE_ATTRIBUTES;
}

bool graphics::hasLayout(uint64_t handle) noexcept {
  return bool(nucleus::text::lookupParagraph(handle));
}

bool graphics::prepareText() noexcept {
  return nucleus::skia::interopOr(false, [] {
    auto manager = nucleus::text::sharedFontMgr();
    auto collection = nucleus::text::sharedFontCollection();
    REQUIRE(manager && collection && nucleus::text::sharedUnicode());
    auto face = manager->makeFromFile("Z:\\tmp\\app\\Roboto-Regular.ttf");
    REQUIRE(face);
    auto assets = sk_make_sp<skia::textlayout::TypefaceFontProvider>();
    assets->registerTypeface(face, SkString("Panel Roboto"));
    collection->setAssetFontManager(assets);
    return true;
  });
}

bool graphics::hasVulkan() noexcept {
#ifdef SK_VULKAN
  return true;
#else
  return false;
#endif
}

bool graphics::drawVulkan() noexcept {
#ifdef SK_VULKAN
  return nucleus::skia::interopOr(false, vulkan);
#else
  return false;
#endif
}

bool graphics::drawD3D12(const PreparePanel &prepare,
                         const PaintPanel &paint,
                         const PanelCallback &accept,
                         const PanelCallback &retire,
                         const ReleasePanel &release) noexcept {
  if (!prepare || !paint || !accept || !retire || !release)
    return false;
  dawnProcSetProcs(&dawn::native::GetProcs());
  bool ok = nucleus::skia::interopOr(
      false, [&] { return probe(prepare, paint, accept, retire, release); });
  dawnProcSetProcs(nullptr);
  return ok && !failed;
}
