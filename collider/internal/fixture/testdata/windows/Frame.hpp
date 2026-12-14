#pragma once
#include "pixel.h"
#include "vertex.h"
#include <cstdio>
#include <d3d12.h>
#include <dxgi1_4.h>
#include <windows.h>
#include <wrl/client.h>

using Microsoft::WRL::ComPtr;

struct ProbeWindow {
  HWND hwnd = CreateWindowExW(0, L"STATIC", L"DXGI probe",
                              WS_POPUP | WS_VISIBLE, 0, 0, 73, 41, nullptr,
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
  ComPtr<ID3D12Fence> fence;
  UINT64 size = 0, lastSignal = 0;
  unsigned pitch = 0;
  Overlay overlay;

  ~Frame() {
    // Also drain earlier submissions when a later submission fails.
    if (lastSignal)
      fence->SetEventOnCompletion(lastSignal, nullptr);
  }

  int submit(ID3D12Device *device, ID3D12CommandQueue *queue,
             IDXGISwapChain3 *chain, unsigned width, unsigned height,
             unsigned char red, unsigned char green, unsigned char blue) {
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
                                          D3D12_RESOURCE_STATE_RENDER_TARGET,
                                          nullptr, IID_PPV_ARGS(&target)));
    D3D12_TEXTURE_COPY_LOCATION dst{}, src{};
    dst.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;

    device->GetCopyableFootprints(&desc, 0, 1, 0, &dst.PlacedFootprint, nullptr,
                                  nullptr, &size);
    desc.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
    desc.Width = size;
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
    const float color[] = {red / 255.f, green / 255.f, blue / 255.f, 1.f};
    list->ClearRenderTargetView(handle, color, 0, nullptr);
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
    const D3D12_VIEWPORT viewport{0, 0, 73, 41, 0, 1};
    const D3D12_RECT scissor{0, 0, 73, 41};
    list->SetGraphicsRootSignature(root.Get());
    list->SetPipelineState(state.Get());
    list->OMSetRenderTargets(1, &handle, FALSE, nullptr);
    list->RSSetViewports(1, &viewport);
    list->RSSetScissorRects(1, &scissor);
    list->IASetPrimitiveTopology(D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    list->DrawInstanced(3, 1, 0, 0);
    D3D12_RESOURCE_BARRIER barrier{};
    barrier.Transition.pResource = target.Get();
    barrier.Transition.StateBefore = D3D12_RESOURCE_STATE_RENDER_TARGET;
    barrier.Transition.StateAfter = D3D12_RESOURCE_STATE_COMMON;
    list->ResourceBarrier(1, &barrier);
    CHECK(list->Close());

    CHECK(device->CreateCommandAllocator(q.Type, IID_PPV_ARGS(&copyAllocator)));
    CHECK(device->CreateCommandList(0, q.Type, copyAllocator.Get(), nullptr,
                                    IID_PPV_ARGS(&copy)));
    barrier.Transition.StateBefore = D3D12_RESOURCE_STATE_COMMON;
    barrier.Transition.StateAfter = D3D12_RESOURCE_STATE_COPY_SOURCE;
    copy->ResourceBarrier(1, &barrier);
    dst.pResource = readback.Get();
    src.pResource = target.Get();
    src.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
    copy->CopyTextureRegion(&dst, 0, 0, 0, &src, nullptr);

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

    CHECK(copy->Close());
    CHECK(
        device->CreateFence(0, D3D12_FENCE_FLAG_SHARED, IID_PPV_ARGS(&fence)));
    ID3D12CommandList *commands[] = {list.Get()};
    queue->ExecuteCommandLists(1, commands);
    CHECK(queue->Signal(fence.Get(), 1));
    lastSignal = 1;
    if (int status =
            overlay.submit(device, queue, target.Get(), fence.Get(), handle))
      return status;
    ID3D12CommandList *copies[] = {copy.Get()};
    queue->ExecuteCommandLists(1, copies);

    HRESULT presented = chain->Present(1, 0);
    CHECK(queue->Signal(fence.Get(), 3));
    lastSignal = 3;
    if (presented != S_OK) {
      std::fprintf(stderr, "Present status 0x%08lx\n",
                   (unsigned long)presented);
      return __LINE__;
    }
    return 0;
  }

  int retire(ID3D12Device *device, unsigned width, unsigned height,
             unsigned char red, unsigned char green, unsigned char blue) {
    CHECK(fence->SetEventOnCompletion(3, nullptr));
    CHECK(device->GetDeviceRemovedReason());
    if (fence->GetCompletedValue() != 3)
      return __LINE__;
    lastSignal = 0;
    void *bytes = nullptr;
    D3D12_RANGE range{0, size};
    CHECK(readback->Map(0, &range, &bytes));
    int status = 0;

    for (unsigned y = 0; y < height; ++y) {
      auto pixel = static_cast<const unsigned char *>(bytes) + y * pitch;
      for (unsigned x = 0; x < width; ++x, pixel += 4) {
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
  auto render = [&](unsigned w, unsigned h) {
    if (!w || !h)
      return 0;
    if (w != width || h != height) {
      // Prior batch has retired and released every swap chain reference.
      CHECK(current->ResizeBuffers(2, w, h, swap.Format, 0));
      width = w;
      height = h;
    }
    using Slot = Frame<decltype(makeOverlay())>;
    Slot frames[] = {{.overlay = makeOverlay()}, {.overlay = makeOverlay()}};
    for (unsigned i = 0; i < 2; ++i)
      if (int status = frames[i].submit(device, queue.Get(), current.Get(), w,
                                        h, red + serial + i, green, blue))
        return status;
    for (unsigned i = 0; i < 2; ++i)
      if (int status =
              frames[i].retire(device, w, h, red + serial + i, green, blue))
        return status;
    serial += 2;
    return 0;
  };
  if (int status = render(73, 41))
    return status;
  if (int status = render(0, 0))
    return status;
  if (serial != 2)
    return __LINE__;
  if (int status = render(131, 53))
    return status;
  if (int status = render(73, 41))
    return status;
  if (serial != 6)
    return __LINE__;
  std::puts("DXGI Present returned S_OK for six frames across two resizes");
  return 0;
}
