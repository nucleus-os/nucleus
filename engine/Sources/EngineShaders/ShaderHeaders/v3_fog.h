// Height fog (hi_scene::Fog) shared by the froxel volume (v3_fog.metal) and v3_light: the medium,
// optical depth along a segment, the phase function and the lookup of the integrated volume.
#pragma once
#include "v3.h"

// Slice boundary k (view depth, m): 0, then near · (far / near)^(k / N) up to far.
static inline float fog_boundary(constant FogU& f, float k) {
    return k <= 0.0 ? 0.0 : f.grid.x * exp2(f.grid.y * (k - 1.0) / (f.grid.z - 1.0));
}

// Optical depth along p + d·t for t ∈ [0, len] (d unit), inside the box only: the integral of
// σt = density · exp(−(y − height) / falloff).
static inline float fog_optical_depth(constant FogU& f, float3 p, float3 d, float len) {
    float3 inv = 1.0 / select(d, float3(1e-12), abs(d) < 1e-12);
    float3 ta = (f.bmin.xyz - p) * inv, tb = (f.bmax.xyz - p) * inv;
    float3 lo = min(ta, tb), hi = max(ta, tb);
    float t0 = max(max(lo.x, lo.y), max(lo.z, 0.0)), t1 = min(min(hi.x, hi.y), min(hi.z, len));
    if (t1 <= t0) return 0.0;
    float k = f.medium.z, dt = t1 - t0;
    float s0 = f.medium.x * exp(-(p.y + d.y * t0 - f.medium.y) * k);
    float a = d.y * k * dt;
    // ∫ exp(−a s) ds over s ∈ [0, 1] = (1 − e^−a) / a
    float g = abs(a) < 1e-3 ? 1.0 - 0.5 * a : (1.0 - exp(-a)) / a;
    return s0 * dt * g;
}

// Transmittance from p along d (unit) to the edge of the medium.
static inline float fog_transmittance(constant FogU& f, float3 p, float3 d) {
    return f.albedo.w > 0.0 ? exp(-fog_optical_depth(f, p, d, 1e5)) : 1.0;
}

// Henyey-Greenstein phase (1/sr); c = cos of the angle between the light's direction of travel
// and the scattered direction = dot(towards the light, towards the far end of the view ray).
static inline float fog_phase(float g, float c) {
    float d = 1.0 + g * g - 2.0 * g * c;
    return (1.0 - g * g) / (4.0 * M_PI_F * d * sqrt(d));
}

// In-scattered light and transmittance from the camera to view depth z at screen position px:
// rgb·T + in-scatter. The integrated volume holds boundary k + 1 in slice k (boundary 0 is
// (0, 1)), interpolated linearly in the slice coordinate.
static inline float4 fog_lookup(constant View& v, constant FogU& f, texture3d<float> vol, float2 px, float z) {
    if (f.albedo.w <= 0.0) return float4(0.0, 0.0, 0.0, 1.0);
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float k = z <= f.grid.x ? z / f.grid.x : 1.0 + (f.grid.z - 1.0) * log2(z / f.grid.x) / f.grid.y;
    float2 uv = px / (float2(f.dims.xy) * f.grid.w);
    float4 r = vol.sample(s, float3(uv, (max(k, 1.0) - 0.5) / f.grid.z));
    return k < 1.0 ? mix(float4(0.0, 0.0, 0.0, 1.0), r, k) : r;
}
