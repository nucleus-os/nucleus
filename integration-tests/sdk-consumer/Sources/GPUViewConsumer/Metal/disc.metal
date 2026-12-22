#include <metal_stdlib>
using namespace metal;

vertex float4 disc_vertex(uint id [[vertex_id]]) {
    return float4(id == 1 ? 3 : -1, id == 2 ? 3 : -1, 0.5, 1);
}

// Width, height and the disc's radius as a fraction of the view.
fragment float4 disc_fragment(
    float4 position [[position]], constant float4 &disc [[buffer(0)]]
) {
    float side = min(disc.x, disc.y) / 2;
    bool inside = length(position.xy - disc.xy / 2) < side * disc.z;
    return inside ? float4(0.1, 0.5, 1, 1) : float4(0);
}
