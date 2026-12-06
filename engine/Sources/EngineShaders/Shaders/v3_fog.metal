// Height fog for the mesh-only path (Homo Infinitus Homo Infinitus docs/RENDERER_V3.md, milestone C step 6): a froxel volume
// (Wronski 2014, Hillaire 2015) aligned with the view, 16-px tiles × 64 slices exponential in
// view depth.
//
//   vfog_inject     per froxel: the medium's mean extinction along the froxel's centre ray
//                   (analytic for exponential height fog, clipped to the medium's box) and the
//                   light scattered towards the camera:
//                     sun (moon) × HG phase × cascade visibility × transmittance to the sun
//                     + the probe field's radiance convolved with the phase (SH bands × g^l: sky,
//                       bounce light and the baked emitters)
//                     + the per-pixel lights × HG phase × their shadow maps
//   vfog_integrate  per column, front to back: transmittance and in-scattered light up to each
//                   slice's far boundary (energy-conserving step integral, Hillaire 2015)
//
//   vfog_apply      after v3_light: radiance × T + in-scatter from the integrated volume at each
//                   pixel's depth (fog_lookup in v3_fog.h)
//
// Static for a static view (no jitter). v3_light also attenuates the sun and the per-pixel
// lights by the medium's transmittance (analytic, fog_optical_depth).
#include <metal_stdlib>
#include "../ShaderHeaders/v3.h"
#include "../ShaderHeaders/v3_lighting.h"
#include "../ShaderHeaders/v3_fog.h"
using namespace metal;

// Sun visibility for a point in the medium: one bilinear comparison in the cascade holding p.
static inline float fog_sun_shadow(constant CsmV3& csm, depth2d<float> c0, depth2d<float> c1, depth2d<float> c2, depth2d<float> c3, float3 p) {
    float d = length(p);
    uint ci = d < csm.splits.x ? 0u : d < csm.splits.y ? 1u : d < csm.splits.z ? 2u : d < csm.splits.w ? 3u : 4u;
    if (ci == 4u) return 1.0;
    float4 c = csm.vp[ci] * float4(p, 1.0);
    float2 uv = float2(c.x * 0.5 + 0.5, 0.5 - c.y * 0.5);
    if (any(uv < 0.0) || any(uv > 1.0) || c.z > 1.0) return 1.0;
    constexpr sampler cmp(coord::normalized, filter::linear, address::clamp_to_edge, compare_func::less_equal);
    float z = c.z - csm.depth_bias[ci];
    return ci == 0u ? c0.sample_compare(cmp, uv, z) : ci == 1u ? c1.sample_compare(cmp, uv, z)
         : ci == 2u ? c2.sample_compare(cmp, uv, z) : c3.sample_compare(cmp, uv, z);
}

// Radiance SH convolved with the HG phase, from SH of irradiance / π (the probes' and the sky's):
// radiance band l = stored band l × π / A_l (1, 3/2, 4), phase band l = g^l.
template <typename P>
static inline float3 fog_sh_phase(P c, float3 d, float g) {
    float x = d.x, y = d.y, z = d.z;
    float b1 = 1.5 * g * 0.488603, b2 = 4.0 * g * g;
    auto k = [&](int i) { return float3(c[i].rgb); };
    return max(k(0) * 0.282095 + b1 * (k(1) * y + k(2) * z + k(3) * x)
             + b2 * (k(4) * 1.092548 * x * y + k(5) * 1.092548 * y * z + k(6) * 0.315392 * (3.0 * z * z - 1.0)
                     + k(7) * 1.092548 * x * z + k(8) * 0.546274 * (x * x - y * y)), 0.0);
}

// The probe field's phase-convolved radiance at p (towards the camera along −d): trilinear over
// the 8 surrounding probes with the Chebyshev visibility test (no surface, no back-face term).
static inline float3 fog_probe_radiance(constant View& v, constant ProbeU& pu, device const half4* sh, device const float4* off,
                                        texture2d<float> vis, float3 p, float3 d, float g, thread bool& ok) {
    ok = false;
    if (pu.dims.w == 0u) return 0.0;
    float s = pu.origin.w;
    float3 pz = p - v.origin.xyz;
    float3 rel = (pz - pu.origin.xyz) / s;
    float3 hi = float3(pu.dims.xyz) - 1.0;
    if (any(rel < 0.0) || any(rel >= hi)) return 0.0;
    uint3 base = uint3(floor(rel));
    float3 f = rel - floor(rel);
    float r = float(pu.atlas.y), tile = r + 2.0;
    float2 inv_atlas = 1.0 / float2(pu.atlas.zw);
    float3 sum = 0.0;
    float wsum = 0.0;
    for (uint k = 0; k < 8u; k++) {
        uint3 o = uint3(k & 1u, (k >> 1) & 1u, k >> 2);
        uint3 c = base + o;
        uint i = c.x + pu.dims.x * (c.y + pu.dims.y * c.z);
        float4 po = off[i];
        if (po.w == 0.0) continue;
        float3 pp = pu.origin.xyz + float3(c) * s + po.xyz;
        float3 tri = select(1.0 - f, f, bool3(o == 1u));
        float3 to = pp - pz;
        float dist = max(length(to), 1e-4);
        float2 e = oct_encode(-to / dist) * 0.5 + 0.5;
        float2 tile_o = atlas_tile(i, pu.atlas.x, pu.params.y) * tile + 1.0;
        float2 m = vis.sample(probe_s, (tile_o + e * r) * inv_atlas).rg;
        float w = 1.0;
        if (dist > m.x) {
            float var = abs(m.y - m.x * m.x);
            float cheb = var / (var + (dist - m.x) * (dist - m.x));
            w = max(cheb * cheb * cheb, 0.05);
        }
        if (w < 0.2) w *= w * w / 0.04;
        w *= tri.x * tri.y * tri.z;
        sum += fog_sh_phase(sh + i * 9u, d, g) * w;
        wsum += w;
    }
    ok = wsum > 1e-6;
    return ok ? sum / wsum : 0.0;
}

kernel void vfog_inject(constant View& v [[buffer(0)]],
                        constant CsmV3& csm [[buffer(1)]],
                        device const half4* probe_sh [[buffer(2)]],
                        device const float4* probe_off [[buffer(3)]],
                        constant ProbeU& pu [[buffer(4)]],
                        device const LightV3* lights [[buffer(5)]],
                        device const uint2* light_cells [[buffer(6)]],
                        device const uint* light_idx [[buffer(7)]],
                        device const ShadowFaceV3* shadow_faces [[buffer(8)]],
                        constant LightGridU& lg [[buffer(10)]],
                        constant FogU& f [[buffer(12)]],
                        device const EmitterV3* em [[buffer(14)]],
                        device const uint2* em_cells [[buffer(15)]],
                        device const uint* em_idx [[buffer(16)]],
                        constant EmitterU& eu [[buffer(17)]],
                        texture2d<float> em_vis [[texture(18)]],
                        texture3d<float, access::write> out [[texture(0)]],
                        depth2d<float> csm0 [[texture(4)]],
                        depth2d<float> csm1 [[texture(5)]],
                        depth2d<float> csm2 [[texture(6)]],
                        depth2d<float> csm3 [[texture(7)]],
                        texture2d<float> probe_vis [[texture(9)]],
                        depth2d<float> shadow_atlas [[texture(10)]],
                        uint3 gid [[thread_position_in_grid]]) {
    if (any(gid >= f.dims.xyz)) return;
    float3 rd = pixel_ray(v, (float2(gid.xy) + 0.5) * f.grid.w);
    float c = max(dot(rd, f.fwd.xyz), 1e-3);
    float ta = fog_boundary(f, float(gid.z)) / c, tb = fog_boundary(f, float(gid.z + 1u)) / c;
    float sigma = fog_optical_depth(f, rd * ta, rd, tb - ta) / max(tb - ta, 1e-6);
    if (sigma <= 0.0) { out.write(float4(0.0), gid); return; }
    float3 p = rd * (0.5 * (ta + tb));
    float g = f.medium.w;
    // sun: physical irradiance π × E (engine units have no 1/π)
    float3 li = 0.0;
    if ((v.flags.x & 4u) == 0u) {
        float3 L = v.sun_dir.xyz;
        li += M_PI_F * v.sun_color.rgb * fog_phase(g, dot(L, rd)) * fog_sun_shadow(csm, csm0, csm1, csm2, csm3, p)
            * fog_transmittance(f, p, L);
    }
    // ambient: the probe field (sky, bounce, baked emitters), else the open sky
    bool ok = false;
    float3 amb = fog_probe_radiance(v, pu, probe_sh, probe_off, probe_vis, p, rd, g, ok);
    li += ok ? amb : fog_sh_phase(v.sky_sh, rd, g);
    // per-pixel lights (as v3_light, without the surface terms). 1/d² is averaged over the
    // froxel's segment of the centre ray (closed form, widened by the froxel's footprint), the
    // other terms are taken at the segment's closest point to the light, and the light must
    // reach the froxel's front too: a froxel straddling a wall or a lantern head doesn't take
    // the light of a fixture inside it.
    if (lg.dims.w > 0u) {
        float3 pz = p - v.origin.xyz;
        int3 cc = int3(floor((pz - lg.origin.xyz) / lg.origin.w));
        float tile_ang = length(pixel_ray(v, (float2(gid.xy) + 0.5) * f.grid.w + float2(f.grid.w, 0.0)) - rd);
        if (all(cc >= 0) && all(cc < int3(lg.dims.xyz))) {
            uint2 cell = light_cells[cc.x + int(lg.dims.x) * (cc.y + int(lg.dims.y) * cc.z)];
            for (uint k = 0; k < cell.y; k++) {
                LightV3 l = lights[light_idx[cell.x + k]];
                float3 lc = l.pos_range.xyz + v.origin.xyz;            // camera-relative
                float tc = dot(lc, rd);
                float tq = clamp(tc, ta, tb);
                float3 q = rd * tq;                                    // closest point on the segment
                float3 to = lc - q;
                float d2 = dot(to, to);
                float r2 = l.pos_range.w * l.pos_range.w;
                if (d2 >= r2) continue;
                float d = max(sqrt(d2), 1e-4);
                float3 Ll = to / d;
                float foot = 0.5 * tile_ang * max(tc, ta);
                float hh = max(dot(lc, lc) - tc * tc, 0.0) + l.params.y + foot * foot;
                float h = sqrt(max(hh, 1e-8));
                float inv_d2 = (atan((tb - tc) / h) - atan((ta - tc) / h)) / (h * (tb - ta));
                uint kind = uint(l.color_kind.w);
                float lobe = 1.0;
                if (kind == 1u) {
                    float cs = dot(l.dir_cos.xyz, -Ll);
                    float sm = l.params.x;
                    lobe = cs <= l.dir_cos.w ? 0.0 : (sm > 0.0 && cs - l.dir_cos.w < sm ? smoothstep(0.0, 1.0, (cs - l.dir_cos.w) / sm) : 1.0);
                } else if (kind == 2u) {
                    lobe = max(dot(l.dir_cos.xyz, -Ll), 0.0);
                }
                if (lobe <= 0.0) continue;
                if (l.params.z >= 0.0) {
                    float3 front = rd * ta - lc;
                    lobe *= min(light_shadow(shadow_faces, shadow_atlas, uint(l.params.z), kind == 0u, -to, float3(0.0)),
                                light_shadow(shadow_faces, shadow_atlas, uint(l.params.z), kind == 0u, front, float3(0.0)));
                    if (lobe <= 0.0) continue;
                }
                float w = max(1.0 - (d2 / r2) * (d2 / r2), 0.0);
                float e = lobe * w * w * inv_d2;
                li += M_PI_F * l.color_kind.rgb * e * fog_phase(g, dot(Ll, rd)) * exp(-fog_optical_depth(f, q, Ll, d));
            }
        }
    }
    // emitter lights within their runtime range (the probes hold the rest): the same segment
    // average, visibility from their baked maps at the closest point
    if (eu.dims.w > 0u) {
        float3 pz = p - v.origin.xyz;
        int3 cc = int3(floor((pz - eu.origin.xyz) / eu.origin.w));
        float tile_ang = length(pixel_ray(v, (float2(gid.xy) + 0.5) * f.grid.w + float2(f.grid.w, 0.0)) - rd);
        float r2 = eu.params.x * eu.params.x;
        if (all(cc >= 0) && all(cc < int3(eu.dims.xyz))) {
            uint2 cell = em_cells[cc.x + int(eu.dims.x) * (cc.y + int(eu.dims.y) * cc.z)];
            for (uint k = 0; k < cell.y; k++) {
                EmitterV3 e = em[em_idx[cell.x + k]];
                // a segment light: its point closest to the froxel, softened by its spread
                float3 ql;
                emitter_inv_d2(e, pz, ql);
                float3 lc = ql + v.origin.xyz;                          // camera-relative
                float tc = dot(lc, rd);
                float3 q = rd * clamp(tc, ta, tb);
                float3 to = lc - q;
                float d2 = dot(to, to);
                if (d2 >= r2) continue;
                float d = max(sqrt(d2), 1e-4);
                float3 Ll = to / d;
                float lobe = dot(e.normal_vis.xyz, -Ll);
                if (lobe <= 0.0) continue;
                float foot = 0.5 * tile_ang * max(tc, ta);
                float h = sqrt(max(max(dot(lc, lc) - tc * tc, 0.0) + e.pos_radius.w + dot(e.axis.xyz, e.axis.xyz) / 3.0 + foot * foot, 1e-8));
                float inv_d2 = (atan((tb - tc) / h) - atan((ta - tc) / h)) / (h * (tb - ta));
                float w = 1.0 - (d2 / r2) * (d2 / r2);
                float vis = emitter_visibility(eu, em_vis, uint(e.normal_vis.w), -Ll, d);
                li += M_PI_F * e.intensity.rgb * (lobe * w * w * inv_d2 * vis) * fog_phase(g, dot(Ll, rd));
            }
        }
    }
    // stored: albedo × in-scattered radiance, extinction (the integral multiplies by σt)
    out.write(float4(f.albedo.rgb * li, sigma), gid);
}

kernel void vfog_integrate(constant View& v [[buffer(0)]],
                           constant FogU& f [[buffer(12)]],
                           texture3d<float> in [[texture(0)]],
                           texture3d<float, access::write> out [[texture(1)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (any(gid >= f.dims.xy)) return;
    float3 rd = pixel_ray(v, (float2(gid) + 0.5) * f.grid.w);
    float c = max(dot(rd, f.fwd.xyz), 1e-3);
    float3 acc = 0.0;
    float T = 1.0;
    float b0 = 0.0;
    for (uint k = 0; k < f.dims.z; k++) {
        float b1 = fog_boundary(f, float(k + 1u));
        float4 s = in.read(uint3(gid, k));
        float tr = exp(-s.a * (b1 - b0) / c);
        // ∫ σt · (albedo · L) · T(s) ds over the step = albedo · L · (1 − e^(−σt·ds))
        acc += T * s.rgb * (1.0 - tr);
        T *= tr;
        out.write(float4(acc, T), uint3(gid, k));
        b0 = b1;
    }
}

// The fog over the lit image (after v3_light; a separate pass: in v3_light the lookup cost
// 0.75 ms through register pressure): radiance × T + in-scatter at each pixel's depth, sky
// behind the whole volume. Debug views: the full radiance is in `rad` (t.refl), view 12 shows
// the in-scatter, 13 the transmittance.
kernel void vfog_apply(constant View& v [[buffer(0)]],
                       constant FogU& f [[buffer(12)]],
                       texture2d<float> in_depth [[texture(0)]],
                       texture3d<float> vol [[texture(1)]],
                       texture2d<float, access::read_write> hdr [[texture(2)]],
                       texture2d<float, access::read_write> rad [[texture(3)]],
                       uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(v.resolution.x) || gid.y >= uint(v.resolution.y)) return;
    float2 px = float2(gid) + 0.5 + v.jitter.xy;
    float d = in_depth.read(gid).r;
    float z = 1e9;
    if (d > 0.0) {
        float2 ndc = float2(px.x * v.resolution.z * 2.0 - 1.0, 1.0 - px.y * v.resolution.w * 2.0);
        float4 ph = v.inv_view_proj * float4(ndc, d, 1.0);
        z = dot(ph.xyz / ph.w, f.fwd.xyz);
    }
    float4 fv = fog_lookup(v, f, vol, px, z);
    bool dbg = v.flags.z != 0u || (v.flags.x & (1u << 29)) != 0u;
    if (dbg) {
        rad.write(float4(rad.read(gid).rgb * fv.a + fv.rgb, 1.0), gid);
        if (v.flags.z == 12u) hdr.write(float4(fv.rgb, 1.0), gid);
        else if (v.flags.z == 13u) hdr.write(float4(fv.aaa, 1.0), gid);
    } else {
        hdr.write(float4(hdr.read(gid).rgb * fv.a + fv.rgb, 1.0), gid);
    }
}
