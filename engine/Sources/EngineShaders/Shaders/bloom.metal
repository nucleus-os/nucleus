// Bloom: 6-level downsample (13-tap, Karis-weighted on the first level) / upsample (tent) chain.
#include "../ShaderHeaders/common.h"

kernel void bloom_down(constant BloomParams& bp [[buffer(0)]],
                       texture2d<float> src [[texture(0)]],
                       sampler lin [[sampler(0)]],
                       texture2d<float, access::write> dst [[texture(1)]],
                       uint2 gid [[thread_position_in_grid]]) {
    uint2 size = uint2(dst.get_width(), dst.get_height());
    if (gid.x >= size.x || gid.y >= size.y) return;
    float2 ts = 1.0 / float2(src.get_width(), src.get_height());
    float2 uv = (float2(gid) + 0.5) / float2(size);
    float3 a = src.sample(lin, uv + ts * float2(-2, -2)).rgb, b = src.sample(lin, uv + ts * float2(0, -2)).rgb, c = src.sample(lin, uv + ts * float2(2, -2)).rgb;
    float3 d = src.sample(lin, uv + ts * float2(-2, 0)).rgb, e = src.sample(lin, uv).rgb, f = src.sample(lin, uv + ts * float2(2, 0)).rgb;
    float3 g = src.sample(lin, uv + ts * float2(-2, 2)).rgb, h = src.sample(lin, uv + ts * float2(0, 2)).rgb, i = src.sample(lin, uv + ts * float2(2, 2)).rgb;
    float3 j = src.sample(lin, uv + ts * float2(-1, -1)).rgb, k = src.sample(lin, uv + ts * float2(1, -1)).rgb;
    float3 l = src.sample(lin, uv + ts * float2(-1, 1)).rgb, m = src.sample(lin, uv + ts * float2(1, 1)).rgb;
    float3 r;
    if (bp.p.y > 0.5) {
        // Karis average per group kills fireflies.
        float3 g0 = (j + k + l + m) * 0.25, g1 = (a + b + d + e) * 0.25, g2 = (b + c + e + f) * 0.25, g3 = (d + e + g + h) * 0.25, g4 = (e + f + h + i) * 0.25;
        float w0 = 1.0 / (1.0 + luminance(g0)), w1 = 1.0 / (1.0 + luminance(g1)), w2 = 1.0 / (1.0 + luminance(g2)), w3 = 1.0 / (1.0 + luminance(g3)), w4 = 1.0 / (1.0 + luminance(g4));
        r = (g0 * w0 * 0.5 + (g1 * w1 + g2 * w2 + g3 * w3 + g4 * w4) * 0.125) / (w0 * 0.5 + (w1 + w2 + w3 + w4) * 0.125);
        float lum = luminance(r);
        r *= max(lum - bp.p.x, 0.0) / max(lum, 1e-4);
    } else {
        r = e * 0.125 + (a + c + g + i) * 0.03125 + (b + d + f + h) * 0.0625 + (j + k + l + m) * 0.125;
    }
    dst.write(float4(r, 1.0), gid);
}

// dst = dst + tent(src) * weight  (dst is the next-larger level, read_write).
kernel void bloom_up(constant BloomParams& bp [[buffer(0)]],
                     texture2d<float> src [[texture(0)]],
                     sampler lin [[sampler(0)]],
                     texture2d<float, access::read_write> dst [[texture(1)]],
                     uint2 gid [[thread_position_in_grid]]) {
    uint2 size = uint2(dst.get_width(), dst.get_height());
    if (gid.x >= size.x || gid.y >= size.y) return;
    float2 ts = 1.0 / float2(src.get_width(), src.get_height());
    float2 uv = (float2(gid) + 0.5) / float2(size);
    float3 s = src.sample(lin, uv).rgb * 4.0;
    s += (src.sample(lin, uv + ts * float2(-1, 0)).rgb + src.sample(lin, uv + ts * float2(1, 0)).rgb + src.sample(lin, uv + ts * float2(0, -1)).rgb + src.sample(lin, uv + ts * float2(0, 1)).rgb) * 2.0;
    s += src.sample(lin, uv + ts * float2(-1, -1)).rgb + src.sample(lin, uv + ts * float2(1, -1)).rgb + src.sample(lin, uv + ts * float2(-1, 1)).rgb + src.sample(lin, uv + ts * float2(1, 1)).rgb;
    s /= 16.0;
    float4 d = dst.read(gid);
    dst.write(float4(d.rgb + s * bp.p.z, 1.0), gid);
}

// Glare streaks: dense exponential-falloff blur along x of a (already blurred) bloom level,
// keeping only bright cores → smooth horizontal flares through lanterns and glyphs.
// Every second texel of the row, ±48 taps, weights exp(−0.16 |k|) / Σ. The source and the output
// have the same size (a quarter of the output), so the taps are texel centres: a 64×1 group
// bright-passes its 256-texel span of the row once into threadgroup memory.
constant float GLARE_W[49] = {
    1, 0.852143789, 0.726149037, 0.618783392, 0.527292424, 0.449328964, 0.382892886, 0.326279795,
    0.2780373, 0.236927759, 0.201896518, 0.172044864, 0.146606962, 0.124930212, 0.106458504,
    0.0907179533, 0.0773047404, 0.0658747544, 0.0561347628, 0.0478348895, 0.040762204, 0.0347352589,
    0.0295994352, 0.0252229748, 0.0214936013, 0.0183156389, 0.0156075579, 0.0132998835,
    0.0113334132, 0.00965769763, 0.00822974705, 0.00701292783, 0.0059760229, 0.00509243079,
    0.00433948327, 0.00369786372, 0.0031511116, 0.00268520018, 0.00228817665, 0.00194985552,
    0.00166155727, 0.00141588571, 0.00120653821, 0.00102814405, 0.000876126562, 0.000746585808,
    0.00063619846, 0.000542132566, 0.000461974899
};
constant float GLARE_INV_WSUM = 0.0798637188;

kernel void glare_streak(texture2d<float> src [[texture(0)]],
                         texture2d<float, access::write> dst [[texture(1)]],
                         sampler lin [[sampler(0)]],
                         uint2 gid [[thread_position_in_grid]],
                         uint lid [[thread_index_in_threadgroup]],
                         uint2 tg [[threadgroup_position_in_grid]]) {
    threadgroup float4 row[256];
    int w = int(src.get_width());
    int x0 = int(tg.x) * 64 - 96;
    uint y = min(gid.y, src.get_height() - 1u);
    for (uint k = lid; k < 256u; k += 64u) {
        float3 c = src.read(uint2(clamp(x0 + int(k), 0, w - 1), y)).rgb;
        float l = dot(c, float3(0.2126, 0.7152, 0.0722));
        row[k] = float4(c * saturate(l - 1.2) / max(l, 1e-3), 0.0);   // only genuinely bright lights
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    uint2 size = uint2(dst.get_width(), dst.get_height());
    if (gid.x >= size.x || gid.y >= size.y) return;
    float3 acc = row[lid + 96u].rgb;
    for (uint k = 1; k <= 48u; k++) acc += (row[lid + 96u - 2u * k].rgb + row[lid + 96u + 2u * k].rgb) * GLARE_W[k];
    dst.write(float4(acc * GLARE_INV_WSUM, 1.0), gid);
}

// Auto-exposure (eye adaptation around the world's tuned exposure): one threadgroup averages
// log luminance over a 32×18 grid of the scene; state = (adapted, reference, frames, _).
// The first 60 frames after a world loads define the reference (the tuned concept shot).
kernel void exposure_adapt(texture2d<float> scene [[texture(0)]],
                           sampler lin [[sampler(0)]],
                           device float4* state [[buffer(1)]],
                           uint tid [[thread_index_in_threadgroup]]) {
    threadgroup float sums[256];
    float acc = 0.0;
    for (uint k = tid; k < 576u; k += 256u) {
        float2 uv = (float2(k % 32u, k / 32u) + 0.5) / float2(32.0, 18.0);
        float3 c = scene.sample(lin, uv, level(0)).rgb;
        acc += log2(max(dot(c, float3(0.2126, 0.7152, 0.0722)), 1e-4));
    }
    sums[tid] = acc;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint s = 128u; s > 0u; s >>= 1) {
        if (tid < s) sums[tid] += sums[tid + s];
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (tid == 0u) {
        float cur = exp2(sums[0] / 576.0);
        float4 st = state[0];
        if (!(st.z > 0.0) || !all(isfinite(st))) st = float4(cur, cur, 0.0, 0.0);
        if (st.z < 60.0) { st.y = mix(st.y, cur, 1.0 / (st.z + 1.0)); st.x = st.y; }
        else st.x = mix(st.x, cur, 0.03);
        st.z += 1.0;
        state[0] = st;
    }
}
