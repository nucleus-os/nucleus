// Shared by the Renderer v3 shaders (v3.metal, ssr.metal): helpers over the view uniforms
// (View and the other CPU/GPU structures are in EngineShaderTypes.h).
#pragma once
#include <metal_stdlib>
using namespace metal;
#include "../../EngineShaderTypes/include/EngineShaderTypes.h"

// Camera ray through a pixel position (pixels, y down).
static inline float3 pixel_ray(constant View& v, float2 px) {
    float2 ndc = float2(px.x * v.resolution.z * 2.0 - 1.0, 1.0 - px.y * v.resolution.w * 2.0);
    float4 p = v.inv_view_proj * float4(ndc, 1.0, 1.0);   // a point on the near plane
    return normalize(p.xyz / p.w);
}

static inline float2 clip_uv(float4 c) {
    return float2(c.x / c.w * 0.5 + 0.5, 0.5 - c.y / c.w * 0.5);
}

static inline float ggx_d(float ndh, float a) {
    float a2 = a * a;
    float d = ndh * ndh * (a2 - 1.0) + 1.0;
    return a2 / (M_PI_F * d * d);
}

// Height-correlated Smith visibility G / (4 N·L N·V).
static inline float smith_vis(float ndv, float ndl, float a) {
    float a2 = a * a;
    float gv = ndl * sqrt(ndv * ndv * (1.0 - a2) + a2);
    float gl = ndv * sqrt(ndl * ndl * (1.0 - a2) + a2);
    return 0.5 / max(gv + gl, 1e-5);
}


// Unpolarized Fresnel reflectance of a dielectric (relative IOR eta) at cos θ = c.
static inline float fresnel_dielectric(float c, float eta) {
    float g2 = eta * eta - 1.0 + c * c;
    if (g2 < 0.0) return 1.0;
    float g = sqrt(g2);
    float x = (g - c) / (g + c), y = (c * (g + c) - 1.0) / (c * (g - c) + 1.0);
    return 0.5 * x * x * (1.0 + y * y);
}

// Fresnel for f0 = mix(0.04, base colour, metal): Schlick, with the dielectric share replaced by
// exact Fresnel at IOR 1.5 (hi_bake::brdf::fresnel, as Cycles' Principled BSDF).
static inline float3 fresnel(float3 f0, float metal, float vdh) {
    float fc = pow(1.0 - vdh, 5.0);
    return f0 + (1.0 - f0) * fc + (1.0 - metal) * (fresnel_dielectric(vdh, 1.5) - (0.04 + 0.96 * fc));
}

// GTAO's view-depth pyramid (gtao.metal): the depth written for the sky (m).
constant float GTAO_SKY = 1e5;

// Ambient occlusion with interreflection: Jimenez et al. 2016's fit of the multi-bounce
// visibility for surroundings of the same albedo.
static inline float3 gtao_multibounce(float vis, float3 albedo) {
    float3 a = 2.0404 * albedo - 0.3324;
    float3 b = -4.7951 * albedo + 0.6417;
    float3 c = 2.7552 * albedo + 0.6903;
    return max(float3(vis), ((vis * a + b) * vis + c) * vis);
}

// ---------------------------------------------------------------- G-buffer (v3_resolve)
//   normal  RG16Unorm   octahedral shading normal (16 bits per axis: ~0.006° error)
//   s0      RGBA8Unorm  √albedo (finer steps in the darks), roughness
//   s1      RGBA16Uint  emission (exact half bits), metallic (8 bits) | AO (7 bits) << 8 |
//                       card flag << 15 (double-sided or alpha-tested: v3_light's probe lookup)
// 16 bytes per pixel (24 as RGBA16F × 3): read by v3_light, SSR, the emitter passes and GTAO.
static inline float gb_sign(float v) { return v >= 0.0 ? 1.0 : -1.0; }
static inline float2 gb_oct(float3 n) {
    float2 p = n.xy / (abs(n.x) + abs(n.y) + abs(n.z));
    return n.z < 0.0 ? (1.0 - abs(p.yx)) * float2(gb_sign(p.x), gb_sign(p.y)) : p;
}
static inline float3 gb_unoct(float2 e) {
    float3 n = float3(e, 1.0 - abs(e.x) - abs(e.y));
    float t = saturate(-n.z);
    n.xy += select(float2(t), float2(-t), n.xy >= 0.0);
    return normalize(n);
}
static inline float4 gb_normal_encode(float3 n) { return float4(gb_oct(n) * 0.5 + 0.5, 0.0, 0.0); }
static inline float3 gb_normal(texture2d<float> t, uint2 p) { return gb_unoct(t.read(p).rg * 2.0 - 1.0); }

struct GbSurface1 { float3 emissive; float metal; float ao; bool cards; };
static inline uint4 gb_s1_encode(float3 e, float metal, float ao, bool cards) {
    uint packed = uint(round(saturate(metal) * 255.0)) | (uint(round(saturate(ao) * 127.0)) << 8) | (cards ? 0x8000u : 0u);
    return uint4(as_type<ushort>(half(e.r)), as_type<ushort>(half(e.g)), as_type<ushort>(half(e.b)), packed);
}
static inline GbSurface1 gb_s1(texture2d<uint> t, uint2 p) {
    uint4 v = t.read(p);
    GbSurface1 s;
    s.emissive = float3(float(as_type<half>(ushort(v.r))), float(as_type<half>(ushort(v.g))), float(as_type<half>(ushort(v.b))));
    s.metal = float(v.a & 255u) / 255.0;
    s.ao = float((v.a >> 8) & 127u) / 127.0;
    s.cards = (v.a & 0x8000u) != 0u;
    return s;
}
