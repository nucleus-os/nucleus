// Renderer v3 mesh-only frame (Homo Infinitus Homo Infinitus docs/RENDERER_V3.md, milestone C): metres, camera-relative.
//
// Coordinates: the GPU works relative to the camera (the camera sits at the origin). Instances
// are stored relative to their zone's origin; `View.origin` = zone origin − camera (computed in
// f64 on the CPU each frame) is added after the instance transform, so precision holds anywhere
// in a galaxy-sized world.
//
// Passes:
//   v3_cull / v3_os            culling (compute, or object shaders) — LOD cut, frustum, occlusion
//   v3_vs / v3_ms / v3_ms_obj  visibility raster: depth + visibility id only
//   v3_resolve                 material pass: G-buffer (normal + AO, albedo + roughness, emissive +
//                              metallic), device depth and motion for MetalFX
//   ssr_*                      screen-space reflections (ssr.metal), before v3_light
//   v3_light                   sun (cascades) + sky irradiance (SH) + specular + emission; sky
#include <metal_stdlib>
#include "../ShaderHeaders/v3.h"
#include "../ShaderHeaders/v3_lighting.h"
#include "../ShaderHeaders/v3_fog.h"
using namespace metal;

static inline float3 vtx_unoct(uint e) { return gb_unoct(unpack_snorm2x16_to_float(e)); }

struct TexTable { array<texture2d<float>, 4096> t; };

constant uint VIS_TMESH = 0x80000000u;
constant uint NO_TEX = 0xFFFFFFFFu;
constexpr sampler tex_s(address::repeat, filter::linear, mip_filter::linear, max_anisotropy(8));

// ---------------------------------------------------------------- culling

static inline bool sphere_visible(float3 c, float r, float4x4 m) {
    float4 r0 = float4(m[0][0], m[1][0], m[2][0], m[3][0]);
    float4 r1 = float4(m[0][1], m[1][1], m[2][1], m[3][1]);
    float4 r3 = float4(m[0][3], m[1][3], m[2][3], m[3][3]);
    float4 planes[4] = { r3 + r0, r3 - r0, r3 + r1, r3 - r1 };
    for (uint f = 0; f < 4u; f++) {
        float4 p = planes[f];
        if (dot(p.xyz, c) + p.w < -r * length(p.xyz)) return false;
    }
    return true;
}

// Projected LOD error (pixels / threshold) of bounds centred at `c` (camera-relative). The
// same computation for a group's parent test and its children's self test keeps every cut of
// the DAG consistent.
static inline float lod_error(float3 c, float r, float err, constant TCullParams& cp) {
    return err / max(length(c) - r, cp.znear) * cp.lod_scale;
}

// Occlusion against the previous frame's depth pyramid (depth_pyramid: the farthest depth of
// each 8 / 32 / 128 px tile, reverse Z: the smallest), with the previous view-projection
// re-expressed relative to this frame's camera. A box is occluded if its nearest point is farther
// than everything already drawn over its screen rectangle.
static inline bool occluded(float3 wl, float3 wh, constant View& v, texture2d<float> h0, texture2d<float> h1, texture2d<float> h2) {
    float2 smin = float2(1e9), smax = float2(-1e9);
    float znear = 0.0;
    for (uint k = 0; k < 8u; k++) {
        float3 c = float3((k & 1u) ? wh.x : wl.x, (k & 2u) ? wh.y : wl.y, (k & 4u) ? wh.z : wl.z);
        float4 p = v.prev_view_proj * float4(c, 1.0);
        if (p.w <= 1e-3) return false;
        float2 uv = float2(p.x / p.w * 0.5 + 0.5, 0.5 - p.y / p.w * 0.5);
        smin = min(smin, uv); smax = max(smax, uv);
        znear = max(znear, p.z / p.w);
    }
    smin = clamp(smin, 0.0, 1.0); smax = clamp(smax, 0.0, 1.0);
    float2 res = v.resolution.xy;
    float2 ext = (smax - smin) * res;
    float size = max(ext.x, ext.y);
    uint lvl = size <= 32.0 ? 0u : size <= 128.0 ? 1u : size <= 512.0 ? 2u : 3u;
    if (lvl == 3u) return false;
    float texel = lvl == 0u ? 8.0 : lvl == 1u ? 32.0 : 128.0;
    int2 a = int2(floor(smin * res / texel)), b = int2(floor(smax * res / texel));
    float farthest = 1.0;
    for (int y = a.y; y <= b.y; y++) {
        for (int x = a.x; x <= b.x; x++) {
            uint2 q = uint2(x, y);
            float d = lvl == 0u ? h0.read(min(q, uint2(h0.get_width() - 1, h0.get_height() - 1))).r
                    : lvl == 1u ? h1.read(min(q, uint2(h1.get_width() - 1, h1.get_height() - 1))).r
                                : h2.read(min(q, uint2(h2.get_width() - 1, h2.get_height() - 1))).r;
            farthest = min(farthest, d);
        }
    }
    return znear < farthest * 0.999;
}

static inline bool cluster_visible(constant View& v, device const GpuCluster* cl, TInstance inst, uint ci, constant TCullParams& cp,
                            texture2d<float> hzb0, texture2d<float> hzb1, texture2d<float> hzb2) {
    float3 off = v.origin.xyz;
    if (!sphere_visible(inst.sphere.xyz + off, inst.sphere.w, cp.cull_vp)) return false;
    GpuCluster c = cl[ci];
    float scale = length(inst.model[0].xyz);
    float3 sc = (inst.model * float4(c.self_lod.xyz, 1.0)).xyz + off;
    if (lod_error(sc, c.self_lod.w * scale, c.errors.x * scale, cp) > 1.0) return false;
    if (c.errors.y < 3.0e38) {
        float3 pc = (inst.model * float4(c.parent_lod.xyz, 1.0)).xyz + off;
        if (lod_error(pc, c.parent_lod.w * scale, c.errors.y * scale, cp) <= 1.0) return false;
    }
    float3 cc = (inst.model * float4(c.sphere.xyz, 1.0)).xyz + off;
    float r = c.sphere.w * scale;
    if (!sphere_visible(cc, r, cp.cull_vp)) return false;
    if ((cp.mode & 1u) != 0u && occluded(cc - r, cc + r, v, hzb0, hzb1, hzb2)) return false;
    return true;
}

kernel void v3_cull(constant View& v [[buffer(0)]],
                    device const GpuCluster* cl [[buffer(1)]],
                    device const TInstance* insts [[buffer(2)]],
                    device uint2* list [[buffer(3)]],
                    device atomic_uint* args [[buffer(4)]],
                    constant TCullParams& cp [[buffer(5)]],
                    texture2d<float> hzb0 [[texture(0)]],
                    texture2d<float> hzb1 [[texture(1)]],
                    texture2d<float> hzb2 [[texture(2)]],
                    uint2 tid [[thread_position_in_grid]]) {
    if (tid.x >= cp.cluster_count || tid.y >= cp.instance_count) return;
    uint ii = cp.first_instance + tid.y;
    uint ci = cp.first_cluster + tid.x;
    if (!cluster_visible(v, cl, insts[ii], ci, cp, hzb0, hzb1, hzb2)) return;
    uint bin = cl[ci].flags & 1u;
    uint o = atomic_fetch_add_explicit(&args[bin * 4u + 1u], 1u, memory_order_relaxed);
    if (o < cp.cap) list[bin * cp.cap + o] = uint2(ii, ci);
}

kernel void v3_args_reset(device uint* args [[buffer(4)]], uint tid [[thread_position_in_grid]]) {
    if (tid == 0u) {
        for (uint b = 0; b < 2u; b++) {
            args[b * 4u] = 128u * 3u; args[b * 4u + 1u] = 0u; args[b * 4u + 2u] = 0u; args[b * 4u + 3u] = 0u;
        }
    }
}

kernel void v3_ms_args(device const uint* args [[buffer(4)]], device uint* margs [[buffer(8)]], constant uint& cap [[buffer(9)]],
                       uint tid [[thread_position_in_grid]]) {
    if (tid < 2u) {
        margs[tid * 4u] = min(args[tid * 4u + 1u], cap);
        margs[tid * 4u + 1u] = 1u;
        margs[tid * 4u + 2u] = 1u;
        margs[tid * 4u + 3u] = 0u;
    }
}

// ---------------------------------------------------------------- visibility raster

struct V3Out {
    float4 pos [[position]];
    float2 uv;
    uint entry [[flat]];
    uint tri [[flat]];
    uint mat [[flat]];
};

static inline float4 project(constant View& v, float3 p) {
    float4 clip = v.view_proj * float4(p, 1.0);
    // sub-pixel jitter (the material pass reconstructs rays through the same sample positions)
    clip.xy -= float2(2.0 * v.jitter.x * v.resolution.z, -2.0 * v.jitter.y * v.resolution.w) * clip.w;
    return clip;
}

vertex V3Out v3_vs(uint vid [[vertex_id]],
                   uint iid [[instance_id]],
                   constant View& v [[buffer(0)]],
                   device const TVertex* verts [[buffer(1)]],
                   device const GpuCluster* cl [[buffer(2)]],
                   constant TDrawC& d [[buffer(3)]],
                   device const TInstance* insts [[buffer(4)]],
                   device const uint* cvert [[buffer(5)]],
                   device const uchar* ctri [[buffer(6)]],
                   device const uint2* list [[buffer(7)]]) {
    V3Out o;
    o.pos = float4(0.0, 0.0, 0.0, 1.0);   // degenerate unless filled below
    o.uv = float2(0.0);
    uint t = vid / 3u;
    o.entry = d.info.x + iid; o.tri = t; o.mat = 0u;
    if (iid >= d.info.y) return o;
    uint2 e = list[d.info.x + iid];
    GpuCluster c = cl[e.y];
    if (t >= (c.counts >> 8)) return o;
    TVertex tv = verts[cvert[c.vertex_offset + uint(ctri[c.triangle_offset + vid])]];
    o.pos = project(v, (insts[e.x].model * float4(float3(tv.pos), 1.0)).xyz + v.origin.xyz);
    o.uv = float2(tv.u, tv.v);
    o.mat = c.material;
    return o;
}

struct V3MsVert {
    float4 pos [[position]];
    float2 uv;
};
struct V3MsPrim {
    uint entry [[flat]];
    uint tri [[flat]];
    uint mat [[flat]];
};
using V3Mesh = metal::mesh<V3MsVert, V3MsPrim, 128, 128, topology::triangle>;

static inline void emit_cluster(V3Mesh m, uint entry, uint lid, constant View& v, device const TVertex* verts, device const GpuCluster* cl,
                         device const TInstance* insts, device const uint* cvert, device const uchar* ctri, device const uint2* list) {
    uint2 e = list[entry];
    GpuCluster c = cl[e.y];
    uint nv = c.counts & 255u, nt = c.counts >> 8;
    if (lid < nv) {
        TVertex tv = verts[cvert[c.vertex_offset + lid]];
        V3MsVert o;
        o.pos = project(v, (insts[e.x].model * float4(float3(tv.pos), 1.0)).xyz + v.origin.xyz);
        o.uv = float2(tv.u, tv.v);
        m.set_vertex(lid, o);
    }
    if (lid < nt) {
        uint b = c.triangle_offset + lid * 3u;
        m.set_index(lid * 3u, ctri[b]);
        m.set_index(lid * 3u + 1u, ctri[b + 1u]);
        m.set_index(lid * 3u + 2u, ctri[b + 2u]);
        V3MsPrim p;
        p.entry = entry;
        p.tri = lid;
        p.mat = c.material;
        m.set_primitive(lid, p);
    }
    if (lid == 0u) m.set_primitive_count(nt);
}

[[mesh]] void v3_ms(V3Mesh m,
                    uint tg [[threadgroup_position_in_grid]],
                    uint lid [[thread_index_in_threadgroup]],
                    constant View& v [[buffer(0)]],
                    device const TVertex* verts [[buffer(1)]],
                    device const GpuCluster* cl [[buffer(2)]],
                    constant TDrawC& d [[buffer(3)]],
                    device const TInstance* insts [[buffer(4)]],
                    device const uint* cvert [[buffer(5)]],
                    device const uchar* ctri [[buffer(6)]],
                    device const uint2* list [[buffer(7)]]) {
    if (tg >= d.info.y) {
        if (lid == 0u) m.set_primitive_count(0);
        return;
    }
    emit_cluster(m, d.info.x + tg, lid, v, verts, cl, insts, cvert, ctri, list);
}

struct ObjPayload { uint entries[32]; };

[[object]] void v3_os(object_data ObjPayload& pl [[payload]],
                      mesh_grid_properties mgp,
                      uint tg [[threadgroup_position_in_grid]],
                      uint lid [[thread_index_in_threadgroup]],
                      constant View& v [[buffer(0)]],
                      device const GpuCluster* cl [[buffer(2)]],
                      device const TInstance* insts [[buffer(4)]],
                      device uint2* list [[buffer(7)]],
                      device atomic_uint* args [[buffer(8)]],
                      constant TCullParams& cp [[buffer(9)]],
                      texture2d<float> hzb0 [[texture(0)]],
                      texture2d<float> hzb1 [[texture(1)]],
                      texture2d<float> hzb2 [[texture(2)]]) {
    uint item = tg * 32u + lid;
    uint bin = (cp.mode >> 2) & 1u;
    bool vis = false;
    uint ii = 0u, ci = 0u;
    if (item < cp.cluster_count * cp.instance_count) {
        ii = cp.first_instance + item / cp.cluster_count;
        ci = cp.first_cluster + item % cp.cluster_count;
        vis = (cl[ci].flags & 1u) == bin && cluster_visible(v, cl, insts[ii], ci, cp, hzb0, hzb1, hzb2);
    }
    uint idx = simd_prefix_exclusive_sum(uint(vis));
    uint n = simd_sum(uint(vis));
    uint base = 0u;
    if (simd_is_first() && n > 0u) base = atomic_fetch_add_explicit(&args[bin * 4u + 1u], n, memory_order_relaxed);
    base = simd_broadcast_first(base);
    if (vis && base + idx < cp.cap) {
        uint entry = bin * cp.cap + base + idx;
        list[entry] = uint2(ii, ci);
        pl.entries[idx] = entry;
    }
    if (lid == 0u) mgp.set_threadgroups_per_grid(uint3(base + n <= cp.cap ? n : 0u, 1u, 1u));
}

[[mesh]] void v3_ms_obj(V3Mesh m,
                        const object_data ObjPayload& pl [[payload]],
                        uint tg [[threadgroup_position_in_grid]],
                        uint lid [[thread_index_in_threadgroup]],
                        constant View& v [[buffer(0)]],
                        device const TVertex* verts [[buffer(1)]],
                        device const GpuCluster* cl [[buffer(2)]],
                        device const TInstance* insts [[buffer(4)]],
                        device const uint* cvert [[buffer(5)]],
                        device const uchar* ctri [[buffer(6)]],
                        device const uint2* list [[buffer(7)]]) {
    emit_cluster(m, pl.entries[tg], lid, v, verts, cl, insts, cvert, ctri, list);
}

static inline uint vis_id(V3Out in) {
    return VIS_TMESH | (in.entry << 7) | (in.tri & 127u);
}

// glTF alpha mask (blend materials too, at their 0.5 default cutoff, until a transparency pass).
static inline void alpha_test(V3Out in, device const TMaterial* mats, constant TexTable& tt) {
    TMaterial m = mats[in.mat];
    if (m.tex2.y == 0u) return;
    float a = m.base_color.a;
    if (m.tex.x != NO_TEX) a *= tt.t[m.tex.x].sample(tex_s, in.uv).a;
    if (a < as_type<float>(m.tex2.z)) discard_fragment();
}

fragment uint v3_fs(V3Out in [[stage_in]]) {
    return vis_id(in);
}

fragment uint v3_fs_masked(V3Out in [[stage_in]], device const TMaterial* mats [[buffer(1)]], constant TexTable& tt [[buffer(2)]]) {
    alpha_test(in, mats, tt);
    return vis_id(in);
}

fragment void v3_fs_shadow() {}

fragment void v3_fs_shadow_masked(V3Out in [[stage_in]], device const TMaterial* mats [[buffer(1)]], constant TexTable& tt [[buffer(2)]]) {
    alpha_test(in, mats, tt);
}

// ---------------------------------------------------------------- material pass

// Barycentrics of the points where rays from the camera (origin) meet a triangle's plane
// (extrapolated outside the triangle, as the neighbour-pixel derivatives need). The triangle's
// terms are shared by the pixel's three rays; a ray's length doesn't matter.
struct RayTri {
    float3 a, e1, e2, n;
    float an, d00, d01, d11, inv_den;
};
static inline RayTri ray_tri(float3 a, float3 b, float3 c) {
    RayTri r;
    r.a = a;
    r.e1 = b - a;
    r.e2 = c - a;
    r.n = cross(r.e1, r.e2);
    r.an = dot(a, r.n);
    r.d00 = dot(r.e1, r.e1);
    r.d01 = dot(r.e1, r.e2);
    r.d11 = dot(r.e2, r.e2);
    r.inv_den = 1.0 / (r.d00 * r.d11 - r.d01 * r.d01);
    return r;
}
static inline float3 ray_bary(RayTri r, float3 rd) {
    float3 v2 = rd * (r.an / dot(rd, r.n)) - r.a;
    float d20 = dot(v2, r.e1), d21 = dot(v2, r.e2);
    float bv = (r.d11 * d20 - r.d01 * d21) * r.inv_den, bw = (r.d00 * d21 - r.d01 * d20) * r.inv_den;
    return float3(1.0 - bv - bw, bv, bw);
}

kernel void v3_resolve(constant View& v [[buffer(0)]],
                       device const TVertex* verts [[buffer(1)]],
                       device const GpuCluster* cl [[buffer(2)]],
                       device const TInstance* insts [[buffer(3)]],
                       device const uint* cvert [[buffer(4)]],
                       device const TMaterial* mats [[buffer(5)]],
                       constant TexTable& tt [[buffer(6)]],
                       device const uchar* ctri [[buffer(8)]],
                       device const uint2* list [[buffer(9)]],
                       depth2d<float> depth [[texture(0)]],
                       texture2d<uint> vis [[texture(1)]],
                       texture2d<float, access::write> out_normal [[texture(2)]],
                       texture2d<float, access::write> out_s0 [[texture(3)]],
                       texture2d<uint, access::write> out_s1 [[texture(4)]],
                       texture2d<float, access::write> out_depth [[texture(5)]],
                       texture2d<float, access::write> out_motion [[texture(6)]],
                       texture2d<float, access::write> out_gtao [[texture(7)]],
                       constant float4& gk [[buffer(10)]],
                       uint2 gid [[thread_position_in_grid]]) {
    // out_depth: level 0 of the depth pyramid (ssr.rs), padded to whole 128-px tiles: the
    // padding is infinitely far (0)
    if (gid.x >= uint(v.resolution.x) || gid.y >= uint(v.resolution.y)) {
        if (gid.x < out_depth.get_width() && gid.y < out_depth.get_height()) out_depth.write(float4(0.0), gid);
        return;
    }
    float2 px = float2(gid) + 0.5 + v.jitter.xy;
    // the pixel's ray, unnormalized: a point on the near plane (the unprojection's w is the same
    // for every pixel and positive), and its neighbours' one pixel right and down
    float2 ndc = float2(px.x * v.resolution.z * 2.0 - 1.0, 1.0 - px.y * v.resolution.w * 2.0);
    float3 rd = (v.inv_view_proj * float4(ndc, 1.0, 1.0)).xyz;
    // the current position of anything on this ray is px (unjittered projection, jittered px)
    float2 cur = px * v.resolution.zw;
    uint id = vis.read(gid).r;
    float dd = depth.read(gid);
    out_depth.write(float4(dd), gid);
    // GTAO's level 0 (gk: x = near plane, y = emitted luminance above which a surface doesn't
    // occlude, z = 1: GTAO on): view depth, negative on emitters (gtao.metal)
    bool gtao = gk.z > 0.0;
    if ((id & VIS_TMESH) == 0u) {
        if (gtao) out_gtao.write(float4(GTAO_SKY), gid);
        // sky: motion of a direction (camera rotation only)
        float2 prev = clip_uv(v.prev_view_proj * float4(rd, 0.0));
        out_motion.write(float4(prev - cur, 0.0, 0.0), gid);
        out_normal.write(float4(0.0), gid);
        out_s0.write(float4(0.0), gid);
        out_s1.write(uint4(0u), gid);
        return;
    }
    uint2 e = list[(id >> 7) & 0xFFFFFFu];
    uint t = id & 127u;
    GpuCluster c = cl[e.y];
    float4x4 model = insts[e.x].model;
    float3 off = v.origin.xyz;
    uint tb3 = c.triangle_offset + t * 3u;
    TVertex va = verts[cvert[c.vertex_offset + uint(ctri[tb3])]];
    TVertex vb = verts[cvert[c.vertex_offset + uint(ctri[tb3 + 1u])]];
    TVertex vc = verts[cvert[c.vertex_offset + uint(ctri[tb3 + 2u])]];
    float3 a = (model * float4(float3(va.pos), 1.0)).xyz + off;
    float3 b = (model * float4(float3(vb.pos), 1.0)).xyz + off;
    float3 c3 = (model * float4(float3(vc.pos), 1.0)).xyz + off;
    float2 ta = float2(va.u, va.v), tb = float2(vb.u, vb.v), tc = float2(vc.u, vc.v);

    float3 rx = rd + v.inv_view_proj[0].xyz * (2.0 * v.resolution.z), ry = rd - v.inv_view_proj[1].xyz * (2.0 * v.resolution.w);
    RayTri tri = ray_tri(a, b, c3);
    float3 w0 = ray_bary(tri, rd), wx = ray_bary(tri, rx), wy = ray_bary(tri, ry);
    float2 st = ta * w0.x + tb * w0.y + tc * w0.z;
    float2 dsx = ta * wx.x + tb * wx.y + tc * wx.z - st;
    float2 dsy = ta * wy.x + tb * wy.y + tc * wy.z - st;

    TMaterial m = mats[c.material];
    float4 base = m.base_color;
    if (m.tex.x != NO_TEX) base *= tt.t[m.tex.x].sample(tex_s, st, gradient2d(dsx, dsy));
    float metal = m.params.x, rough = m.params.y;
    if (m.tex.y != NO_TEX) {
        float4 mr = tt.t[m.tex.y].sample(tex_s, st, gradient2d(dsx, dsy));
        rough *= mr.g;
        metal *= mr.b;
    }
    float3 emissive = m.emissive.rgb;
    if (m.tex.w != NO_TEX) emissive *= tt.t[m.tex.w].sample(tex_s, st, gradient2d(dsx, dsy)).rgb;
    float ao = 1.0;
    if (m.tex2.x != NO_TEX) ao = 1.0 + m.params.w * (tt.t[m.tex2.x].sample(tex_s, st, gradient2d(dsx, dsy)).r - 1.0);

    // shading normal: the interpolated vertex normal, perturbed by the normal map in the
    // vertices' MikkTSpace frame (hi_asset: from the glTF's tangents or computed as Blender
    // does), evaluated as MikkTSpace specifies for baked maps: the interpolated normal and
    // tangent unnormalized, the bitangent per pixel. A surface seen from behind (double-sided)
    // turns the whole frame.
    float3 vN = (model * float4(vtx_unoct(va.normal) * w0.x + vtx_unoct(vb.normal) * w0.y + vtx_unoct(vc.normal) * w0.z, 0.0)).xyz;
    float3 nrm = normalize(vN);
    float3 ng = tri.n;                // geometric normal (only its side matters)
    if (dot(ng, rd) > 0.0) ng = -ng;
    float side = dot(nrm, ng) < 0.0 ? -1.0 : 1.0;
    nrm *= side;
    if (m.tex.z != NO_TEX) {
        float3 vT = (model * float4(vtx_unoct(va.tangent) * w0.x + vtx_unoct(vb.tangent) * w0.y + vtx_unoct(vc.tangent) * w0.z, 0.0)).xyz;
        float3 vB = va.tangent_w * cross(vN, vT);
        float3 tn = float3(tt.t[m.tex.z].sample(tex_s, st, gradient2d(dsx, dsy)).xy * 2.0 - 1.0, 0.0);
        tn.z = sqrt(saturate(1.0 - dot(tn.xy, tn.xy)));
        tn.xy *= m.params.z;
        float3 pn = vT * tn.x + vB * tn.y + vN * tn.z;
        if (dot(pn, pn) > 1e-12) nrm = side * normalize(pn);
    }
    // debug (ENGINE_DEBUG_MASK): 24 base colour, 25 UVs, 26 clusters
    uint dbg = v.flags.x;
    if ((dbg & (1u << 24)) != 0u) { emissive = base.rgb; base = float4(0.0, 0.0, 0.0, 1.0); }
    if ((dbg & (1u << 25)) != 0u) { emissive = float3(fract(st), 0.0); base = float4(0.0, 0.0, 0.0, 1.0); }
    if ((dbg & (1u << 26)) != 0u) {
        uint h = e.y * 2654435761u;
        float3 hue = float3(h & 255u, (h >> 8) & 255u, (h >> 16) & 255u) / 255.0;
        emissive = (hue * 0.8 + 0.2) * 0.6 / (1.0 + float(c.depth) * 0.35);
        base = float4(0.0, 0.0, 0.0, 1.0);
    }
    // motion (static geometry: camera motion only), unjittered UVs
    float3 p = a * w0.x + b * w0.y + c3 * w0.z;
    float2 prev = clip_uv(v.prev_view_proj * float4(p, 1.0));
    out_motion.write(float4(prev - cur, 0.0, 0.0), gid);
    // cards (double-sided or alpha-tested: leaves, banners) skip v3_light's probe visibility test
    bool cards = (m.tex2.w & 1u) != 0u || m.tex2.y != 0u;
    out_normal.write(gb_normal_encode(nrm), gid);
    out_s0.write(float4(sqrt(saturate(base.rgb)), clamp(rough, 0.02, 1.0)), gid);
    out_s1.write(gb_s1_encode(emissive, metal, ao, cards), gid);
    if (gtao) {
        float z = dd > 0.0 ? min(gk.x / dd, GTAO_SKY) : GTAO_SKY;
        // the emission as stored (half) and decoded by gb_s1
        if (dd > 0.0 && dot(float3(half3(emissive)), float3(0.2126, 0.7152, 0.0722)) > gk.y) z = -z;
        out_gtao.write(float4(z), gid);
    }
}

// ---------------------------------------------------------------- depth pyramids

// Both depth pyramids in one pass over the device depth (reverse Z):
//   - SSR's: the closest depth (max) per tile, levels 0–7 in one R32F texture, padded to whole
//     128-px tiles (padding = 0 = infinitely far). Level 0 is the device depth itself, written
//     by v3_resolve (with the padding);
//   - the cull's: the farthest depth (min) at levels 3 / 5 / 7 (8 / 32 / 128 px), one texture
//     each, read by the next frame's occlusion test.
// depth_pyramid: one 16×16 group per 64×64-px tile; each thread gathers a 4×4 block (four 2×2
// gathers) into levels 1 and 2, then the group reduces levels 3–6 in threadgroup memory.
// depth_pyramid_top: level 7. Sizes come from the CPU: get_width() of a mip view is wrong
// (ssr.metal).
static inline float2 dp_combine(float2 a, float2 b) { return float2(max(a.x, b.x), min(a.y, b.y)); }

kernel void depth_pyramid(texture2d<float> l0 [[texture(0)]],
                          texture2d<float, access::write> l1 [[texture(2)]],
                          texture2d<float, access::write> l2 [[texture(3)]],
                          texture2d<float, access::write> l3 [[texture(4)]],
                          texture2d<float, access::write> l4 [[texture(5)]],
                          texture2d<float, access::write> l5 [[texture(6)]],
                          texture2d<float, access::write> l6 [[texture(7)]],
                          texture2d<float, access::write> cull3 [[texture(8)]],
                          texture2d<float, access::write> cull5 [[texture(9)]],
                          uint2 tg [[threadgroup_position_in_grid]],
                          uint2 lid [[thread_position_in_threadgroup]]) {
    threadgroup float2 s[16][16];
    constexpr sampler gs(coord::normalized, filter::nearest, address::clamp_to_edge);
    float2 inv = 1.0 / float2(l0.get_width(), l0.get_height());   // level 0's own view: right
    uint2 base = tg * 64u + lid * 4u;
    float2 v2 = float2(0.0, 1.0);
    for (uint b = 0; b < 4u; b++) {
        uint2 o = uint2(b & 1u, b >> 1u) * 2u;
        // the 2×2 texels around the shared corner of base + o
        float4 g = l0.gather(gs, float2(base + o + 1u) * inv);
        float2 v1 = float2(max(max(g.x, g.y), max(g.z, g.w)), min(min(g.x, g.y), min(g.z, g.w)));
        l1.write(float4(v1.x), (base + o) / 2u);
        v2 = dp_combine(v2, v1);
    }
    l2.write(float4(v2.x), base / 4u);
    s[lid.y][lid.x] = v2;
    // levels 3–6: 8×8, 4×4, 2×2, 1×1 values per group
    for (uint lvl = 3u, n = 8u; lvl <= 6u; lvl++, n /= 2u) {
        threadgroup_barrier(mem_flags::mem_threadgroup);
        bool active = lid.x < n && lid.y < n;
        float2 v = float2(0.0, 1.0);
        if (active) {
            uint2 q = lid * 2u;
            v = dp_combine(dp_combine(s[q.y][q.x], s[q.y][q.x + 1u]), dp_combine(s[q.y + 1u][q.x], s[q.y + 1u][q.x + 1u]));
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if (active) {
            s[lid.y][lid.x] = v;
            uint2 c = tg * n + lid;
            if (lvl == 3u) { l3.write(float4(v.x), c); cull3.write(float4(v.y), c); }
            else if (lvl == 4u) l4.write(float4(v.x), c);
            else if (lvl == 5u) { l5.write(float4(v.x), c); cull5.write(float4(v.y), c); }
            else l6.write(float4(v.x), c);
        }
    }
}

// Level 7: SSR's closest from its level 6, the cull's farthest from its level 5 (4×4 texels).
kernel void depth_pyramid_top(texture2d<float> l6 [[texture(0)]],
                              texture2d<float, access::write> l7 [[texture(1)]],
                              texture2d<float> cull5 [[texture(2)]],
                              texture2d<float, access::write> cull7 [[texture(3)]],
                              constant uint2& size [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= size.x || gid.y >= size.y) return;
    uint2 q = gid * 2u;
    l7.write(float4(max(max(l6.read(q).r, l6.read(q + uint2(1, 0)).r), max(l6.read(q + uint2(0, 1)).r, l6.read(q + uint2(1, 1)).r))), gid);
    float far = 1.0;
    for (uint k = 0; k < 16u; k++) far = min(far, cull5.read(gid * 4u + uint2(k & 3u, k >> 2u)).r);
    cull7.write(float4(far), gid);
}

// ---------------------------------------------------------------- emitter lights

// Irradiance from the emitter lights within EMITTER_RANGE (their near field: the glow of a
// glyph ring or a light strip on the stone next to it), with their baked visibility; v3_light
// adds it to the probes' diffuse field. Evaluated at the top-left pixel of each 2×2 block
// (half resolution: the near field is smooth on screen), then v3_emitters_up restores full
// resolution. A separate pass: in v3_light the loop would cost occupancy for every pixel.
kernel void v3_emitters(constant View& v [[buffer(0)]],
                        device const EmitterV3* em [[buffer(14)]],
                        device const uint2* cells [[buffer(15)]],
                        device const uint* idx [[buffer(16)]],
                        constant EmitterU& eu [[buffer(17)]],
                        texture2d<float> in_depth [[texture(0)]],
                        texture2d<float> in_normal [[texture(1)]],
                        texture2d<float, access::write> out [[texture(2)]],
                        texture2d<float> vis [[texture(18)]],
                        uint2 hid [[thread_position_in_grid]]) {
    if (hid.x >= out.get_width() || hid.y >= out.get_height()) return;
    uint2 gid = min(hid * 2u, uint2(v.resolution.xy) - 1u);
    float d = in_depth.read(gid).r;
    float3 e = 0.0;
    if (d > 0.0 && eu.dims.w > 0u) {
        float2 px = float2(gid) + 0.5 + v.jitter.xy;
        float2 ndc = float2(px.x * v.resolution.z * 2.0 - 1.0, 1.0 - px.y * v.resolution.w * 2.0);
        float4 ph = v.inv_view_proj * float4(ndc, d, 1.0);
        float3 x = ph.xyz / ph.w - v.origin.xyz;              // zone-local
        float3 n = gb_normal(in_normal, gid);
        int3 c = int3(floor((x - eu.origin.xyz) / eu.origin.w));
        if (all(c >= 0) && all(c < int3(eu.dims.xyz))) {
            uint2 cell = cells[c.x + int(eu.dims.x) * (c.y + int(eu.dims.y) * c.z)];
            float3 xo = x + n * 0.05;                          // off the receiver's own surface
            uint lit = 0u;
            for (uint k = 0; k < cell.y; k++) {
                EmitterV3 em_k = em[idx[cell.x + k]];
                float3 L;
                float dist;
                float3 ir = emitter_irradiance(eu, em_k, x, n, L, dist);
                if (all(ir <= 0.0)) continue;
                lit++;
                float3 to = xo - em_k.pos_radius.xyz;
                float dl = length(to);
                e += ir * emitter_visibility(eu, vis, uint(em_k.normal_vis.w), to / max(dl, 1e-4), dl - 0.05);
            }
            // ENGINE_DEBUG_VIEW 14: emitters shading this pixel / 16 (red), the cell's candidates / 64 (green)
            if (v.flags.z == 14u) e = float3(float(lit) / 16.0, float(cell.y) / 64.0, 0.0);
        }
    }
    out.write(float4(e, 1.0), hid);
}

// Full resolution from v3_emitters' half-resolution samples (taken at the even pixels): the
// bilinear neighbours weighted by view-depth and normal similarity. An 8×8 group reads its 5×5
// samples (irradiance, the source pixel's depth and normal) into threadgroup memory once.
kernel void v3_emitters_up(constant View& v [[buffer(0)]],
                           texture2d<float> in_depth [[texture(0)]],
                           texture2d<float> in_normal [[texture(1)]],
                           texture2d<float> in_half [[texture(2)]],
                           texture2d<float, access::write> out [[texture(3)]],
                           uint2 gid [[thread_position_in_grid]],
                           uint2 lid [[thread_position_in_threadgroup]],
                           uint2 tg [[threadgroup_position_in_grid]]) {
    threadgroup float4 hs[5][5];      // rgb = irradiance, a = the source pixel's device depth
    threadgroup float4 hn[5][5];      // the source pixel's normal
    uint2 hmax = uint2(in_half.get_width(), in_half.get_height()) - 1u;
    uint2 fmax = uint2(v.resolution.xy) - 1u;
    uint li = lid.y * 8u + lid.x;
    if (li < 25u) {
        uint2 h = min(tg * 4u + uint2(li % 5u, li / 5u), hmax);
        uint2 src = min(h * 2u, fmax);
        hs[li / 5u][li % 5u] = float4(in_half.read(h).rgb, in_depth.read(src).r);
        hn[li / 5u][li % 5u] = float4(gb_normal(in_normal, src), 0.0);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (gid.x >= uint(v.resolution.x) || gid.y >= uint(v.resolution.y)) return;
    uint2 b = lid / 2u;
    if ((gid.x & 1u) == 0u && (gid.y & 1u) == 0u) { out.write(float4(hs[b.y][b.x].rgb, 1.0), gid); return; }
    float d = in_depth.read(gid).r;
    if (d <= 0.0) { out.write(float4(0.0), gid); return; }
    float3 n = gb_normal(in_normal, gid);
    float2 f = float2(gid & 1u) * 0.5;
    float3 sum = 0.0, nearest = 0.0;
    float wsum = 0.0, best = 1e9;
    for (uint k = 0; k < 4u; k++) {
        uint2 o = uint2(k & 1u, k >> 1u);
        float wb = (o.x == 1u ? f.x : 1.0 - f.x) * (o.y == 1u ? f.y : 1.0 - f.y);
        if (wb <= 0.0) continue;
        float4 h = hs[b.y + o.y][b.x + o.x];
        if (h.a <= 0.0) continue;
        // reverse-Z infinite: view depth ∝ 1 / d, so the relative depth difference is |d − ds| / ds
        float rel = abs(d - h.a) / h.a;
        float ns = max(dot(hn[b.y + o.y][b.x + o.x].xyz, n), 0.0);
        float w = wb * exp2(-rel * 100.0) * ns * ns * ns * ns;
        sum += h.rgb * w;
        wsum += w;
        if (rel < best) { best = rel; nearest = h.rgb; }
    }
    out.write(float4(wsum > 1e-4 ? sum / wsum : nearest, 1.0), gid);
}

// ---------------------------------------------------------------- lighting


// The lighting pass. DBG: the ENGINE_DEBUG_VIEW / ENGINE_DEBUG_MASK bit 29 variant (`v3_light_debug`),
// which also writes the full radiance to out_rad; the normal kernel carries none of the debug
// accumulators (fewer registers: more threads in flight).
#define V3_LIGHT_ARGS \
    constant View& v [[buffer(0)]], \
    constant CsmV3& csm [[buffer(1)]], \
    texture2d<float> in_depth [[texture(0)]], \
    texture2d<float> in_normal [[texture(1)]], \
    texture2d<float> in_s0 [[texture(2)]], \
    texture2d<uint> in_s1 [[texture(3)]], \
    depth2d<float> csm0 [[texture(4)]], \
    depth2d<float> csm1 [[texture(5)]], \
    depth2d<float> csm2 [[texture(6)]], \
    depth2d<float> csm3 [[texture(7)]], \
    texture2d<float, access::write> out_hdr [[texture(8)]], \
    device const half4* probe_sh [[buffer(2)]], \
    device const float4* probe_off [[buffer(3)]], \
    constant ProbeU& pu [[buffer(4)]], \
    texture2d<float> probe_vis [[texture(9)]], \
    device const LightV3* lights [[buffer(5)]], \
    device const uint2* light_cells [[buffer(6)]], \
    device const uint* light_idx [[buffer(7)]], \
    constant LightGridU& lg [[buffer(10)]], \
    device const ShadowFaceV3* shadow_faces [[buffer(8)]], \
    depth2d<float> shadow_atlas [[texture(10)]], \
    device const ReflProbeV3* refl_probes [[buffer(9)]], \
    constant uint4& refl_info [[buffer(11)]], \
    texturecube_array<float> refl_cubes [[texture(11)]], \
    texture2d<float> in_ssr [[texture(12)]], \
    texture2d<float, access::write> out_rad [[texture(13)]], \
    texture2d<float> dfg_lut [[texture(14)]], \
    texture2d<float> in_gtao [[texture(15)]], \
    texture2d<float> in_emit [[texture(17)]], \
    constant FogU& fog [[buffer(12)]], \
    uint2 gid [[thread_position_in_grid]]

template <bool DBG>
kernel void v3_light_t(V3_LIGHT_ARGS) {
    if (gid.x >= uint(v.resolution.x) || gid.y >= uint(v.resolution.y)) return;
    float2 px = float2(gid) + 0.5 + v.jitter.xy;
    float d = in_depth.read(gid).r;
    float3 rd = pixel_ray(v, px);
    // debug outputs replace out_hdr; the full radiance then goes to out_rad (next frame's SSR source)
    if (d <= 0.0) {
        float3 sky = sky_radiance(v, rd);
        if (DBG) {
            out_hdr.write(float4(v.flags.z == 13u ? float3(1.0) : v.flags.z != 0u ? float3(0.0) : sky, 1.0), gid);
            out_rad.write(float4(sky, 1.0), gid);
        } else {
            out_hdr.write(float4(sky, 1.0), gid);
        }
        return;
    }
    float2 ndc = float2(px.x * v.resolution.z * 2.0 - 1.0, 1.0 - px.y * v.resolution.w * 2.0);
    float4 ph = v.inv_view_proj * float4(ndc, d, 1.0);
    float3 p = ph.xyz / ph.w;
    float4 s0 = in_s0.read(gid);
    GbSurface1 s1 = gb_s1(in_s1, gid);
    float3 n = gb_normal(in_normal, gid);
    float ao = s1.ao;
    bool cards = s1.cards;
    float3 albedo = s0.rgb * s0.rgb;
    float rough = s0.a, metal = s1.metal;
    float3 V = -rd;
    float ndv = max(dot(n, V), 1e-4);
    float3 diff_albedo = albedo * (1.0 - metal);
    float3 f0 = mix(float3(0.04), albedo, metal);
    float a = rough * rough;
    // directional albedo (hi_bake::brdf): Schlick scale/bias, exact dielectric, white; the
    // multiscatter factor 1 + F_avg (1/E − 1) applies to all specular
    constexpr sampler dfg_s(filter::linear, address::clamp_to_edge);
    float4 dfg = dfg_lut.sample(dfg_s, float2(ndv, rough), level(0));
    float3 ms = 1.0 + mix(float3(0.0918), f0 + (1.0 - f0) / 21.0, metal) * (1.0 / max(dfg.w, 1e-3) - 1.0);
    float3 spec_alb = (f0 * dfg.x + dfg.y + (1.0 - metal) * (dfg.z - (0.04 * dfg.x + dfg.y))) * ms;

    // sun: diffuse albedo × E (engine units) + GGX specular (× π for the same units)
    float3 L = v.sun_dir.xyz;
    float ndl = dot(n, L);
    float3 sun = 0.0;
    // light components for ENGINE_DEBUG_VIEW (scripts/refpasses.sh): diffuse light (no albedo), specular
    float3 dbg_dl = 0.0, dbg_sp = 0.0;
    if (ndl > 0.0 && (v.flags.x & 4u) == 0u) {
        // shadow × the fog's transmittance towards the sun
        float sh = sun_shadow(csm, csm0, csm1, csm2, csm3, p, n) * fog_transmittance(fog, p, L);
        float3 H = normalize(L + V);
        float ndh = saturate(dot(n, H)), vdh = saturate(dot(V, H));
        float3 F = fresnel(f0, metal, vdh);
        float3 spec = M_PI_F * ggx_d(ndh, max(a, 0.002)) * smith_vis(ndv, ndl, max(a, 0.002)) * F * ms;
        sun = v.sun_color.rgb * ndl * sh * (diff_albedo * (1.0 - F) + spec);
        if (DBG) {
            dbg_dl += v.sun_color.rgb * ndl * sh * (1.0 - F);
            dbg_sp += v.sun_color.rgb * ndl * sh * spec;
        }
    }
    // lights (glTF punctual + generated from bright emissive geometry), unshadowed for now:
    // albedo × I × N·L × lobe × window / d² (as hi_bake::Light::eval) + GGX specular
    float3 lit = 0.0;
    if (lg.dims.w > 0u) {
        float3 pz = p - v.origin.xyz;
        int3 c = int3(floor((pz - lg.origin.xyz) / lg.origin.w));
        if (all(c >= 0) && all(c < int3(lg.dims.xyz))) {
            uint2 cell = light_cells[c.x + int(lg.dims.x) * (c.y + int(lg.dims.y) * c.z)];
            for (uint k = 0; k < cell.y; k++) {
                LightV3 li = lights[light_idx[cell.x + k]];
                float3 to = li.pos_range.xyz - pz;
                float d2 = dot(to, to);
                float r2 = li.pos_range.w * li.pos_range.w;
                if (d2 >= r2) continue;
                float d = max(sqrt(d2), 1e-4);
                float3 Ll = to / d;
                float nl = dot(n, Ll);
                if (nl <= 0.0) continue;
                uint kind = uint(li.color_kind.w);
                float lobe = 1.0;
                if (kind == 1u) {
                    float cs = dot(li.dir_cos.xyz, -Ll);
                    float sm = li.params.x;
                    lobe = cs <= li.dir_cos.w ? 0.0 : (sm > 0.0 && cs - li.dir_cos.w < sm ? smoothstep(0.0, 1.0, (cs - li.dir_cos.w) / sm) : 1.0);
                } else if (kind == 2u) {
                    lobe = max(dot(li.dir_cos.xyz, -Ll), 0.0);
                }
                if (lobe <= 0.0) continue;
                if (li.params.z >= 0.0) {
                    lobe *= light_shadow(shadow_faces, shadow_atlas, uint(li.params.z), kind == 0u, -to, n);
                    if (lobe <= 0.0) continue;
                }
                float w = max(1.0 - (d2 / r2) * (d2 / r2), 0.0);
                if (fog.albedo.w > 0.0) lobe *= exp(-fog_optical_depth(fog, p, Ll, d));
                float3 e = li.color_kind.rgb * (nl * lobe * w * w / max(d2 + li.params.y, 1e-4));
                float3 H = normalize(Ll + V);
                float ndh = saturate(dot(n, H)), vdh = saturate(dot(V, H));
                float3 F = fresnel(f0, metal, vdh);
                float3 spec = M_PI_F * ggx_d(ndh, max(a, 0.002)) * smith_vis(ndv, nl, max(a, 0.002)) * F * ms;
                lit += e * (diff_albedo * (1.0 - F) + spec);
                if (DBG) {
                    dbg_dl += e * (1.0 - F);
                    dbg_sp += e * spec;
                }
            }
        }
    }

    // indirect diffuse: baked probes (sky occlusion + bounce + emission), else the open sky
    float3 sky_n = sky_irradiance(v, n);
    // specular lookups use the GGX lobe's dominant direction (Frostbite): bent from R toward n as
    // roughness grows, so rough grazing reflections don't average in directions below the surface
    float3 R = reflect(rd, n);
    if ((v.flags.x & (1u << 31)) == 0u) R = normalize(mix(n, R, (1.0 - a) * (sqrt(1.0 - a) + a)));
    float3 sky_r = sky_irradiance(v, R);
    bool in_vol = false;
    float3 irr_r;
    float3 irr = probe_irradiance(v, pu, probe_sh, probe_off, probe_vis, p, n, V, R, cards, irr_r, in_vol);
    if (!in_vol) { irr = sky_n; irr_r = sky_r; }
    // emitters' near field (v3_emitters): direct light, no ambient occlusion; its irradiance at n
    // also stands in for its share of the rough-specular field around R (the probes no longer
    // hold it)
    float3 emit_e = (v.flags.w & 4u) != 0u ? in_emit.read(gid).rgb : float3(0.0);
    irr_r += emit_e;
    // ambient occlusion (gtao.metal) below the probe spacing, with interreflection (Jimenez 2016)
    float gv = (v.flags.w & 2u) != 0u ? in_gtao.read(gid).r : 1.0;
    float3 gmb = gtao_multibounce(gv, diff_albedo);
    float3 amb = diff_albedo * (irr * ao * gmb + emit_e);
    // specular environment: the probe field evaluated around R
    // (cosine-filtered: right for rough surfaces, and it contains the emitters and the scene),
    // plus the sky's sharper detail for smooth surfaces, occluded by the probes' sky visibility
    float spec_occ = saturate(dot(irr, float3(0.2126, 0.7152, 0.0722)) / max(dot(sky_n, float3(0.2126, 0.7152, 0.0722)), 1e-4));
    float3 env = irr_r + max(sky_radiance(v, R) - sky_r, 0.0) * spec_occ * (1.0 - saturate(rough * 1.5));
    if (refl_info.x > 0u && (v.flags.x & (1u << 30)) == 0u) {
        float fade;
        float3 rp = reflection_probes(refl_probes, refl_info.x, refl_info.y, refl_cubes, p - v.origin.xyz, R, rough, fade);
        env = mix(env, rp, fade * (1.0 - smoothstep(0.55, 0.85, rough)));
    }
    // the probes don't see nearby occluders: specular occlusion from GTAO (Lagarde 2014)
    env *= saturate(pow(ndv + gv, exp2(-16.0 * a - 1.0)) - 1.0 + gv);
    // screen-space reflections (ssr.metal: lobe-averaged radiance, a = screen coverage)
    float4 ssr = (v.flags.w & 1u) != 0u ? in_ssr.read(gid) : float4(0.0);
    env = mix(env, ssr.rgb, ssr.a);
    float3 spec_amb = env * spec_alb * ao;
    // (the fog between the camera and the surface: vfog_apply, after this pass)
    float3 full = sun + lit + amb + spec_amb + s1.emissive;
    if (!DBG) {
        out_hdr.write(float4(full, 1.0), gid);
        return;
    }
    out_rad.write(float4(full, 1.0), gid);
    // debug (ENGINE_DEBUG_MASK bit 29): indirect diffuse light only
    if ((v.flags.x & (1u << 29)) != 0u) { out_hdr.write(float4(irr, 1.0), gid); return; }
    {
        dbg_dl += irr * ao * gmb + emit_e;
        dbg_sp += spec_amb;
        float3 o = v.flags.z == 1u ? dbg_dl : v.flags.z == 2u ? diff_albedo * dbg_dl : v.flags.z == 3u ? dbg_sp : v.flags.z == 4u ? s1.emissive
                 : v.flags.z == 6u ? spec_alb * ao : v.flags.z == 7u ? dbg_sp / max(spec_alb * ao, 1e-4)
                 : (v.flags.z == 8u || v.flags.z == 10u) ? ssr.rgb * ssr.a : v.flags.z == 9u ? float3(ssr.a)
                 : v.flags.z == 11u ? float3(gv) : v.flags.z == 12u ? float3(0.0) : v.flags.z == 13u ? float3(1.0)
                 : v.flags.z == 14u ? emit_e : diff_albedo;
        out_hdr.write(float4(o, 1.0), gid);
    }
}
template [[host_name("v3_light")]] kernel void v3_light_t<false>(V3_LIGHT_ARGS);
template [[host_name("v3_light_debug")]] kernel void v3_light_t<true>(V3_LIGHT_ARGS);
