// The encoder comparison uses integral, unscaled quads in working space.
// Instance bounds are clipped. Sampling stays relative to the original quad.
struct Quad {
    float4 position : SV_Position;
    nointerpolation float4 modulation : COLOR0;
    nointerpolation int3 sampling : TEXCOORD0;
};

[[vk::binding(0, 0)]] Texture2D<float4> source;

[shader("vertex")]
Quad cover(uint id : SV_VulkanVertexID, float4 bounds : POSITION,
           float4 modulation : COLOR0, int3 sampling : TEXCOORD0) {
    Quad q;
    q.position = float4((id & 1) ? bounds.z : bounds.x,
                        (id & 2) ? bounds.w : bounds.y, 0, 1);
    q.modulation = modulation;
    q.sampling = sampling;
    return q;
}

[shader("fragment")]
float4 composite(Quad q) : SV_Target {
    if (!q.sampling.z) return q.modulation;
    int2 texel = int2(q.position.xy) + q.sampling.xy;
    return source.Load(int3(texel, 0)) * q.modulation;
}
