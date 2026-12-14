#include "Graphite.hpp"
#include "DrawingPriv.hpp"

namespace trial {
std::unique_ptr<Context> create(const wgpu::Instance &instance,
                                const wgpu::Device &device) {
  DawnBackendContext backend{instance, device, device.GetQueue()};
  return ContextFactory::MakeDawn(backend, ContextOptions{});
}

wgpu::SharedTextureMemory importTarget(const wgpu::Device &device,
                                       ID3D12Resource *target) {
  auto native = dawn::native::d3d12::GetD3D12Device(device.Get());
  Microsoft::WRL::ComPtr<ID3D12Device> owner;
  if (!target || FAILED(target->GetDevice(IID_PPV_ARGS(&owner))) ||
      owner.Get() != native.Get())
    return {};
  // At this pin a bad resource can lose the Dawn device. Validate the
  // specific render-target contract before crossing the native boundary.
  const auto info = target->GetDesc();
  constexpr auto required = D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET |
                            D3D12_RESOURCE_FLAG_ALLOW_SIMULTANEOUS_ACCESS;
  if (info.Dimension != D3D12_RESOURCE_DIMENSION_TEXTURE2D ||
      info.MipLevels != 1 || info.DepthOrArraySize != 1 ||
      info.SampleDesc.Count != 1 || info.Format != DXGI_FORMAT_R8G8B8A8_UNORM ||
      (info.Flags & required) != required)
    return {};
  dawn::native::d3d12::SharedTextureMemoryD3D12ResourceDescriptor resource;
  resource.resource = target;
  wgpu::SharedTextureMemoryDescriptor desc{};
  desc.nextInChain = &resource;
  return device.ImportSharedTextureMemory(&desc);
}

// Only submit while the caller holds write access to the imported texture.
bool submitOverlay(Context &context, const wgpu::Texture &texture,
                   OverlayTiming *timing, std::optional<PanelDraw> panel) {
  // The persistent output surface records on the same recorder until the
  // generation drains. Controls outside the panel own a single recording.
  auto recordingOwner = panel ? panel->recorder
                              : std::make_shared<nucleus::skia::Recorder::Impl>();
  if (!panel)
    recordingOwner->recorder = context.makeRecorder();
  auto *recorder = recordingOwner->recorder.get();
  if (!recorder)
    return false;
  auto backend = BackendTextures::MakeDawn(texture.Get());
  auto surface =
      SkSurfaces::WrapBackendTexture(recorder, backend, nullptr, nullptr);
  if (!surface)
    return false;
  SkPaint paint;
  paint.setColor(SK_ColorMAGENTA);
  surface->getCanvas()->drawRect(SkRect::MakeLTRB(4, 2, 12, 10), paint);
  auto canvas = surface->getCanvas();
  canvas->save();
  canvas->clipRect(SkRect::MakeLTRB(6, 4, 10, 8));
  paint.setColor(SkColorSetARGB(128, 0, 0, 0));
  canvas->drawPaint(paint);
  canvas->restore();
  if (panel) {
    bool painted = nucleus::skia::interopOr(false, [&] {
      auto owner = std::make_shared<nucleus::skia::Surface::Impl>();
      owner->recorder = recordingOwner;
      owner->surface = surface;
      nucleus::skia::Surface target(std::move(owner));
      return panel->paint(nucleus::skia::Recorder(recordingOwner), target,
                          panel->index);
    });
    if (!painted)
      return false;
  }
  auto recording = recorder->snap();
  if (!recording)
    return false;
  InsertRecordingInfo info{};
  info.fRecording = recording.get();
  if (timing && timing->elapsedNS) {
    info.fGpuStatsFlags = skgpu::GpuStatsFlags::kElapsedTime;
    info.fFinishedContext = timing->elapsedNS;
    info.fFinishedWithStatsProc = [](void *data, skgpu::CallbackResult result,
                                     const skgpu::GpuStats &stats) {
      if (result == skgpu::CallbackResult::kSuccess)
        *static_cast<uint64_t *>(data) = stats.elapsedTime;
    };
  }
  if (timing)
    timing->record = OverlayTiming::Clock::now();
  if (!context.insertRecording(info))
    return false;
  if (timing)
    timing->insert = OverlayTiming::Clock::now();
  return context.submit();
}
} // namespace trial
