// Shader support for a translucent GPUView, in Metal.

#ifndef BITMEADOW_GPU_VIEW_H
#define BITMEADOW_GPU_VIEW_H

#include <metal_stdlib>

/// Convert straight, linear sRGB color and its coverage to the value a
/// GPUView's fragment shader returns.
///
/// The window blends encoded color, while the sRGB target encodes whatever a
/// shader returns. This multiplies by coverage after encoding and then decodes,
/// so the target stores encoded, premultiplied color and soft edges keep their
/// weight. Color outside 0...1 is clamped. Opaque color passes through.
inline float4 encodeGPUViewOutput(float3 color, float coverage) {
    float3 c = metal::saturate(color);
    float a = metal::saturate(coverage);
    float3 encoded = metal::select(
        1.055 * metal::pow(metal::max(c, 1e-6), 1.0 / 2.4) - 0.055, c * 12.92, c <= 0.0031308) * a;
    float3 stored = metal::select(
        metal::pow((encoded + 0.055) / 1.055, 2.4), encoded / 12.92, encoded <= 0.04045);
    return float4(stored, a);
}

#endif
