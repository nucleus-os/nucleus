#pragma once
#include "include/core/SkCanvas.h"
#include "include/core/SkColorSpace.h"
#include "include/core/SkSurface.h"
#include "include/gpu/graphite/BackendTexture.h"
#include "include/gpu/graphite/Context.h"
#include "include/gpu/graphite/ContextOptions.h"
#include "include/gpu/graphite/Recorder.h"
#include "include/gpu/graphite/Recording.h"
#include "include/gpu/graphite/Surface.h"
#include "include/gpu/graphite/dawn/DawnBackendContext.h"
#include "include/gpu/graphite/dawn/DawnGraphiteTypes.h"
#include <dawn/native/D3D12Backend.h>

namespace trial {
using namespace skgpu::graphite;

// The client owns the context, the access interval and GPU retirement.
std::unique_ptr<Context> create(const wgpu::Instance &, const wgpu::Device &);
wgpu::SharedTextureMemory importTarget(const wgpu::Device &, ID3D12Resource *);
bool submitOverlay(Context &, const wgpu::Texture &);
} // namespace trial
