#pragma once
#include "pixel.h"
#include "vertex.h"
#include <chrono>
#include <cstdio>
#include <d3d12.h>
#include <dxgi1_4.h>
#include <windows.h>
#include <wrl/client.h>

using Microsoft::WRL::ComPtr;

struct ProbeWindow {
  HWND hwnd = CreateWindowExW(0, L"STATIC", L"DXGI probe",
                              WS_POPUP | WS_VISIBLE, 96, 96, 73, 41, nullptr,
                              nullptr, GetModuleHandleW(nullptr), nullptr);
  ~ProbeWindow() {
    if (hwnd)
      DestroyWindow(hwnd);
  }
};

#define CHECK(call)                                                            \
  do {                                                                         \
    HRESULT hr = (call);                                                       \
    if (FAILED(hr)) {                                                          \
      std::fprintf(stderr, "%s failed with 0x%08lx\n", #call,                  \
                   (unsigned long)hr);                                         \
      return __LINE__;                                                         \
    }                                                                          \
  } while (0)

// Keep both queues' resources alive through the final copy and presentation.
template <class Overlay> struct Frame {
  // Each slot owns one timeline across target sizes. The two slots can
  // retire independently. A replacement device starts with new fences.
  struct Timeline {
    ComPtr<ID3D12Fence> fence;
    typename Overlay::ImportedFence imported;
    UINT64 retired = 0;
  };
  Timeline &timeline;
  ComPtr<ID3D12CommandAllocator> allocator;
  ComPtr<ID3D12GraphicsCommandList> list;
  ComPtr<ID3D12Resource> target, readback;
  ComPtr<ID3D12DescriptorHeap> rtv;
  ComPtr<ID3DBlob> blob;
  ComPtr<ID3D12RootSignature> root;
  ComPtr<ID3D12PipelineState> state;
  ComPtr<ID3D12CommandAllocator> copyAllocator;
  ComPtr<ID3D12GraphicsCommandList> copy;
  ComPtr<ID3D12Resource> back;
  UINT64 size = 0, lastSignal = 0;
  unsigned pitch = 0;
  unsigned uses = 0;
  ComPtr<ID3D12QueryHeap> timestamps;
  UINT64 frequency = 0;
  using HostClock = std::chrono::steady_clock;
  HostClock::time_point drawStart, signal, wait, copied;
  D3D12_TEXTURE_COPY_LOCATION dst{}, src{};
  Overlay overlay;

  ~Frame() {
    // Also drain earlier submissions when a later submission fails.
    if (lastSignal)
      timeline.fence->SetEventOnCompletion(lastSignal, nullptr);
  }

  int prepare(ID3D12Device *device, unsigned width, unsigned height,
              UINT64 clock) {
    frequency = clock;
    if (frequency) {
      D3D12_QUERY_HEAP_DESC queries{};
      queries.Type = D3D12_QUERY_HEAP_TYPE_TIMESTAMP;
      queries.Count = 4;
      CHECK(device->CreateQueryHeap(&queries, IID_PPV_ARGS(&timestamps)));
    }
    D3D12_COMMAND_QUEUE_DESC q{};

    CHECK(device->CreateCommandAllocator(q.Type, IID_PPV_ARGS(&allocator)));

    CHECK(device->CreateCommandList(0, q.Type, allocator.Get(), nullptr,
                                    IID_PPV_ARGS(&list)));

    // Odd width exercises padded copy rows.

    D3D12_RESOURCE_DESC desc{};
    desc.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
    desc.Width = width;
    desc.Height = height;
    desc.DepthOrArraySize = desc.MipLevels = desc.SampleDesc.Count = 1;
    desc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    desc.Flags = D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET |
                 D3D12_RESOURCE_FLAG_ALLOW_SIMULTANEOUS_ACCESS;
    D3D12_HEAP_PROPERTIES heap{};
    heap.Type = D3D12_HEAP_TYPE_DEFAULT;
    heap.CreationNodeMask = heap.VisibleNodeMask = 1;

    CHECK(device->CreateCommittedResource(&heap, D3D12_HEAP_FLAG_NONE, &desc,
                                          D3D12_RESOURCE_STATE_COMMON, nullptr,
                                          IID_PPV_ARGS(&target)));
    dst.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;

    device->GetCopyableFootprints(&desc, 0, 1, 0, &dst.PlacedFootprint, nullptr,
                                  nullptr, &size);
    desc.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
    // Place timestamp results past the padded readback footprint.
    size = (size + 7) & ~UINT64(7);
    desc.Width = size + (frequency ? 4 * sizeof(UINT64) : 0);
    desc.Height = 1;
    desc.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
    desc.Format = DXGI_FORMAT_UNKNOWN;
    desc.Flags = D3D12_RESOURCE_FLAG_NONE;
    heap.Type = D3D12_HEAP_TYPE_READBACK;
    CHECK(device->CreateCommittedResource(&heap, D3D12_HEAP_FLAG_NONE, &desc,
                                          D3D12_RESOURCE_STATE_COPY_DEST,
                                          nullptr, IID_PPV_ARGS(&readback)));

    D3D12_DESCRIPTOR_HEAP_DESC views{};
    views.Type = D3D12_DESCRIPTOR_HEAP_TYPE_RTV;
    views.NumDescriptors = 1;

    CHECK(device->CreateDescriptorHeap(&views, IID_PPV_ARGS(&rtv)));
    auto handle = rtv->GetCPUDescriptorHandleForHeapStart();
    device->CreateRenderTargetView(target.Get(), nullptr, handle);
    D3D12_ROOT_SIGNATURE_DESC rootDesc{};

    CHECK(D3D12SerializeRootSignature(&rootDesc, D3D_ROOT_SIGNATURE_VERSION_1,
                                      &blob, nullptr));

    CHECK(device->CreateRootSignature(0, blob->GetBufferPointer(),
                                      blob->GetBufferSize(),
                                      IID_PPV_ARGS(&root)));
    D3D12_GRAPHICS_PIPELINE_STATE_DESC pipeline{};
    pipeline.pRootSignature = root.Get();
    pipeline.VS = {vertexDXIL, sizeof(vertexDXIL)};
    pipeline.PS = {pixelDXIL, sizeof(pixelDXIL)};
    pipeline.RasterizerState.FillMode = D3D12_FILL_MODE_SOLID;
    pipeline.RasterizerState.CullMode = D3D12_CULL_MODE_NONE;
    pipeline.RasterizerState.DepthClipEnable = TRUE;
    pipeline.BlendState.RenderTarget[0].RenderTargetWriteMask =
        D3D12_COLOR_WRITE_ENABLE_ALL;
    pipeline.SampleMask = UINT_MAX;
    pipeline.SampleDesc.Count = 1;
    pipeline.PrimitiveTopologyType = D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE;
    pipeline.NumRenderTargets = 1;
    pipeline.RTVFormats[0] = DXGI_FORMAT_R8G8B8A8_UNORM;

    CHECK(device->CreateGraphicsPipelineState(&pipeline, IID_PPV_ARGS(&state)));
    CHECK(device->CreateCommandAllocator(q.Type, IID_PPV_ARGS(&copyAllocator)));
    CHECK(device->CreateCommandList(0, q.Type, copyAllocator.Get(), nullptr,
                                    IID_PPV_ARGS(&copy)));

    if (!timeline.imported) {
      HANDLE shared = nullptr;
      CHECK(device->CreateSharedHandle(timeline.fence.Get(), nullptr,
                                       GENERIC_ALL, nullptr, &shared));
      int status = overlay.importFence(device, shared, timeline.imported);
      CloseHandle(shared);
      if (status)
        return status;
    }
    return overlay.prepare(device, target.Get(), handle);
  }

  int submit(ID3D12CommandQueue *queue, IDXGISwapChain3 *chain,
             unsigned char red, unsigned char green, unsigned char blue) {
    const auto &fence = timeline.fence;
    const auto retired = timeline.retired;
    if (lastSignal || fence->GetCompletedValue() != retired)
      return __LINE__;
    if (uses) {
      CHECK(allocator->Reset());
      CHECK(list->Reset(allocator.Get(), nullptr));
      CHECK(copyAllocator->Reset());
      CHECK(copy->Reset(copyAllocator.Get(), nullptr));
    }
    D3D12_RESOURCE_BARRIER barrier{};
    barrier.Transition.pResource = target.Get();
    barrier.Transition.StateBefore = D3D12_RESOURCE_STATE_COMMON;
    barrier.Transition.StateAfter = D3D12_RESOURCE_STATE_RENDER_TARGET;
    list->ResourceBarrier(1, &barrier);
    auto handle = rtv->GetCPUDescriptorHandleForHeapStart();
    const float color[] = {red / 255.f, green / 255.f, blue / 255.f, 1.f};
    list->ClearRenderTargetView(handle, color, 0, nullptr);
    const D3D12_VIEWPORT viewport{0, 0, 73, 41, 0, 1};
    const D3D12_RECT scissor{0, 0, 73, 41};
    list->SetGraphicsRootSignature(root.Get());
    list->SetPipelineState(state.Get());
    list->OMSetRenderTargets(1, &handle, FALSE, nullptr);
    list->RSSetViewports(1, &viewport);
    list->RSSetScissorRects(1, &scissor);
    list->IASetPrimitiveTopology(D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    list->DrawInstanced(3, 1, 0, 0);
    barrier.Transition.StateBefore = D3D12_RESOURCE_STATE_RENDER_TARGET;
    barrier.Transition.StateAfter = D3D12_RESOURCE_STATE_COMMON;
    list->ResourceBarrier(1, &barrier);
    if (timestamps) {
      // Both endpoints use the producer's clock. The gap includes host
      // submission and queue scheduling as well as overlay work.
      list->EndQuery(timestamps.Get(), D3D12_QUERY_TYPE_TIMESTAMP, 0);
      copy->EndQuery(timestamps.Get(), D3D12_QUERY_TYPE_TIMESTAMP, 1);
    }
    CHECK(list->Close());

    barrier.Transition.StateBefore = D3D12_RESOURCE_STATE_COMMON;
    barrier.Transition.StateAfter = D3D12_RESOURCE_STATE_COPY_SOURCE;
    copy->ResourceBarrier(1, &barrier);
    dst.pResource = readback.Get();
    src.pResource = target.Get();
    src.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
    copy->CopyTextureRegion(&dst, 0, 0, 0, &src, nullptr);
    if (timestamps)
      copy->EndQuery(timestamps.Get(), D3D12_QUERY_TYPE_TIMESTAMP, 2);

    pitch = dst.PlacedFootprint.Footprint.RowPitch;
    CHECK(chain->GetBuffer(chain->GetCurrentBackBufferIndex(),
                           IID_PPV_ARGS(&back)));
    barrier.Transition.pResource = back.Get();
    barrier.Transition.StateBefore = D3D12_RESOURCE_STATE_PRESENT;
    barrier.Transition.StateAfter = D3D12_RESOURCE_STATE_COPY_DEST;
    copy->ResourceBarrier(1, &barrier);
    copy->CopyResource(back.Get(), target.Get());
    barrier.Transition.StateBefore = D3D12_RESOURCE_STATE_COPY_DEST;
    barrier.Transition.StateAfter = D3D12_RESOURCE_STATE_PRESENT;
    copy->ResourceBarrier(1, &barrier);
    barrier.Transition.pResource = target.Get();
    barrier.Transition.StateBefore = D3D12_RESOURCE_STATE_COPY_SOURCE;
    barrier.Transition.StateAfter = D3D12_RESOURCE_STATE_COMMON;
    copy->ResourceBarrier(1, &barrier);

    if (timestamps) {
      copy->EndQuery(timestamps.Get(), D3D12_QUERY_TYPE_TIMESTAMP, 3);
      copy->ResolveQueryData(timestamps.Get(), D3D12_QUERY_TYPE_TIMESTAMP, 0, 4,
                             readback.Get(), size);
    }
    CHECK(copy->Close());

    ID3D12CommandList *commands[] = {list.Get()};
    if (timestamps)
      drawStart = HostClock::now();
    queue->ExecuteCommandLists(1, commands);
    CHECK(queue->Signal(fence.Get(), retired + 1));
    if (timestamps)
      signal = HostClock::now();
    lastSignal = retired + 1;
    if (int status = overlay.submit(queue, timeline.imported, lastSignal,
                                    frequency != 0))
      return status;
    ID3D12CommandList *copies[] = {copy.Get()};
    if (timestamps)
      wait = HostClock::now();
    queue->ExecuteCommandLists(1, copies);
    if (timestamps)
      copied = HostClock::now();

    HRESULT presented = chain->Present(1, 0);
    CHECK(queue->Signal(fence.Get(), retired + 3));
    lastSignal = retired + 3;
    if (presented != S_OK) {
      std::fprintf(stderr, "Present status 0x%08lx\n",
                   (unsigned long)presented);
      return __LINE__;
    }
    return 0;
  }

  int retire(ID3D12Device *device, unsigned width, unsigned height,
             unsigned char red, unsigned char green, unsigned char blue) {
    const auto &fence = timeline.fence;
    CHECK(fence->SetEventOnCompletion(lastSignal, nullptr));
    CHECK(device->GetDeviceRemovedReason());
    if (lastSignal != timeline.retired + 3 ||
        fence->GetCompletedValue() != lastSignal)
      return __LINE__;
    timeline.retired = lastSignal;
    ++uses;
    lastSignal = 0;
    back.Reset();
    void *bytes = nullptr;
    D3D12_RANGE range{0, readback->GetDesc().Width};
    CHECK(readback->Map(0, &range, &bytes));
    int status = 0;
    if (timestamps) {
      auto ticks = reinterpret_cast<const UINT64 *>(
          static_cast<const unsigned char *>(bytes) + size);
      for (int i = 1; i < 4; ++i)
        if (ticks[i] < ticks[i - 1])
          status = __LINE__;
      if (!ticks[0] || ticks[3] == ticks[0])
        status = __LINE__;
      if (!status) {
        const double us = 1000000.0 / frequency;
        // Emit only after retirement. Logging between the two submissions
        // would extend the measured handoff.
        using Micros = std::chrono::duration<double, std::micro>;
        std::printf("Host submission us %.3f %.3f %.3f\n",
                    Micros(signal - drawStart).count(),
                    Micros(wait - signal).count(),
                    Micros(copied - wait).count());
        const double handoff = (ticks[1] - ticks[0]) * us;
        if constexpr (requires { overlay.report(handoff, handoff); })
          overlay.report(Micros(wait - signal).count(), handoff);
        std::printf("Producer intervals us %u %.3f %.3f %.3f\n", uses, handoff,
                    (ticks[2] - ticks[1]) * us, (ticks[3] - ticks[2]) * us);
      }
    }

    unsigned limit = width;
    if constexpr (requires { overlay.showPanel; }) {
      if (overlay.showPanel) {
        limit = Overlay::panelLeft;
        if (!overlay.verifyPanel(bytes, pitch, red, green, blue))
          status = __LINE__;
      }
    }
    for (unsigned y = 0; y < height; ++y) {
      auto pixel = static_cast<const unsigned char *>(bytes) + y * pitch;
      for (unsigned x = 0; x < limit; ++x, pixel += 4) {
        // Evaluate the three edges at pixel centers, none land on an edge.
        const bool inside = x >= 8 && y >= 6 && 2 * x + 4 * y + 3 < 152;
        const bool covered = x >= 4 && x < 12 && y >= 2 && y < 10;
        const unsigned accent =
            Overlay::blended && x >= 6 && x < 10 && y >= 4 && y < 8 ? 127 : 255;
        if (pixel[0] != (covered  ? accent
                         : inside ? x
                                  : red) ||
            pixel[1] != (covered  ? 0
                         : inside ? y
                                  : green) ||
            pixel[2] != (covered  ? accent
                         : inside ? 231
                                  : blue) ||
            pixel[3] != 255) {
          if (!status)
            std::fprintf(stderr, "Mismatch at %u,%u: %u %u %u %u\n", x, y,
                         pixel[0], pixel[1], pixel[2], pixel[3]);
          status = __LINE__;
        }
      }
    }
    D3D12_RANGE written{};
    readback->Unmap(0, &written);
    if (status)
      return status;
    std::printf("Verified two queues, %ux%u RGBA pixels, pitch %u\n", width,
                height, pitch);

    return 0;
  }
};

template <class Factory>
int verifyFrame(ID3D12Device *device, Factory makeOverlay, unsigned char red,
                unsigned char green, unsigned char blue) noexcept {
  ComPtr<ID3D12CommandQueue> queue;
  D3D12_COMMAND_QUEUE_DESC q{};
  CHECK(device->CreateCommandQueue(&q, IID_PPV_ARGS(&queue)));
  unsigned width = 73, height = 41;
  ProbeWindow window;
  if (!window.hwnd)
    return __LINE__;
  ComPtr<IDXGIFactory2> factory;
  CHECK(CreateDXGIFactory2(0, IID_PPV_ARGS(&factory)));
  DXGI_SWAP_CHAIN_DESC1 swap{};
  swap.Width = width;
  swap.Height = height;
  swap.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
  swap.SampleDesc.Count = 1;
  swap.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
  swap.BufferCount = 2;
  swap.SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD;
  ComPtr<IDXGISwapChain1> chain;
  CHECK(factory->CreateSwapChainForHwnd(queue.Get(), window.hwnd, &swap,
                                        nullptr, nullptr, &chain));
  ComPtr<IDXGISwapChain3> current;
  CHECK(chain.As(&current));

  unsigned serial = 0;
  UINT64 frequency = 0;
  if (GetEnvironmentVariableW(L"NUCLEUS_WINDOWS_COPY_TIMING", nullptr, 0)) {
    CHECK(queue->GetTimestampFrequency(&frequency));
    if (!frequency)
      return __LINE__;
  }
  using Slot = Frame<decltype(makeOverlay())>;
  typename Slot::Timeline timelines[2];
  for (auto &timeline : timelines) {
    CHECK(device->CreateFence(0, D3D12_FENCE_FLAG_SHARED,
                              IID_PPV_ARGS(&timeline.fence)));
  }
  auto render = [&](unsigned w, unsigned h, UINT64 clock = 0,
                    bool panel = false) {
    if (!w || !h)
      return 0;
    if (w != width || h != height) {
      // Prior batch has retired and released every swap chain reference.
      CHECK(current->ResizeBuffers(2, w, h, swap.Format, 0));
      width = w;
      height = h;
    }
    Slot frames[] = {{.timeline = timelines[0], .overlay = makeOverlay()},
                     {.timeline = timelines[1], .overlay = makeOverlay()}};
    for (auto &slot : frames) {
      if constexpr (requires { slot.overlay.showPanel; })
        slot.overlay.showPanel = panel;
      if (int status = slot.prepare(device, w, h, clock))
        return status;
    }
    // Retire the oldest slot before recycling its allocator and access
    // interval.
    for (unsigned i = 0; i < 8; ++i) {
      auto &slot = frames[i % 2];
      if (i >= 2)
        if (int status =
                slot.retire(device, w, h, red + serial + i - 2, green, blue))
          return status;
      if constexpr (requires { slot.overlay.preparePanel(i); }) {
        // Script a key on the actual presentation window before each slot.
        if (panel && (!PostMessageW(window.hwnd, WM_KEYDOWN, VK_RIGHT, 1) ||
                      !slot.overlay.preparePanel(i)))
          return __LINE__;
      }
      if (int status = slot.submit(queue.Get(), current.Get(), red + serial + i,
                                   green, blue))
        return status;
      if constexpr (requires { slot.overlay.acceptPanel(i); })
        if (panel && !slot.overlay.acceptPanel(i))
          return __LINE__;
    }
    for (unsigned i = 6; i < 8; ++i)
      if (int status =
              frames[i % 2].retire(device, w, h, red + serial + i, green, blue))
        return status;
    for (auto &slot : frames)
      if (slot.uses != 4 || slot.timeline.retired != (serial / 2 + 4) * 3)
        return __LINE__;
    serial += 8;
    return 0;
  };
  if (int status = render(73, 41))
    return status;
  if (int status = render(0, 0))
    return status;
  if (serial != 8)
    return __LINE__;
  if (int status = render(131, 53))
    return status;
  if (int status = render(73, 41))
    return status;
  if (serial != 24)
    return __LINE__;
  std::puts("DXGI Present returned S_OK for 24 frames across two resizes");
  if (frequency) {
    if (int status = render(1920, 1080, frequency))
      return status;
  }
  using Overlay = decltype(makeOverlay());
  if constexpr (requires { Overlay::panelWidth; }) {
    // Match the client area to the panel so the compositor sees a 1:1
    // presentation instead of stretching the image into the triangle window.
    if (!SetWindowPos(window.hwnd, nullptr, 96, 96, Overlay::panelWidth,
                      Overlay::panelHeight, SWP_NOZORDER | SWP_NOACTIVATE))
      return __LINE__;
    if (int status = render(Overlay::panelWidth, Overlay::panelHeight, 0, true))
      return status;
    if (!Overlay::observePresentation(red))
      return __LINE__;
  }
  for (auto &timeline : timelines) {
    std::fprintf(stderr, "Release producer import at %llu\n", timeline.retired);
    timeline.imported = nullptr;
    std::fprintf(stderr, "Release producer fence at %llu\n", timeline.retired);
    timeline.fence.Reset();
  }
  std::fputs("Producer timelines released\n", stderr);
  return 0;
}
