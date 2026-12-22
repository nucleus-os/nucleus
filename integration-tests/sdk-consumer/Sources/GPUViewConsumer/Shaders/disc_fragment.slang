#include "NucleusGPUView.slangh"

// Width, height and the disc's radius as a fraction of the view.
[[vk::binding(0)]] ConstantBuffer<float4> disc;

[shader("fragment")]
float4 disc_fragment(float4 position : SV_Position) : SV_Target {
    float side = min(disc.x, disc.y) / 2;
    float distance = length(position.xy - disc.xy / 2);
    return encodeGPUViewOutput(float3(0.1, 0.5, 1), saturate(side * disc.z - distance + 0.5));
}
