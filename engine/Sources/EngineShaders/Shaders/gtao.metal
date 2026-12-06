// Ground-truth ambient occlusion for the mesh-only path (Homo Infinitus Homo Infinitus docs/RENDERER_V3.md, milestone C step 5;
// Jimenez et al. 2016, "Practical Real-Time Strategies for Accurate Indirect Occlusion", with
// XeGTAO's depth pyramid, falloff and thin-occluder heuristics).
//
//   gtao_depth   view-space depth (m) in a 5-level pyramid, one dispatch (threadgroup reduction);
//                coarser levels are a weighted average that drops samples much nearer than the
//                block's farthest (they would add occlusion that isn't there at that scale)
//   gtao_main    per pixel, 2 slices (screen directions) × 2 horizons × N steps within a world-space
//                radius: the cosine-weighted visible fraction of the hemisphere around the geometric
//                (depth-derived) normal. Slice rotation and step offset come from a fixed 4×4
//                pattern. Emitters brighter than the scene's ambient don't occlude: they replace
//                the light they block (the glowing blossom crowns at night).
//   gtao_blur    4×4 edge-aware average (covers the whole pattern; edges from a depth plane fit)
//
// The result is static for a static view (no per-frame noise). v3_light applies it to the
// indirect diffuse (with Jimenez's multi-bounce fit) and, as specular occlusion, to the probes'
// reflections; the baked probes hold the occlusion beyond the radius.
#include <metal_stdlib>
#include "../ShaderHeaders/v3.h"
using namespace metal;


// XeGTAO's pyramid filter: weighted towards the farthest sample of the 2×2 block.
static inline float gtao_mip_filter(float4 z, float radius) {
    float m = max(max(z.x, z.y), max(z.z, z.w));
    float r = 0.75 * radius, range = 0.615 * r;
    float4 w = saturate(1.0 - ((m - z) - (r - range)) / range);
    return dot(w, z) / dot(w, float4(1.0));
}

// Pyramid texels are signed: negative = an emitter (doesn't occlude). A coarser texel is one if
// most of its block is.
static inline float gtao_mip(float4 z, float radius) {
    float f = gtao_mip_filter(abs(z), radius);
    return dot(float4(z < 0.0), float4(1.0)) >= 2.0 ? -f : f;
}

// One thread per 2×2 block of mip 0, an 8×8 group per 16×16 tile → mips 1–4 by reduction.
// Mip 0 inside the render (view depth, negative on emitters) comes from v3_resolve; this pass
// fills its padding (to whole tiles) with the nearest edge texel. Sizes are padded, so every
// write is in bounds (views report wrong sizes; ssr.metal).
kernel void gtao_depth(constant GtaoU& u [[buffer(0)]],
                       texture2d<float, access::read_write> m0 [[texture(1)]],
                       texture2d<float, access::write> m1 [[texture(2)]],
                       texture2d<float, access::write> m2 [[texture(3)]],
                       texture2d<float, access::write> m3 [[texture(4)]],
                       texture2d<float, access::write> m4 [[texture(5)]],
                       uint2 gid [[thread_position_in_grid]],
                       uint2 lid [[thread_position_in_threadgroup]]) {
    threadgroup float s[8][8];
    uint2 last = u.info.xy - 1u;
    uint2 b = gid * 2u;
    float4 z;
    for (uint k = 0; k < 4u; k++) {
        uint2 c = b + uint2(k & 1u, k >> 1u);
        z[k] = m0.read(min(c, last)).r;
        if (any(c > last)) m0.write(float4(z[k]), c);
    }
    float r = u.params.x;
    float d1 = gtao_mip(z, r);
    m1.write(float4(d1), gid);
    s[lid.y][lid.x] = d1;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if ((lid.x & 1u) == 0u && (lid.y & 1u) == 0u) {
        float d2 = gtao_mip(float4(s[lid.y][lid.x], s[lid.y][lid.x + 1], s[lid.y + 1][lid.x], s[lid.y + 1][lid.x + 1]), r);
        m2.write(float4(d2), gid / 2u);
        s[lid.y][lid.x] = d2;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if ((lid.x & 3u) == 0u && (lid.y & 3u) == 0u) {
        float d3 = gtao_mip(float4(s[lid.y][lid.x], s[lid.y][lid.x + 2], s[lid.y + 2][lid.x], s[lid.y + 2][lid.x + 2]), r);
        m3.write(float4(d3), gid / 4u);
        s[lid.y][lid.x] = d3;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (lid.x == 0u && lid.y == 0u) {
        float d4 = gtao_mip(float4(s[0][0], s[0][4], s[4][0], s[4][4]), r);
        m4.write(float4(d4), gid / 8u);
    }
}

// View-space position (x right, y up, z forward) of a screen position (uv, y down) at depth z.
static inline float3 gtao_view_pos(constant GtaoU& u, float2 uv, float z) {
    return float3((uv.x * 2.0 - 1.0) * u.proj.x * z, (1.0 - uv.y * 2.0) * u.proj.y * z, z);
}

// 4×4 pattern: slice rotation (Bayer order) and step offset (R2 sequence over that index).
constant uint GTAO_BAYER[16] = {0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5};

static inline float2 gtao_noise(uint2 p) {
    float k = float(GTAO_BAYER[(p.y & 3u) * 4u + (p.x & 3u)]);
    return float2((k + 0.5) / 16.0, fract(0.5 + k * 0.5698403));
}

// Slices and steps per side (hi_render::gtao SLICES / STEPS): compile-time, so the loops unroll and
// the per-step radii are shared by the slices.
constant uint GTAO_SLICES = 2;
constant uint GTAO_STEPS = 3;

// XeGTAO's fast acos (error < 1e-4 rad).
static inline float gtao_acos(float x) {
    float a = abs(x);
    float r = (-0.156583 * a + M_PI_2_F) * sqrt(1.0 - a);
    return x >= 0.0 ? r : M_PI_F - r;
}

kernel void gtao_main(constant View& v [[buffer(0)]],
                      constant GtaoU& u [[buffer(1)]],
                      texture2d<float> zmip [[texture(0)]],
                      texture2d<float, access::write> out_ao [[texture(2)]],
                      uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(v.resolution.x) || gid.y >= uint(v.resolution.y)) return;
    constexpr sampler pt(filter::nearest, mip_filter::nearest, address::clamp_to_edge);
    float z = abs(zmip.read(gid, 0).r);
    float radius_px = min(u.params.x * u.proj.z / z, u.params.z);
    if (z >= GTAO_SKY || radius_px < 1.0) { out_ao.write(float4(1.0), gid); return; }
    float2 res = v.resolution.xy;
    float2 to_tex = res / float2(u.info.zw);
    float2 uv = (float2(gid) + 0.5 + v.jitter.xy) * v.resolution.zw;
    float3 P = gtao_view_pos(u, uv, z);
    float3 V = normalize(-P);
    // geometric normal from the depth (the smaller one-sided differences): the normal-mapped
    // shading normal would tilt the hemisphere into the surface itself, which Cycles doesn't
    // darken
    int2 c = int2(gid), last = int2(res) - 1;
    float zl = abs(zmip.read(uint2(max(c.x - 1, 0), c.y), 0).r), zr = abs(zmip.read(uint2(min(c.x + 1, last.x), c.y), 0).r);
    float zt = abs(zmip.read(uint2(c.x, max(c.y - 1, 0)), 0).r), zb = abs(zmip.read(uint2(c.x, min(c.y + 1, last.y)), 0).r);
    float2 px = v.resolution.zw;
    bool use_r = c.x == 0 || (c.x < last.x && abs(zr - z) < abs(z - zl));
    bool use_b = c.y == 0 || (c.y < last.y && abs(zb - z) < abs(z - zt));
    float3 dx = use_r ? gtao_view_pos(u, uv + float2(px.x, 0.0), zr) - P : P - gtao_view_pos(u, uv - float2(px.x, 0.0), zl);
    float3 dy = use_b ? gtao_view_pos(u, uv + float2(0.0, px.y), zb) - P : P - gtao_view_pos(u, uv - float2(0.0, px.y), zt);
    float3 N = normalize(cross(dx, dy));
    if (dot(N, V) < 0.0) N = -N;
    // falloff: full weight up to (1 − range) × radius, none beyond the radius
    float range = u.params.y * u.params.x;
    float f_mul = -1.0 / range, f_add = u.params.x * (1.0 - u.params.y) / range + 1.0;
    float2 noise = gtao_noise(gid);
    const uint slices = GTAO_SLICES, steps = GTAO_STEPS;
    float min_s = 1.3 / radius_px;    // the first step skips the centre pixel
    float2 inv_pad = 1.0 / float2(u.info.zw);
    float2 uvt = uv * to_tex;
    // the steps' distances (px) and pyramid levels, the same in every slice
    float step_px[steps], step_mip[steps];
    for (uint j = 0; j < steps; j++) {
        float s = (float(j) + noise.y) / float(steps);
        s = s * s + min_s;
        step_px[j] = s * radius_px;
        step_mip[j] = clamp(log2(step_px[j]) - 3.3, 0.0, 4.0);
    }
    // slice directions: start at the pattern's angle, rotate by π / slices
    float phi = noise.x * (M_PI_F / float(slices));
    float2 cs = float2(cos(phi), sin(phi));
    const float2 rot = float2(cos(M_PI_F / float(slices)), sin(M_PI_F / float(slices)));
    float vis = 0.0;
    for (uint i = 0; i < slices; i++) {
        float2 omega = float2(cs.x, -cs.y);                    // screen, y down
        cs = float2(cs.x * rot.x - cs.y * rot.y, cs.y * rot.x + cs.x * rot.y);
        float3 dir = float3(omega.x, -omega.y, 0.0);           // view
        float3 ortho = dir - dot(dir, V) * V;
        float3 axis = normalize(cross(ortho, V));
        float3 pn = N - axis * dot(N, axis);                   // normal projected into the slice
        float pn_len = length(pn);
        float cos_n = saturate(dot(pn, V) / max(pn_len, 1e-5));
        float n = (dot(ortho, pn) >= 0.0 ? 1.0 : -1.0) * gtao_acos(cos_n);
        float sn = sin(n);
        float low0 = -sn, low1 = sn;                           // cos(n ± π/2): the hemisphere's ends
        float hc0 = low0, hc1 = low1;
        for (uint j = 0; j < steps; j++) {
            float2 off = round(step_px[j] * omega);
            float mip = step_mip[j];
            float2 uv0 = uv + off * v.resolution.zw, uv1 = uv - off * v.resolution.zw;
            float z0 = zmip.sample(pt, uvt + off * inv_pad, level(mip)).r;
            float z1 = zmip.sample(pt, uvt - off * inv_pad, level(mip)).r;
            float e0 = z0 < 0.0 ? 0.0 : 1.0, e1 = z1 < 0.0 ? 0.0 : 1.0;    // emitters don't occlude
            float3 d0 = gtao_view_pos(u, uv0, abs(z0)) - P, d1 = gtao_view_pos(u, uv1, abs(z1)) - P;
            float dd0 = max(dot(d0, d0), 1e-12), dd1 = max(dot(d1, d1), 1e-12);
            float il0 = rsqrt(dd0), il1 = rsqrt(dd1);
            float w0 = e0 * saturate(f_mul * (dd0 * il0) + f_add), w1 = e1 * saturate(f_mul * (dd1 * il1) + f_add);
            hc0 = max(hc0, mix(low0, dot(d0, V) * il0, w0));
            hc1 = max(hc1, mix(low1, dot(d1, V) * il1, w1));
        }
        // the horizons as angles from V, clamped to the hemisphere around the projected normal
        float h0 = -gtao_acos(clamp(hc1, -1.0, 1.0)), h1 = gtao_acos(clamp(hc0, -1.0, 1.0));
        h0 = n + clamp(h0 - n, -M_PI_2_F, M_PI_2_F);
        h1 = n + clamp(h1 - n, -M_PI_2_F, M_PI_2_F);
        float a0 = cos_n + 2.0 * h0 * sn - cos(2.0 * h0 - n);
        float a1 = cos_n + 2.0 * h1 * sn - cos(2.0 * h1 - n);
        vis += mix(pn_len, 1.0, 0.05) * 0.25 * (a0 + a1);
    }
    out_ao.write(float4(saturate(vis / float(slices))), gid);
}

// 4×4 average (offsets −2…1: every pattern cell once), weighted by distance from the centre's
// depth plane. The plane is fitted in 1/z (linear in screen space for planar surfaces) from the
// smaller one-sided differences, so an edge next to the centre doesn't tilt it. An 8×8 group
// loads its 11×11 neighbourhood (1/z, AO) once.
kernel void gtao_blur(constant View& v [[buffer(0)]],
                      texture2d<float> zmip [[texture(0)]],
                      texture2d<float> in_ao [[texture(1)]],
                      texture2d<float, access::write> out_ao [[texture(2)]],
                      uint2 gid [[thread_position_in_grid]],
                      uint2 lid [[thread_position_in_threadgroup]],
                      uint2 tg [[threadgroup_position_in_grid]]) {
    threadgroup float2 tile[11][11];
    int2 size = int2(v.resolution.xy);
    int2 origin = int2(tg) * 8 - 2;
    for (uint k = lid.y * 8u + lid.x; k < 121u; k += 64u) {
        uint2 q = uint2(clamp(origin + int2(k % 11u, k / 11u), int2(0), size - 1));
        tile[k / 11u][k % 11u] = float2(1.0 / abs(zmip.read(q, 0).r), in_ao.read(q).r);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (int(gid.x) >= size.x || int(gid.y) >= size.y) return;
    int2 t = int2(lid) + 2;
    float ic = tile[t.y][t.x].x;
    if (ic <= 1.0 / GTAO_SKY) { out_ao.write(float4(1.0), gid); return; }
    float l = ic - tile[t.y][t.x - 1].x, r = tile[t.y][t.x + 1].x - ic;
    float tp = ic - tile[t.y - 1][t.x].x, b = tile[t.y + 1][t.x].x - ic;
    float sx = abs(l) < abs(r) ? l : r, sy = abs(tp) < abs(b) ? tp : b;
    float tol = 0.02 * ic;
    float sum = 0.0, wsum = 0.0;
    for (int dy = -2; dy <= 1; dy++) {
        for (int dx = -2; dx <= 1; dx++) {
            float2 q = tile[t.y + dy][t.x + dx];
            float w = saturate(1.25 - abs(q.x - (ic + float(dx) * sx + float(dy) * sy)) / tol);
            sum += w * q.y;
            wsum += w;
        }
    }
    out_ao.write(float4(sum / max(wsum, 1e-4)), gid);
}
