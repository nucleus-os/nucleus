// Lighting helpers shared by v3_light (v3.metal) and the fog volume (v3_fog.metal): sun
// cascades, the gradient sky, baked irradiance probes, per-pixel lights and their shadows,
// reflection probes, the light grid.
#pragma once
#include "v3.h"

static inline float3 sky_radiance(constant View& v, float3 d) {
    if (d.y > 0.0) return mix(v.sky_horizon.rgb, v.sky_zenith.rgb, sqrt(d.y));
    return mix(v.sky_horizon.rgb, v.sky_ground.rgb, saturate(-d.y * 4.0));
}

// Sky irradiance / π for normal n (L2 SH, same basis and order as hi_render::v3::sky_sh).
static inline float3 sky_irradiance(constant View& v, float3 n) {
    float x = n.x, y = n.y, z = n.z;
    return max(v.sky_sh[0].rgb * 0.282095
             + v.sky_sh[1].rgb * 0.488603 * y + v.sky_sh[2].rgb * 0.488603 * z + v.sky_sh[3].rgb * 0.488603 * x
             + v.sky_sh[4].rgb * 1.092548 * x * y + v.sky_sh[5].rgb * 1.092548 * y * z
             + v.sky_sh[6].rgb * 0.315392 * (3.0 * z * z - 1.0)
             + v.sky_sh[7].rgb * 1.092548 * x * z + v.sky_sh[8].rgb * 0.546274 * (x * x - y * y), 0.0);
}

// PCF over a 4×4 texel footprint with weights (1 − f, 1, 1, f) per axis around the sample: the
// same filter as 16 comparisons weighted in software, as 4 hardware-filtered comparison samples
// (each pair of texels is one bilinear tap at the position that reproduces its two weights).
static inline float csm_sample(depth2d<float> t, float4x4 vp, float3 p, float bias) {
    float4 c = vp * float4(p, 1.0);
    float2 uv = float2(c.x * 0.5 + 0.5, 0.5 - c.y * 0.5);
    if (any(uv < 0.0) || any(uv > 1.0) || c.z > 1.0) return -1.0;
    float z = c.z - bias;
    float2 size = float2(t.get_width(), t.get_height());
    float2 pp = uv * size - 0.5;
    float2 b = floor(pp);
    float2 f = pp - b;
    // texels b−1, b (weights 1 − f, 1) and b+1, b+2 (weights 1, f)
    float2 wa = 2.0 - f, wb = 1.0 + f;
    float2 ua = (b - 1.0 + 1.0 / wa + 0.5) / size, ub = (b + 1.0 + f / wb + 0.5) / size;
    constexpr sampler cmp(coord::normalized, filter::linear, address::clamp_to_edge, compare_func::less_equal);
    float s = t.sample_compare(cmp, float2(ua.x, ua.y), z) * (wa.x * wa.y) + t.sample_compare(cmp, float2(ub.x, ua.y), z) * (wb.x * wa.y)
            + t.sample_compare(cmp, float2(ua.x, ub.y), z) * (wa.x * wb.y) + t.sample_compare(cmp, float2(ub.x, ub.y), z) * (wb.x * wb.y);
    return s / 9.0;
}

static inline float sun_shadow(constant CsmV3& csm, depth2d<float> c0, depth2d<float> c1, depth2d<float> c2, depth2d<float> c3, float3 p, float3 n) {
    float d = length(p);
    uint ci = d < csm.splits.x ? 0u : d < csm.splits.y ? 1u : d < csm.splits.z ? 2u : d < csm.splits.w ? 3u : 4u;
    if (ci == 4u) return 1.0;
    float3 q = p + n * csm.normal_offset[ci];
    float s = ci == 0u ? csm_sample(c0, csm.vp[0], q, csm.depth_bias[0]) : ci == 1u ? csm_sample(c1, csm.vp[1], q, csm.depth_bias[1])
            : ci == 2u ? csm_sample(c2, csm.vp[2], q, csm.depth_bias[2]) : csm_sample(c3, csm.vp[3], q, csm.depth_bias[3]);
    return s < 0.0 ? 1.0 : s;
}

// ---------------------------------------------------------------- baked irradiance probes
// (hi_bake: L2 SH of irradiance / π per probe, octahedral (mean, mean²) distance maps in an
// atlas of (res + 2)² tiles, relocation offsets; v3::ProbeGpu uploads them)

// Column and row of tile i in an atlas of `cols` tiles per row, inv = 1 / cols: a float
// multiply instead of an integer divide and modulo (emulated in software on GPUs). Exact while
// i < 2^20: (i + 0.5) / cols stays at least 0.5 / cols away from an integer.
static inline float2 atlas_tile(uint i, uint cols, float inv) {
    float q = floor((float(i) + 0.5) * inv);
    return float2(float(i) - q * float(cols), q);
}

static inline float sign_nz(float v) { return v >= 0.0 ? 1.0 : -1.0; }

// Octahedral encoding (z = pole axis), identical to hi_bake::oct_encode.
static inline float2 oct_encode(float3 n) {
    float2 p = n.xy / (abs(n.x) + abs(n.y) + abs(n.z));
    return n.z < 0.0 ? (1.0 - abs(p.yx)) * float2(sign_nz(p.x), sign_nz(p.y)) : p;
}

// Probe SH coefficients are stored as half4 (rgb, w unused): half the bytes of float4; irradiance
// needs no more precision.
static inline float3 sh_eval(device const half4* c, float3 n) {
    float x = n.x, y = n.y, z = n.z;
    return max(float3(c[0].rgb) * 0.282095 + float3(c[1].rgb) * 0.488603 * y + float3(c[2].rgb) * 0.488603 * z + float3(c[3].rgb) * 0.488603 * x
             + float3(c[4].rgb) * 1.092548 * x * y + float3(c[5].rgb) * 1.092548 * y * z + float3(c[6].rgb) * 0.315392 * (3.0 * z * z - 1.0)
             + float3(c[7].rgb) * 1.092548 * x * z + float3(c[8].rgb) * 0.546274 * (x * x - y * y), 0.0);
}

constexpr sampler probe_s(address::clamp_to_edge, filter::linear);

// The probe lookup's SH evaluation runs in half precision (Apple GPUs run 16-bit ALU at twice
// the rate, in half the registers); the probes are blended in float.
// The L2 SH basis (with the irradiance-convolution constants folded in) of one direction:
// computed once per pixel, shared by the 8 probes.
struct ShBasisH {
    half b[8];                // bands 1–2; band 0 is the constant 0.282095
};
static inline ShBasisH sh_basis_h(half3 n) {
    half x = n.x, y = n.y, z = n.z;
    ShBasisH r;
    r.b[0] = 0.488603h * y; r.b[1] = 0.488603h * z; r.b[2] = 0.488603h * x;
    r.b[3] = 1.092548h * x * y; r.b[4] = 1.092548h * y * z; r.b[5] = 0.315392h * (3.0h * z * z - 1.0h);
    r.b[6] = 1.092548h * x * z; r.b[7] = 0.546274h * (x * x - y * y);
    return r;
}

// One probe's irradiance in two directions (normal and R) from a single read of its 9
// coefficients.
static inline void sh_eval2_h(device const half4* c, ShBasisH bn, ShBasisH br, thread half3& en, thread half3& er) {
    half3 c0 = c[0].rgb * 0.282095h;
    en = c0;
    er = c0;
    for (uint k = 0; k < 8u; k++) {
        half3 ck = c[k + 1u].rgb;
        en += ck * bn.b[k];
        er += ck * br.b[k];
    }
    en = max(en, 0.0h);
    er = max(er, 0.0h);
}

// Irradiance / π at surface point p (camera-relative) with normal n, V towards the camera:
// trilinear over the 8 surrounding probes, weighted by a back-face term and the Chebyshev
// visibility test against each probe's distance moments (DDGI). `ok` is false outside the
// volume (the caller falls back to the open sky).
// Also returns the field evaluated in direction R (`irr_r`: cosine-filtered incoming radiance
// around R, the rough-specular environment), with the same weights.
// `sh` is the field without the emitters' runtime near field (v3_emitters adds it, for diffuse
// and, as a stand-in, for the rough-specular lookup along R). `cards`: a double-sided or
// alpha-tested surface (leaves, banners) skips the visibility test. Inside a cloud of cards the
// probes' distance moments see the nearest card, so the test rejected the probes inside a
// blossom crown and its leaves missed their neighbours' glow; measured against Cycles.
static inline float3 probe_irradiance(constant View& v, constant ProbeU& pu, device const half4* sh,
                                      device const float4* off, texture2d<float> vis, float3 p, float3 n, float3 V, float3 R,
                                      bool cards, thread float3& irr_r, thread bool& ok) {
    ok = false;
    irr_r = 0.0;
    if (pu.dims.w == 0u) return 0.0;
    float s = pu.origin.w;
    float3 pz = p - v.origin.xyz;                      // zone-local
    float3 biased = pz + (n * 0.2 + V * 0.8) * (0.3 * s);
    float3 rel = (biased - pu.origin.xyz) / s;
    float3 hi = float3(pu.dims.xyz) - 1.0;
    if (any(rel < 0.0) || any(rel >= hi)) return 0.0;
    uint3 base = uint3(floor(rel));
    float3 f = rel - floor(rel);
    float r = float(pu.atlas.y), tile = r + 2.0;
    float2 inv_atlas = 1.0 / float2(pu.atlas.zw);
    float3 sum = 0.0, sum_r = 0.0;
    float wsum = 0.0;
    ShBasisH bn = sh_basis_h(half3(n)), br = sh_basis_h(half3(R));
    for (uint k = 0; k < 8u; k++) {
        uint3 o = uint3(k & 1u, (k >> 1) & 1u, k >> 2);
        uint3 c = base + o;
        uint i = c.x + pu.dims.x * (c.y + pu.dims.y * c.z);
        float4 po = off[i];
        if (po.w == 0.0) continue;
        float3 pp = pu.origin.xyz + float3(c) * s + po.xyz;
        float3 tri = select(1.0 - f, f, bool3(o == 1u));
        // back-face weight from the true surface position, smooth
        float3 true_dir = normalize(pp - pz);
        float w = (dot(true_dir, n) + 1.0) * 0.5;
        w = w * w + 0.2;
        // visibility from the biased position
        float3 to = pp - biased;
        float dist = max(length(to), 1e-4);
        float3 dir = to / dist;
        float2 e = oct_encode(-dir) * 0.5 + 0.5;
        float2 tile_o = atlas_tile(i, pu.atlas.x, pu.params.y) * tile + 1.0;
        float2 m = vis.sample(probe_s, (tile_o + e * r) * inv_atlas).rg;
        if (dist > m.x && !cards) {
            float var = abs(m.y - m.x * m.x);
            float cheb = var / (var + (dist - m.x) * (dist - m.x));
            w *= max(cheb * cheb * cheb, 0.05);
        }
        w = max(w, 1e-6);
        if (w < 0.2 && !cards) w *= w * w / 0.04;   // crush tiny weights (light leaks)
        w *= tri.x * tri.y * tri.z;
        half3 en, er;
        sh_eval2_h(sh + i * 9u, bn, br, en, er);
        sum += float3(en) * w;
        sum_r += float3(er) * w;
        wsum += w;
    }
    ok = wsum > 1e-6;
    irr_r = ok ? sum_r / wsum : 0.0;
    return ok ? sum / wsum : 0.0;
}

// ---------------------------------------------------------------- lights (hi_bake::Light)

// Static shadow maps of the per-pixel lights: `lp` = receiver − light (m), n = receiver normal.
// Point lights pick the cube face of the major axis. The receiver moves along its normal and
// toward the light by about a texel's footprint (no acne without a depth bias), then a 3×3
// tent from four bilinear comparisons.
static inline float light_shadow(device const ShadowFaceV3* faces, depth2d<float> atlas, uint first, bool cube, float3 lp, float3 n) {
    uint f = first;
    if (cube) {
        float3 a = abs(lp);
        f += a.x >= a.y && a.x >= a.z ? (lp.x > 0.0 ? 0u : 1u) : a.y >= a.z ? (lp.y > 0.0 ? 2u : 3u) : (lp.z > 0.0 ? 4u : 5u);
    }
    ShadowFaceV3 sf = faces[f];
    float d = length(lp);
    float texel = d * sf.rect.w;
    float3 q = lp + n * (1.5 * texel) - lp / max(d, 1e-4) * (1.0 * texel);
    float4 c = sf.vp * float4(q, 1.0);
    if (c.w <= 1e-5) return 1.0;
    float3 ndc = c.xyz / c.w;
    if (ndc.z > 1.0) return 1.0;
    float2 size = float2(atlas.get_width(), atlas.get_height());
    float2 tex = sf.rect.z * size.x;                       // tile size in texels (square)
    float2 lo = sf.rect.xy * size + 1.0, hi = sf.rect.xy * size + tex - 1.0;
    float2 p = sf.rect.xy * size + float2(ndc.x * 0.5 + 0.5, 0.5 - ndc.y * 0.5) * tex;
    constexpr sampler cmp(coord::normalized, filter::linear, address::clamp_to_edge, compare_func::less_equal);
    float s = 0.0;
    for (uint k = 0; k < 4u; k++) {
        float2 o = float2(k & 1u ? 0.5 : -0.5, k & 2u ? 0.5 : -0.5);
        s += atlas.sample_compare(cmp, clamp(p + o, lo, hi) / size, ndc.z);
    }
    return s * 0.25;
}

// Baked reflection probes along R (roughness → mip), parallax-corrected by each box that holds
// the point, weighted by inverse squared distance to the capture positions; `fade` → 1 inside
// a box (2 m blend at its faces).
static inline float3 reflection_probes(device const ReflProbeV3* rp, uint count, uint mips, texturecube_array<float> cubes,
                                       float3 pz, float3 R, float rough, thread float& fade) {
    constexpr sampler cs(filter::linear, mip_filter::linear, address::clamp_to_edge);
    float3 acc = 0.0;
    float wsum = 0.0;
    fade = 0.0;
    float lod = rough * float(mips - 1u);
    for (uint k = 0; k < count; k++) {
        float3 lo = pz - rp[k].bmin.xyz, hi = rp[k].bmax.xyz - pz;
        float inside = min(min3(lo.x, lo.y, lo.z), min3(hi.x, hi.y, hi.z));
        if (inside <= 0.0) continue;
        float3 tf = max(hi / R, -lo / R);
        float t = min3(tf.x, tf.y, tf.z);
        float3 dir = pz + R * t - rp[k].pos.xyz;
        float3 to = rp[k].pos.xyz - pz;
        float w = 1.0 / (dot(to, to) + 1.0);
        acc += cubes.sample(cs, dir, k, level(lod)).rgb * w;
        wsum += w;
        fade = max(fade, saturate(inside * 0.5));
    }
    return wsum > 0.0 ? acc / wsum : float3(0.0);
}

// ---------------------------------------------------------------- emitter lights
// (hi_bake: lights generated from bright emissive geometry; within EMITTER_RANGE they're shaded
// at runtime with baked visibility maps, beyond it the probes hold them)

// Fraction of an emitter's light reaching a point `dist` metres away in direction `dir` (from
// the light): Chebyshev test against the baked distance moments.
static inline float emitter_visibility(constant EmitterU& eu, texture2d<float> atlas, uint tile, float3 dir, float dist) {
    float r = float(eu.atlas.y), ts = r + 2.0;
    float2 e = oct_encode(dir) * 0.5 + 0.5;
    float2 o = atlas_tile(tile, eu.atlas.x, eu.params.y) * ts + 1.0;
    float2 m = atlas.sample(probe_s, (o + e * r) / float2(eu.atlas.zw), level(0)).rg;
    if (dist <= m.x) return 1.0;
    float var = max(m.y - m.x * m.x, 1e-4);
    float t = dist - m.x;
    return saturate((var / (var + t * t) - 0.1) / 0.9);
}

// 1/d² from emitter e at x (softened by its radius; a segment light integrated along its axis
// in closed form) and the point the other terms use (the segment's closest point), as
// hi_bake::Light::eval_unoriented.
static inline float emitter_inv_d2(EmitterV3 e, float3 x, thread float3& q) {
    float a = length(e.axis.xyz);
    if (a <= 0.0) {
        q = e.pos_radius.xyz;
        float3 to = q - x;
        return 1.0 / max(dot(to, to) + e.pos_radius.w, 1e-4);
    }
    float3 t = e.axis.xyz / a;
    float3 v = x - e.pos_radius.xyz;
    float s0 = dot(v, t);
    float h = sqrt(max(max(dot(v, v) - s0 * s0, 0.0) + e.pos_radius.w, 1e-8));
    q = e.pos_radius.xyz + t * clamp(s0, -a, a);
    return (atan((a - s0) / h) + atan((a + s0) / h)) / (2.0 * a * h);
}

// Irradiance (engine units, × N·L) from emitter e at zone-local point x with normal n, without
// visibility; 0 outside its range or behind it.
static inline float3 emitter_irradiance(constant EmitterU& eu, EmitterV3 e, float3 x, float3 n, thread float3& L, thread float& d) {
    // cheap rejections first (most candidates): out of reach of the whole segment, the receiver
    // behind the emitting side (segments lie in their emitter's plane), the emitter behind the
    // receiver
    float3 v = x - e.pos_radius.xyz;
    float a = length(e.axis.xyz);
    float reach = eu.params.x + a;
    if (dot(v, v) >= reach * reach || dot(v, e.normal_vis.xyz) <= 0.0 || dot(n, v) >= a) return 0.0;
    float3 q;
    float inv = emitter_inv_d2(e, x, q);
    float3 to = q - x;
    float d2 = dot(to, to);
    float r2 = eu.params.x * eu.params.x;
    if (d2 >= r2) return 0.0;
    d = max(sqrt(d2), 1e-4);
    L = to / d;
    float nl = dot(n, L);
    float lobe = dot(e.normal_vis.xyz, -L);
    if (nl <= 0.0 || lobe <= 0.0) return 0.0;
    float w = 1.0 - (d2 / r2) * (d2 / r2);
    return e.intensity.rgb * (nl * lobe * w * w * inv);
}
