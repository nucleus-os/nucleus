// The post chain's helpers (post.metal, bloom.metal, upscale.metal). Their uniforms
// (FrameUniforms, BloomParams) are in EngineShaderTypes.h; FrameUniforms mirrors
// crates/hi_render/src/gpu.rs exactly, and several of its fields are unused since the voxel
// renderer was deleted (the mesh path's shaders use v3.h).
#pragma once
#include <metal_stdlib>
using namespace metal;
#include "../../EngineShaderTypes/include/EngineShaderTypes.h"

inline uint hash_u(uint x) {
    x ^= x >> 16; x *= 0x7feb352du;
    x ^= x >> 15; x *= 0x846ca68bu;
    x ^= x >> 16;
    return x;
}
inline float hash01(uint h) { return float(h >> 8) * (1.0 / 16777216.0); }

inline float luminance(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }
