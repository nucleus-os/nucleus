#include "D3D12Probe.hpp"
#include "Frame.hpp"

namespace {
struct DirectOverlay {
  static constexpr bool blended = false;
  ID3D12CommandQueue *overlayQueue;
  ComPtr<ID3D12CommandAllocator> overlayAllocator;
  ComPtr<ID3D12GraphicsCommandList> overlay;
  ComPtr<ID3D12Fence> imported;

  int prepare(ID3D12Device *device, ID3D12Resource *target, ID3D12Fence *fence,
              D3D12_CPU_DESCRIPTOR_HANDLE handle) {
    D3D12_COMMAND_QUEUE_DESC q{};
    D3D12_RESOURCE_BARRIER barrier{};
    barrier.Transition.pResource = target;
    CHECK(device->CreateCommandAllocator(q.Type,
                                         IID_PPV_ARGS(&overlayAllocator)));
    CHECK(device->CreateCommandList(0, q.Type, overlayAllocator.Get(), nullptr,
                                    IID_PPV_ARGS(&overlay)));
    barrier.Transition.StateBefore = D3D12_RESOURCE_STATE_COMMON;
    barrier.Transition.StateAfter = D3D12_RESOURCE_STATE_RENDER_TARGET;
    overlay->ResourceBarrier(1, &barrier);
    // Straddle the triangle's left and top edges.
    const D3D12_RECT rect{4, 2, 12, 10};
    const float magenta[]{1, 0, 1, 1};
    overlay->ClearRenderTargetView(handle, magenta, 1, &rect);
    barrier.Transition.StateBefore = D3D12_RESOURCE_STATE_RENDER_TARGET;
    barrier.Transition.StateAfter = D3D12_RESOURCE_STATE_COMMON;
    overlay->ResourceBarrier(1, &barrier);
    CHECK(overlay->Close());
    HANDLE shared = nullptr;
    CHECK(device->CreateSharedHandle(fence, nullptr, GENERIC_ALL, nullptr,
                                     &shared));
    const auto opened =
        device->OpenSharedHandle(shared, IID_PPV_ARGS(&imported));
    CloseHandle(shared);
    CHECK(opened);
    return 0;
  }

  int submit(ID3D12CommandQueue *queue, UINT64 value, bool) {
    CHECK(overlayQueue->Wait(imported.Get(), value));
    ID3D12CommandList *overlayCommands[] = {overlay.Get()};
    overlayQueue->ExecuteCommandLists(1, overlayCommands);
    CHECK(overlayQueue->Signal(imported.Get(), value + 1));
    CHECK(queue->Wait(imported.Get(), value + 1));
    return 0;
  }
};
} // namespace

int graphics::verifyTriangle(unsigned char red, unsigned char green,
                             unsigned char blue) noexcept {
  ComPtr<ID3D12Device> device;
  CHECK(D3D12CreateDevice(nullptr, D3D_FEATURE_LEVEL_12_0,
                          IID_PPV_ARGS(&device)));
  D3D12_COMMAND_QUEUE_DESC q{};
  ComPtr<ID3D12CommandQueue> overlayQueue;
  CHECK(device->CreateCommandQueue(&q, IID_PPV_ARGS(&overlayQueue)));
  return verifyFrame(
      device.Get(), [&] { return DirectOverlay{overlayQueue.Get()}; }, red,
      green, blue);
}
