// Screen-space reflections: constants and the resolve's gather (ssr.metal).
#pragma once
#include "v3.h"

constant float SSR_MAX_ROUGH = 1.0;   // rougher surfaces: probes only (1: all surfaces trace)
constant float SSR_MIN_ALPHA = 0.01;  // lobes no narrower: neighbouring quads' rays stay usable
constant float SSR_TEMPORAL_ALPHA = 0.01;         // min weight of the current frame (still view)
constant float SSR_TEMPORAL_ALPHA_MOVING = 0.1;   // ... in motion (≥ ½ px)
constant float SSR_TEMPORAL_GAMMA = 2.0;   // history clip at ≥ ½ px motion: mean ± γσ (wider below, none when still)

static inline float ign(float2 p) {
    return fract(52.9829189 * fract(dot(p, float2(0.06711056, 0.00583715))));
}

// Ratio estimator over the rays of the pixel's 2×2 quad and 8 nearby quads (ssr_trace output):
// Σ L·f·cos/pdf / Σ f·cos/pdf with this pixel's GGX lobe (F factored out: the caller applies the
// environment BRDF). Returns rgb = lobe-averaged reflected radiance, a = the fraction of the lobe
// the screen answered (0 where SSR is off).
static inline float4 ssr_gather(constant View& v, texture2d<float> rays, texture2d<float> rads, uint2 gid,
                                float3 p, float3 n, float3 V, float rough) {
    if ((v.flags.w & 1u) == 0u || rough > SSR_MAX_ROUGH) return float4(0.0);
    float a = max(rough * rough, SSR_MIN_ALPHA);
    float ndv = max(dot(n, V), 1e-4);
    // per-tap weight D · Vis · N·L / pdf without its per-pixel constant factors (a²/π and ½
    // cancel in both ratios), with N·H from the unnormalized half vector h = L + V:
    //   D ∝ (h·h)² / (N·h² (a² − 1) + h·h)², Vis ∝ 1 / (N·L Λv + N·V Λl)
    float a2 = a * a;
    float lam_v = sqrt(ndv * ndv * (1.0 - a2) + a2);
    // golden-angle spiral, k = 1..8: radius √((k − ½)/8), angle k · 2.39996 (quad units, rotated
    // per pixel and frame), wider for rougher lobes
    constexpr float2 spiral[8] = { float2(-0.1843, 0.1689), float2(0.0379, -0.4314), float2(0.3401, 0.4436), float2(-0.6513, -0.1152),
                                   float2(0.6328, -0.4025), float2(-0.2153, 0.8007), float2(-0.4155, -0.7999), float2(0.9095, 0.3321) };
    float rot = 2.0 * M_PI_F * fract(ign(float2(gid) + 0.5) + float(v.flags.y % 1024u) * 0.6180339887);
    float2 cs = float2(cos(rot), sin(rot)) * mix(1.0, 3.0, saturate(rough / 0.6));
    float sw = 0.0, swc = 0.0;
    float3 sl = 0.0;
    int2 lim = int2(rays.get_width(), rays.get_height()) - 1;
    for (int k = 0; k < 9; k++) {
        int2 q = int2(gid / 2u);
        if (k > 0) {
            float2 o = spiral[k - 1];
            q = clamp(q + int2(round(float2(o.x * cs.x - o.y * cs.y, o.x * cs.y + o.y * cs.x))), int2(0), lim);
        }
        float4 ray = rays.read(uint2(q));
        if (ray.w == 0.0) continue;
        float3 L = ray.w > 0.0 ? normalize(ray.xyz - p) : ray.xyz;
        float nl = dot(n, L);
        if (nl <= 0.0) continue;
        float3 h = L + V;
        float hh = dot(h, h), hn = max(dot(n, h), 0.0);
        float den = hn * hn * (a2 - 1.0) + hh;
        float w = nl * hh * hh / (den * den * max(nl * lam_v + ndv * sqrt(nl * nl * (1.0 - a2) + a2), 1e-5) * abs(ray.w));
        if (!isfinite(w)) continue;
        float4 rc = rads.read(uint2(q));
        sw += w;
        swc += w * rc.a;
        sl += w * rc.a * rc.rgb;
    }
    return swc > 0.0 ? float4(sl / swc, swc / sw) : float4(0.0);
}
