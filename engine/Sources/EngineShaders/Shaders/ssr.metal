// Screen-space reflections for the mesh-only path (Homo Infinitus Homo Infinitus docs/RENDERER_V3.md, milestone C step 4).
//
//   (pyramid)                     depth_pyramid in v3.metal: closest depth (reverse Z: max),
//                                 level 0 = the device depth, padded to whole 128-px tiles
//   ssr_trace                     one GGX VNDF ray per 2×2 quad (from a pixel that rotates each
//                                 frame), hierarchical (Hi-Z) screen march (FidelityFX SSSR
//                                 traversal); a hit takes the previous frame's radiance at the hit
//                                 surface (reprojected by its motion). Half-resolution output.
//   ssr_resolve                   full resolution: ratio estimator over nearby quads' rays
//                                 (ssr_gather in ssr.h; Stachowiak 2015) → the lobe-averaged
//                                 reflected radiance and the fraction of the lobe the screen
//                                 answered. (Fused into v3_light it cost twice as much: register
//                                 pressure.)
//   ssr_temporal                  history reprojected by the surface motion (clipped to the
//                                 current neighbourhood in motion), blended by sample count;
//                                 v3_light blends the result over the probes
//
// Rays and their random numbers change every frame; ssr_temporal (and then MetalFX) average them.
#include <metal_stdlib>
#include "../ShaderHeaders/v3.h"
#include "../ShaderHeaders/ssr.h"
using namespace metal;

constant int SSR_MAX_MIP = 7;

// Orthonormal basis around n (Duff et al. 2017).
static inline void onb(float3 n, thread float3& t, thread float3& b) {
    float s = n.z >= 0.0 ? 1.0 : -1.0;
    float a = -1.0 / (s + n.z);
    float c = n.x * n.y * a;
    t = float3(1.0 + s * n.x * n.x * a, s * c, -s * n.x);
    b = float3(c, s + n.y * n.y * a, -n.y);
}

// GGX visible normal in tangent space (Dupuy & Benyoub 2023, spherical caps).
static inline float3 sample_vndf(float3 vt, float a, float2 u) {
    float3 vh = normalize(float3(a * vt.xy, vt.z));
    float phi = 2.0 * M_PI_F * u.x;
    float z = fma(1.0 - u.y, 1.0 + vh.z, -vh.z);
    float st = sqrt(saturate(1.0 - z * z));
    float3 h = float3(st * cos(phi), st * sin(phi), z) + vh;
    return normalize(float3(a * h.xy, h.z));
}

// Solid-angle pdf of the reflected direction: G1(V) D(H) / (4 N·V).
static inline float vndf_pdf(float ndh, float ndv, float a) {
    float a2 = a * a;
    return ggx_d(ndh, a) / (2.0 * (ndv + sqrt(a2 + (1.0 - a2) * ndv * ndv)));
}

// Surface point (camera-relative) at a texel-space position (pixels, jitter removed) and device depth.
static inline float3 unproject(constant View& v, float2 ts, float d) {
    float2 px = ts + v.jitter.xy;
    float4 h = v.inv_view_proj * float4(px.x * v.resolution.z * 2.0 - 1.0, 1.0 - px.y * v.resolution.w * 2.0, d, 1.0);
    return h.xyz / h.w;
}

static inline float3 project_ts(constant View& v, float3 p) {
    float4 c = v.view_proj * float4(p, 1.0);
    float2 uv = clip_uv(c);
    return float3(uv * v.resolution.xy - v.jitter.xy, c.z / c.w);
}

// Hierarchical march of the screen-space segment o + d·t (texel space, z = device depth) against
// the closest-depth pyramid; stops at the first texel the ray passes behind. Off-screen or past
// infinity → miss.
static inline int hiz_trace(texture2d<float> hiz, float3 o, float3 d, float2 res, uint max_steps, thread float3& hit, thread float& hit_depth) {
    float3 inv = select(1.0 / d, float3(FLT_MAX), d == 0.0);
    float2 fo = select(float2(1.0), float2(0.0), d.xy < 0.0);
    float2 eo = select(float2(0.005), float2(-0.005), d.xy < 0.0);
    // leave the origin's own texel first
    float2 t2 = (floor(o.xy) + fo + eo - o.xy) * inv.xy;
    float t = min(t2.x, t2.y);
    float3 pos = o + d * t;
    int mip = 0;
    uint i = 0;
    while (i < max_steps && mip >= 0) {
        if (any(pos.xy < 0.0) || any(pos.xy >= res) || pos.z <= 0.0) return 1;
        float cell = float(1u << uint(mip));
        float2 cp = floor(pos.xy * as_type<float>(uint(127 - mip) << 23));   // ÷ 2^mip, exact
        float sz = hiz.read(uint2(cp), uint(mip)).r;
        float3 tt = (float3((cp + fo) * cell + eo, sz) - o) * inv;
        tt.z = d.z < 0.0 ? tt.z : FLT_MAX;
        float tm = min3(tt.x, tt.y, tt.z);
        bool above = sz < pos.z;
        bool skip = above && as_type<uint>(tm) != as_type<uint>(tt.z);
        if (above) t = tm;
        pos = o + d * t;
        mip = skip ? min(mip + 1, SSR_MAX_MIP) : mip - 1;
        hit_depth = sz;      // on a hit (mip 0 → −1): the depth of the texel at floor(pos)
        i++;
    }
    hit = pos;
    return mip < 0 ? 0 : 2;
}

kernel void ssr_trace(constant View& v [[buffer(0)]],
                      constant SsrU& s [[buffer(1)]],
                      texture2d<float> in_depth [[texture(0)]],
                      texture2d<float> in_normal [[texture(1)]],
                      texture2d<float> in_s0 [[texture(2)]],
                      texture2d<float> hiz [[texture(3)]],
                      texture2d<float> prev_rad [[texture(4)]],
                      texture2d<float> in_motion [[texture(5)]],
                      texture2d<float, access::write> out_ray [[texture(6)]],
                      texture2d<float, access::write> out_rad [[texture(7)]],
                      uint2 gid [[thread_position_in_grid]]) {
    float2 res = v.resolution.xy;
    if (gid.x >= out_ray.get_width() || gid.y >= out_ray.get_height()) return;
    // the quad's tracing pixel cycles through its four pixels
    constexpr uint2 quad[4] = { uint2(0, 0), uint2(1, 1), uint2(1, 0), uint2(0, 1) };
    uint2 src = min(gid * 2u + quad[v.flags.y & 3u], uint2(res) - 1u);
    float d = in_depth.read(src).r;
    float rough = in_s0.read(src).a;
    if (d <= 0.0 || rough > SSR_MAX_ROUGH || (v.flags.w & 1u) == 0u) {
        out_ray.write(float4(0.0), gid);
        out_rad.write(float4(0.0), gid);
        return;
    }
    float2 ts = float2(src) + 0.5;
    float3 p = unproject(v, ts, d);
    float3 V = -normalize(p);
    float3 n = gb_normal(in_normal, src);
    float a = max(rough * rough, SSR_MIN_ALPHA);
    float ndv = max(dot(n, V), 1e-4);
    float3 T, B;
    onb(n, T, B);
    float3 vt = float3(dot(V, T), dot(V, B), ndv);
    float f = float(v.flags.y % 1024u);
    float2 u = fract(float2(ign(float2(src)), ign(float2(src.yx) + 37.0)) + f * float2(0.7548776662, 0.5698402910));
    float3 ht = sample_vndf(vt, a, u);
    float3 H = T * ht.x + B * ht.y + n * ht.z;
    float3 L = reflect(-V, H);
    float pdf = vndf_pdf(ht.z, ndv, a);
    if (dot(n, L) <= 0.0 || !(pdf > 0.0)) {
        out_ray.write(float4(0.0), gid);
        out_rad.write(float4(0.0), gid);
        return;
    }

    // screen-space segment: from the surface (nudged off it) to far along L, kept in front of the camera
    float4 c0 = v.view_proj * float4(p, 1.0);
    float3 po = p + n * (0.002 * c0.w);
    float dw = (v.view_proj * float4(L, 0.0)).w;
    float tl = dw < 0.0 ? min(1e4, (c0.w - 0.1) / -dw) : 1e4;
    float3 o = project_ts(v, po), e = project_ts(v, po + L * tl);
    float3 hp;
    float hit_depth = 0.0;
    int code = tl > 0.0 ? hiz_trace(hiz, o, e - o, res, s.info.x, hp, hit_depth) : 3;
    bool ok = code == 0;
    float conf = 0.0;
    float3 rad = 0.0, xs = 0.0;
    // diagnostics (ENGINE_DEBUG_VIEW=10, shown through view 8): why rays miss
    float3 why = code == 1 ? float3(0, 1, 0) : code == 2 ? float3(1, 0, 0) : code == 3 ? float3(1, 0.5, 0) : float3(1);
    if (ok) {
        uint2 hq = uint2(min(hp.xy, res - 1.0));
        float sd = hit_depth;    // = in_depth at hq: the walk's last read (hiz level 0 = the depth)
        float3 hn = gb_normal(in_normal, hq);
        why = sd <= 0.0 ? float3(0, 1, 1) : !any(abs(hp.xy - ts) >= 2.0) ? float3(1, 1, 0) : dot(hn, L) >= 0.1 ? float3(1, 0, 1) : float3(1);
        if (sd > 0.0 && any(abs(hp.xy - ts) >= 2.0) && dot(hn, L) < 0.1) {
            xs = unproject(v, hp.xy, sd);
            float3 xr = unproject(v, hp.xy, hp.z);
            float thick = s.prev_jitter.z + s.prev_jitter.w * (v.view_proj * float4(xs, 1.0)).w;
            float c = 1.0 - smoothstep(0.0, thick, distance(xs, xr));
            float2 uvh = hp.xy * v.resolution.zw;
            float2 fov = 0.05 * float2(res.y / res.x, 1.0);
            float2 bd = smoothstep(0.0, fov, uvh) * (1.0 - smoothstep(1.0 - fov, 1.0, uvh));
            // previous frame's radiance at the hit surface (its motion: prev − cur, unjittered uv)
            float2 prev_uv = (hp.xy + v.jitter.xy) * v.resolution.zw + in_motion.read(hq).xy;
            float2 suv = prev_uv - s.prev_jitter.xy * v.resolution.zw;
            if (all(prev_uv > 0.0) && all(prev_uv < 1.0)) {
                constexpr sampler ls(filter::linear, address::clamp_to_edge);
                rad = prev_rad.sample(ls, suv, level(0)).rgb;
                conf = all(isfinite(rad)) ? c * c * bd.x * bd.y : 0.0;
                rad = conf > 0.0 ? min(rad, float3(6e4)) : float3(0.0);
                if (c < 0.5) why = float3(0, 0, 1);
            } else why = float3(0.5, 0.25, 0);
        }
    }
    if (v.flags.z == 10u) { conf = 1.0; rad = why; xs = p + L; }
    // hit: the surface point; miss: the direction (w < 0)
    out_ray.write(conf > 0.0 ? float4(xs, pdf) : float4(L, -pdf), gid);
    out_rad.write(float4(rad, conf), gid);
}

kernel void ssr_resolve(constant View& v [[buffer(0)]],
                        texture2d<float> in_depth [[texture(0)]],
                        texture2d<float> in_normal [[texture(1)]],
                        texture2d<float> in_s0 [[texture(2)]],
                        texture2d<float> in_ray [[texture(3)]],
                        texture2d<float> in_rad [[texture(4)]],
                        texture2d<float, access::write> out [[texture(5)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(v.resolution.x) || gid.y >= uint(v.resolution.y)) return;
    float d = in_depth.read(gid).r;
    if (d <= 0.0) {
        out.write(float4(0.0), gid);
        return;
    }
    float3 p = unproject(v, float2(gid) + 0.5, d);
    float3 n = gb_normal(in_normal, gid);
    out.write(ssr_gather(v, in_ray, in_rad, gid, p, n, -normalize(p), in_s0.read(gid).a), gid);
}

// Temporal accumulation of the resolved reflections: the history (reprojected by the surface's
// motion) is clipped to the current 3×3 neighbourhood's mean ± γσ (in motion), then blended with the current
// estimate by 1/(n + 1) for n accumulated frames, floored at SSR_TEMPORAL_ALPHA (still) to
// SSR_TEMPORAL_ALPHA_MOVING. Rays change every frame, so a still view converges to the lobe average.
// An 8×8 group (dispatch_2d) loads its 10×10 neighbourhood of the RGBA16F input once.
kernel void ssr_temporal(constant View& v [[buffer(0)]],
                         constant SsrU& s [[buffer(1)]],
                         texture2d<float> in_cur [[texture(0)]],
                         texture2d<float> in_hist [[texture(1)]],
                         texture2d<float> in_motion [[texture(2)]],
                         texture2d<float, access::write> out [[texture(3)]],
                         texture2d<float> in_count [[texture(4)]],
                         texture2d<float, access::write> out_count [[texture(5)]],
                         uint2 gid [[thread_position_in_grid]],
                         uint2 lid [[thread_position_in_threadgroup]],
                         uint2 tg [[threadgroup_position_in_grid]]) {
    threadgroup half4 tile[10][10];     // exact: the input is RGBA16F
    int2 lim = int2(v.resolution.xy) - 1;
    int2 origin = int2(tg) * 8 - 1;
    for (uint k = lid.y * 8u + lid.x; k < 100u; k += 64u)
        tile[k / 10u][k % 10u] = half4(in_cur.read(uint2(clamp(origin + int2(k % 10u, k / 10u), int2(0), lim))));
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (gid.x >= uint(v.resolution.x) || gid.y >= uint(v.resolution.y)) return;
    float4 cur = float4(tile[lid.y + 1u][lid.x + 1u]);
    float4 m1 = 0.0, m2 = 0.0;
    for (int y = 0; y <= 2; y++)
        for (int x = 0; x <= 2; x++) {
            float4 c = float4(tile[lid.y + uint(y)][lid.x + uint(x)]);
            m1 += c;
            m2 += c * c;
        }
    m1 /= 9.0;
    float4 sd = sqrt(max(m2 / 9.0 - m1 * m1, 0.0));
    float2 mo = in_motion.read(gid).xy;
    float2 prev_uv = (float2(gid) + 0.5 + v.jitter.xy) * v.resolution.zw + mo;
    // clip only in motion: a still view has nothing to disocclude, and clipping to a noisy
    // neighbourhood discards the rare bright samples' share (darkens, even at γ = 16)
    float moving = saturate(length(mo * v.resolution.xy) * 2.0);
    float gamma = moving > 0.0 ? SSR_TEMPORAL_GAMMA / moving : 1e9;
    float4 res = cur;
    float n = 0.0;
    if ((s.info.y & 1u) != 0u && all(prev_uv > 0.0) && all(prev_uv < 1.0)) {
        constexpr sampler ls(filter::linear, address::clamp_to_edge);
        float2 huv = prev_uv - s.prev_jitter.xy * v.resolution.zw;
        float4 h = clamp(in_hist.sample(ls, huv, level(0)), m1 - gamma * sd, m1 + gamma * sd);
        float hn = in_count.sample(ls, huv, level(0)).r;
        if (all(isfinite(h)) && isfinite(hn)) {
            n = min(hn, 1.0 / mix(SSR_TEMPORAL_ALPHA, SSR_TEMPORAL_ALPHA_MOVING, moving));
            res = mix(h, cur, 1.0 / (n + 1.0));
        }
    }
    out.write(res, gid);
    out_count.write(float4(n + 1.0), gid);
}
