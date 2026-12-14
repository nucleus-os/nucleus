#pragma once
#include "Launch.hpp"
#include "include/core/SkCanvas.h"
#include "include/core/SkColorSpace.h"
#include "include/core/SkFont.h"
#include "include/core/SkSurface.h"
#include "include/gpu/graphite/BackendTexture.h"
#include "include/gpu/graphite/Context.h"
#include "include/gpu/graphite/ContextOptions.h"
#include "include/gpu/graphite/Recorder.h"
#include "include/gpu/graphite/Recording.h"
#include "include/gpu/graphite/Surface.h"
#include "include/gpu/graphite/dawn/DawnBackendContext.h"
#include "include/gpu/graphite/dawn/DawnGraphiteTypes.h"
#include <chrono>
#include <dawn/native/D3D12Backend.h>
#include <optional>

namespace trial {
using namespace skgpu::graphite;

// The client owns the context, the access interval and GPU retirement.
std::unique_ptr<Context> create(const wgpu::Instance &, const wgpu::Device &);
wgpu::SharedTextureMemory importTarget(const wgpu::Device &, ID3D12Resource *);
struct OverlayTiming {
  using Clock = std::chrono::steady_clock;
  // Borrowed until Graphite completion, independent of slot reuse.
  uint64_t *elapsedNS = nullptr;
  Clock::time_point start, released, access, record, insert, submit, end,
      exported, opened, wait;
};
struct PanelDraw {
  const graphics::PaintPanel &paint;
  unsigned index;
  std::shared_ptr<nucleus::skia::Recorder::Impl> recorder;
};
bool submitOverlay(Context &, const wgpu::Texture &, OverlayTiming * = nullptr,
                   std::optional<PanelDraw> = std::nullopt);
} // namespace trial
