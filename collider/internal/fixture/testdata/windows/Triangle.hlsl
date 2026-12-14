float4 vertex(uint id : SV_VertexID) : SV_Position {
    const float2 points[3] = {float2(8, 6), float2(64, 6), float2(8, 34)};
    float2 ndc = points[id] * float2(2.0 / 73, -2.0 / 41) + float2(-1, 1);
    return float4(ndc, 0.5, 1);
}

float4 pixel(float4 position : SV_Position) : SV_Target0 {
    return float4(floor(position.xy), 231, 255) / 255.0;
}
