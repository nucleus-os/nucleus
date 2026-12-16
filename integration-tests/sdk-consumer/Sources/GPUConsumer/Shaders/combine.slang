[[vk::binding(0)]] Texture2D<float4> source;
[[vk::binding(1)]] Texture2D<float> depth;

[shader("fragment")]
float4 combine(float4 position : SV_Position) : SV_Target {
    int3 p = int3(int2(position.xy), 0);
    return float4(source.Load(p).rgb * depth.Load(p), 1);
}
