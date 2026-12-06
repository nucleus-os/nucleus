// Final composite to the drawable: bloom, exposure, filmic tonemap, per-world grade,
// chromatic aberration, vignette, film grain.
#include "../ShaderHeaders/common.h"

struct FsOut { float4 pos [[position]]; float2 uv; };

vertex FsOut fullscreen_vs(uint vid [[vertex_id]]) {
    float2 uv = float2((vid << 1) & 2, vid & 2);
    FsOut o;
    o.pos = float4(uv * float2(2, -2) + float2(-1, 1), 0, 1);
    o.uv = uv;
    return o;
}

// ACES fitted (Hill): RRT + ODT.
inline float3 aces_fitted(float3 c) {
    const float3x3 in_m = float3x3(float3(0.59719, 0.07600, 0.02840), float3(0.35458, 0.90834, 0.13383), float3(0.04823, 0.01566, 0.83777));
    const float3x3 out_m = float3x3(float3(1.60475, -0.10208, -0.00327), float3(-0.53108, 1.10813, -0.07276), float3(-0.07367, -0.00605, 1.07602));
    c = in_m * c;
    float3 a = c * (c + 0.0245786) - 0.000090537;
    float3 b = c * (0.983729 * c + 0.4329510) + 0.238081;
    return saturate(out_m * (a / b));
}

// AgX (Troy Sobotka; polynomial fit by B. Wrensch): log2 encoding in a slightly desaturated
// working space + sigmoid; handles very bright saturated emissives without hue shifts.
// Returns display-encoded (≈ gamma 2.2) RGB.
inline float3 agx(float3 c) {
    const float3x3 inset = float3x3(float3(0.842479062253094, 0.0423282422610123, 0.0423756549057051),
                                    float3(0.0784335999999992, 0.878468636469772, 0.0784336),
                                    float3(0.0792237451477643, 0.0791661274605434, 0.879142973793104));
    const float3x3 outset = float3x3(float3(1.19687900512017, -0.0528968517574562, -0.0529716355144438),
                                     float3(-0.0980208811401368, 1.15190312990417, -0.0980434501171241),
                                     float3(-0.0990297440797205, -0.0989611768448433, 1.15107367264116));
    const float min_ev = -12.47393, max_ev = 4.026069;
    float3 x = inset * max(c, 1e-10);
    x = saturate((clamp(log2(x), min_ev, max_ev) - min_ev) / (max_ev - min_ev));
    float3 x2 = x * x, x4 = x2 * x2;
    x = 15.5 * x4 * x2 - 40.14 * x4 * x + 31.96 * x4 - 6.868 * x2 * x + 0.4298 * x2 + 0.1191 * x - 0.00232;
    // "punchy" look: power 1.35, saturation 1.4 in the encoded space
    x = pow(max(x, 0.0), 1.35);
    float l = dot(x, float3(0.2126, 0.7152, 0.0722));
    x = l + 1.4 * (x - l);
    return saturate(outset * x);
}

fragment float4 post_fs(FsOut in [[stage_in]],
                        constant FrameUniforms& u [[buffer(0)]],
                        texture2d<float> scene [[texture(0)]],
                        texture2d<float> bloom [[texture(1)]],
                        texture2d<float> glare [[texture(2)]],
                        device const float4* expo [[buffer(1)]],
                        texture3d<float> view_lut [[texture(4)]],
                        sampler lin [[sampler(0)]]) {
    float2 uv = in.uv;
    float2 d = uv - 0.5;
    float2 texel = u.output_size.zw;
    // Contrast-adaptive sharpening (AMD CAS-style) on the 3×3 cross, in a compressed space.
    float3 e = scene.sample(lin, uv).rgb;
    float3 nb = scene.sample(lin, uv + float2(0, -texel.y)).rgb, sb = scene.sample(lin, uv + float2(0, texel.y)).rgb;
    float3 wb = scene.sample(lin, uv + float2(-texel.x, 0)).rgb, eb = scene.sample(lin, uv + float2(texel.x, 0)).rgb;
    float3 te = e / (1.0 + e), tn = nb / (1.0 + nb), ts = sb / (1.0 + sb), tw = wb / (1.0 + wb), tea = eb / (1.0 + eb);
    float3 mn = min(te, min(min(tn, ts), min(tw, tea))), mx = max(te, max(max(tn, ts), max(tw, tea)));
    float3 amp = sqrt(saturate(min(mn, 1.0 - mx) / max(mx, 1e-4)));
    float3 wgt = -amp * 0.16;  // sharpness: must stay < 0.25 (denominator 1+4w); 0.20 tripled flicker
    float3 sharp_t = saturate((te + (tn + ts + tw + tea) * wgt) / (1.0 + 4.0 * wgt));
    float3 c = sharp_t / max(1.0 - sharp_t, 1e-4);
    // Subtle chromatic aberration towards the corners only.
    float ca = u.post_params.y * dot(d, d) * dot(d, d) * 4.0;
    if (ca >= 1e-5) {
        c.r = scene.sample(lin, uv - d * ca).r;
        c.b = scene.sample(lin, uv + d * ca).b;
    }
    c += bloom.sample(lin, uv).rgb * u.ground.w;
    c += glare.sample(lin, uv).rgb * float3(0.8, 0.9, 1.15) * u.ground.w * 2.5;   // horizontal flares
    c *= u.sky_horizon.w;   // exposure
    // eye adaptation around the tuned exposure (sqrt response, ±40 %)
    float4 es = expo[0];
    // (ENGINE_DEBUG_MASK bit 27: off, for reference comparisons)
    if (es.z > 60.0 && es.x > 0.0 && (uint(u.world_params.y) & (1u << 27)) == 0u) c *= clamp(sqrt(es.y / es.x), 0.7, 1.4);

    // ENGINE_DEBUG_MASK bit 28: "Standard" view for reference comparisons (Blender's Standard view
    // transform: scene-linear × 1.25 straight to the sRGB drawable, no tonemap, grade or dither)
    if ((uint(u.world_params.y) & (1u << 28)) != 0u) return float4(saturate(c * 1.25), 1.0);
    // world_params.w: 2 = Blender's view transform baked into a 3D LUT (exact AgX Punchy:
    // tools/blender/bake_view_lut.py; log2-shaped input, display-encoded output), 1 = ACES,
    // 0 = the AgX approximation the voxel worlds were tuned with
    bool baked = u.world_params.w > 1.5;
    if (baked) {
        // shaper of assets/luts/agx_punchy_srgb.cube (`# hi_shaper log2 -12.47393 12.5260688`)
        float3 s = saturate((log2(max(c * 1.25, 1e-10)) + 12.47393) / (12.5260688 + 12.47393));
        float n = float(view_lut.get_width());
        c = view_lut.sample(lin, s * ((n - 1.0) / n) + 0.5 / n).rgb;
    } else if (u.world_params.w > 0.5) {
        c = pow(aces_fitted(c), 1.0 / 2.2);
    } else {
        c = agx(c * 1.25);
    }
    // (grade in display/gamma space)

    // Grade: lift / gamma / gain, contrast, saturation.
    c = c * u.grade_gain.rgb + u.grade_lift.rgb * (1.0 - c);
    if (any(u.grade_gamma.rgb != 1.0)) c = pow(max(c, 0.0), 1.0 / u.grade_gamma.rgb);
    else c = max(c, 0.0);
    c = saturate((c - 0.5) * u.grade_gamma.w + 0.5);
    float l = luminance(c);
    c = max(mix(float3(l), c, u.grade_lift.w), 0.0);

    // Vignette.
    if (u.grade_gain.w != 0.0) c *= 1.0 - u.grade_gain.w * smoothstep(0.2, 0.9, length(d * float2(1.0, 0.75)) * 1.25);

    // Film grain (in display space, before sRGB encode).
    uint2 px = uint2(in.pos.xy);
    if (u.post_params.z != 0.0) {
        float g = hash01(hash_u(px.x * 73856093u ^ px.y * 19349663u ^ (u.world_dims.w * 83492791u))) - 0.5;
        c += g * u.post_params.z * (0.5 + 0.5 * (1.0 - l));
    }
    // Static triangular dither (±1 LSB of the 8-bit display encoding; fixed per pixel so it adds
    // no temporal noise) against banding in dark skies and fog gradients.
    float tri = hash01(hash_u(px.x * 2654435761u ^ px.y * 40503u)) + hash01(hash_u(px.y * 2246822519u ^ px.x * 3266489917u)) - 1.0;
    c += tri / 255.0;
    // Display-referred → linear for the sRGB drawable (the grade above is in gamma space). The
    // baked transform decodes with the exact sRGB curve, so the drawable's encoding reproduces
    // Blender's display values; the older paths keep the gamma 2.2 they were tuned with.
    c = max(c, 0.0);
    c = baked ? select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045) : pow(c, 2.2);
    return float4(c, 1.0);
}

// Present: copy a finished frame (linear, display-referred) to the drawable, pixel for pixel.
fragment float4 present_fs(FsOut in [[stage_in]], texture2d<float> src [[texture(0)]]) {
    return float4(src.read(uint2(in.pos.xy)).rgb, 1.0);
}
