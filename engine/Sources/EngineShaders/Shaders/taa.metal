// Temporal anti-aliasing for the mesh path (replaces MetalFX at 1:1, which cost 2.3 ms at
// 3200×1800 on the M2 Ultra). Karis 2014 / Salvi 2016 with the mesh path's own inputs:
//
//   - the current frame is jittered (v3 View.jitter, Halton 2,3); each pixel is reconstructed at
//     its centre from its 3×3 neighbours (Gaussian of their sample positions), which steadies the
//     jitter;
//   - the history is fetched with Catmull-Rom (5 bilinear taps) at the reprojected position, using
//     the motion (v3_resolve: previous − current UV, unjittered) of the nearest-depth neighbour,
//     so edges move with the foreground;
//   - the history is clipped to the variance box of the current 3×3 neighbourhood in YCoCg, in a
//     luminance-compressed space c / (1 + L) (single bright samples don't dominate);
//   - blend weight 1 / (n + 1) over the accumulated samples n (history alpha), floored at 1/16
//     when still and rising with motion; reprojection off screen restarts accumulation.
//
// An 8×8 group loads its 10×10 neighbourhood (compressed YCoCg, device depth) into threadgroup
// memory once.
#include <metal_stdlib>
#include "../ShaderHeaders/v3.h"
using namespace metal;

static inline float3 taa_ycocg(float3 c) {
    return float3(0.25 * c.r + 0.5 * c.g + 0.25 * c.b, 0.5 * c.r - 0.5 * c.b, -0.25 * c.r + 0.5 * c.g - 0.25 * c.b);
}
static inline float3 taa_rgb(float3 c) {
    return float3(c.x + c.y - c.z, c.x + c.z, c.x - c.y - c.z);
}
static inline float taa_luma(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }
// Compressed space: c / (1 + L), inverted by c / (1 − L).
static inline float3 taa_compress(float3 c) { return c / (1.0 + taa_luma(c)); }
static inline float3 taa_expand(float3 c) { return c / max(1.0 - taa_luma(c), 1e-4); }

// Clip q towards the centre of the box [mn, mx] (Salvi): the history keeps its hue direction.
static inline float3 taa_clip(float3 mn, float3 mx, float3 q) {
    float3 c = 0.5 * (mx + mn), e = 0.5 * (mx - mn) + 1e-5;
    float3 v = q - c;
    float3 a = abs(v / e);
    float m = max(a.x, max(a.y, a.z));
    return m > 1.0 ? c + v / m : q;
}

// 5-tap Catmull-Rom (Jimenez 2016's bilinear-tap form); rgb linear, a = sample count.
static inline float4 taa_history(texture2d<float> h, float2 uv, float2 size) {
    constexpr sampler lin(filter::linear, address::clamp_to_edge);
    float2 pos = uv * size;
    float2 c = floor(pos - 0.5) + 0.5;
    float2 f = pos - c;
    float2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f));
    float2 w1 = 1.0 + f * f * (-2.5 + 1.5 * f);
    float2 w2 = f * (0.5 + f * (2.0 - 1.5 * f));
    float2 w3 = f * f * (-0.5 + 0.5 * f);
    float2 w12 = w1 + w2;
    float2 t0 = (c - 1.0) / size, t3 = (c + 2.0) / size, t12 = (c + w2 / w12) / size;
    float4 mid = h.sample(lin, t12);
    float3 r = h.sample(lin, float2(t12.x, t0.y)).rgb * (w12.x * w0.y)
             + h.sample(lin, float2(t0.x, t12.y)).rgb * (w0.x * w12.y)
             + mid.rgb * (w12.x * w12.y)
             + h.sample(lin, float2(t3.x, t12.y)).rgb * (w3.x * w12.y)
             + h.sample(lin, float2(t12.x, t3.y)).rgb * (w12.x * w3.y);
    float wsum = w12.x * w0.y + w0.x * w12.y + w12.x * w12.y + w3.x * w12.y + w12.x * w3.y;
    return float4(max(r / wsum, 0.0), mid.a);
}

kernel void taa_resolve(constant View& v [[buffer(0)]],
                        constant TaaU& u [[buffer(1)]],
                        texture2d<float> current [[texture(0)]],
                        texture2d<float> depth [[texture(1)]],
                        texture2d<float> motion [[texture(2)]],
                        texture2d<float> history [[texture(3)]],
                        texture2d<float, access::write> out_history [[texture(4)]],
                        texture2d<float, access::write> out_scene [[texture(5)]],
                        uint2 gid [[thread_position_in_grid]],
                        uint2 lid [[thread_position_in_threadgroup]],
                        uint2 tg [[threadgroup_position_in_grid]]) {
    threadgroup float4 tile[10][10];    // xyz = compressed YCoCg, w = device depth
    int2 size = int2(v.resolution.xy);
    int2 origin = int2(tg) * 8 - 1;
    for (uint k = lid.y * 8u + lid.x; k < 100u; k += 64u) {
        uint2 q = uint2(clamp(origin + int2(k % 10u, k / 10u), int2(0), size - 1));
        tile[k / 10u][k % 10u] = float4(taa_ycocg(taa_compress(current.read(q).rgb)), depth.read(q).r);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (int(gid.x) >= size.x || int(gid.y) >= size.y) return;

    // neighbourhood: moments, the centre reconstructed from the jittered samples, nearest depth
    int2 t = int2(lid) + 1;
    float3 m1 = 0.0, m2 = 0.0, filt = 0.0;
    float wsum = 0.0, dmax = -1.0;
    int2 near = int2(0);
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            float4 s = tile[t.y + y][t.x + x];
            m1 += s.xyz;
            m2 += s.xyz * s.xyz;
            // the neighbour's sample sits at its centre + jitter: distance from our centre
            float2 d = float2(x, y) + v.jitter.xy;
            float w = exp(-2.29 * dot(d, d));
            filt += s.xyz * w;
            wsum += w;
            if (s.w > dmax) { dmax = s.w; near = int2(x, y); }   // reverse Z: nearest = largest
        }
    }
    m1 /= 9.0;
    m2 /= 9.0;
    float3 sigma = sqrt(max(m2 - m1 * m1, 0.0));
    float3 cur = filt / wsum;

    float2 uv = (float2(gid) + 0.5) * v.resolution.zw;
    uint2 qn = uint2(clamp(int2(gid) + near, int2(0), size - 1));
    float2 mv = motion.read(qn).rg;
    float2 puv = uv + mv;
    float3 result = cur;
    float count = 1.0;
    if (u.params.x < 0.5 && all(puv >= 0.0) && all(puv <= 1.0)) {
        float4 h = taa_history(history, puv, v.resolution.xy);
        float3 hc = taa_ycocg(taa_compress(h.rgb));
        // motion in pixels: still → loose clip, long accumulation; moving → tight, short
        float moving = saturate(length(mv * v.resolution.xy) * 0.5);
        float gamma = mix(1.25, 1.0, moving);
        hc = taa_clip(m1 - gamma * sigma, m1 + gamma * sigma, hc);
        count = h.a + 1.0;
        float alpha = max(1.0 / count, mix(u.params.y, u.params.z, moving));
        count = min(count, 1.0 / mix(u.params.y, u.params.z, moving));
        result = mix(hc, cur, alpha);
    }
    float3 c = taa_expand(taa_rgb(result));
    c = max(c, 0.0);
    out_history.write(float4(c, count), gid);
    if (u.params.w > 0.5) out_scene.write(float4(c, 1.0), gid);
}
