// A triangle of known geometry, drawn from vertex IDs alone in the colour
// its constant buffer holds. On a 64 by 64 target its vertices sit on the
// pixel corners (16, 48), (48, 48) and (16, 16), so every pixel centre
// but those on its diagonal lies clearly inside or outside it.

struct Placement {
    float4 color;
};

ConstantBuffer<Placement> placement : register(b0);

struct Interpolants {
    float4 position : SV_Position;
};

[shader("vertex")]
Interpolants vertexMain(uint id: SV_VertexID) {
    // Clip space with +Y up: the triangle's right angle sits at the
    // target's lower left, and it covers the half below the diagonal.
    const float2 corners[3] = { float2(-0.5, -0.5), float2(0.5, -0.5), float2(-0.5, 0.5) };
    Interpolants output;
    output.position = float4(corners[id], 0, 1);
    return output;
}

[shader("fragment")]
float4 fragmentMain(Interpolants input) : SV_Target {
    return placement.color;
}
