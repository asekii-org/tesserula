// src/app/render/shaders/fullscreen.slang
// One triangle covering the drawing area, for the per-pixel passes.

[shader("vertex")]
float4 vertex_main(uint id : SV_VertexID) : SV_Position
{
    float2 p = float2((id << 1) & 2, id & 2);
    return float4(p * 2.0 - 1.0, 0.0, 1.0);
}
