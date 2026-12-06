// Around the MetalFX temporal upscaler: reversible HDR compression of its input / output, and
// the bilinear fallback without MetalFX.
#include "../ShaderHeaders/common.h"

kernel void upsample_bilinear(texture2d<float> src [[texture(0)]],
                              sampler lin [[sampler(0)]],
                              texture2d<float, access::write> dst [[texture(1)]],
                              uint2 gid [[thread_position_in_grid]]) {
    uint2 size = uint2(dst.get_width(), dst.get_height());
    if (gid.x >= size.x || gid.y >= size.y) return;
    dst.write(src.sample(lin, (float2(gid) + 0.5) / float2(size)), gid);
}

// Inverse of fx_compress_to on the upscaler's output.
kernel void fx_expand(texture2d<float> src [[texture(0)]],
                      texture2d<float, access::write> dst [[texture(1)]],
                      uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 v = src.read(gid);
    dst.write(float4(v.rgb / max(1.0 - luminance(v.rgb), 1e-3), 1.0), gid);
}

// Reversible tonemap around the temporal upscaler (c / (1 + L), inverted by fx_expand):
// accumulating compressed HDR keeps very bright emissive edges from flickering. Into a separate
// texture: the uncompressed HDR stays intact as the next frame's SSR source.
// The device depth at render size for MetalFX, which wants depth and colour of one size (the
// engine's depth is level 0 of the padded depth pyramid, ssr.rs).
kernel void fx_depth_copy(texture2d<float> src [[texture(0)]],
                          texture2d<float, access::write> dst [[texture(1)]],
                          uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    dst.write(src.read(gid), gid);
}

kernel void fx_compress_to(texture2d<float> src [[texture(0)]],
                           texture2d<float, access::write> dst [[texture(1)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 v = src.read(gid);
    dst.write(float4(v.rgb / (1.0 + luminance(v.rgb)), v.a), gid);
}
