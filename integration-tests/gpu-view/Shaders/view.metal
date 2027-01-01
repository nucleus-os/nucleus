// The Metal form of view.slang.

#include "BitmeadowGPUView.h"

struct Fill {
    /// Straight, linear color and coverage.
    float4 color;
    /// Iterations each pixel spends.
    uint work;
};

vertex float4 fillVertex(uint id [[vertex_id]]) {
    return float4(id == 1 ? 3 : -1, id == 2 ? 3 : -1, 0.5, 1);
}

fragment float4 fillFragment(float4 position [[position]], constant Fill &fill [[buffer(0)]]) {
    float x = metal::fract(position.x * 0.37 + position.y * 0.61);
    for (uint i = 0; i < fill.work; ++i) x = metal::fract(metal::sin(x + i) * 43758.5453);
    // Never true. The compiler cannot tell, so the loop stays.
    float extra = x > 2 ? 1 : 0;
    return encodeGPUViewOutput(fill.color.rgb + extra, fill.color.a);
}
