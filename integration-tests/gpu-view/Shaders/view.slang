// The GPU view tests' shaders. One fills its target with a uniform color, and
// can take as long over it as a test needs.

#include "BitmeadowGPUView.slangh"

struct Fill {
    /// Straight, linear color and coverage.
    float4 color;
    /// Iterations each pixel spends.
    uint work;
};
[[vk::binding(0)]] ConstantBuffer<Fill> fill : register(b0);

[shader("vertex")]
float4 fillVertex(uint id : SV_VertexID) : SV_Position {
    return float4(id == 1 ? 3 : -1, id == 2 ? 3 : -1, 0.5, 1);
}

[shader("fragment")]
float4 fillFragment(float4 position : SV_Position) : SV_Target {
    float x = frac(position.x * 0.37 + position.y * 0.61);
    for (uint i = 0; i < fill.work; ++i) x = frac(sin(x + i) * 43758.5453);
    // Never true. The compiler cannot tell, so the loop stays.
    float extra = x > 2 ? 1 : 0;
    return encodeGPUViewOutput(fill.color.rgb + extra, fill.color.a);
}
