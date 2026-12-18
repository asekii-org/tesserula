// src/tesserula/render/gpu/shaders/yuv.slang
// Converts a two-plane YUV frame (NV12, P010) to RGB: one output pixel
// per frame pixel, rows top first.

// `Shaders::Yuv`, std140 at binding 4: a row per output channel, applied
// to (Y, U, V, 1), and the frame size in pixels.
struct Params
{
    float4 r;
    float4 g;
    float4 b;
    float2 size;
    float2 pad;
};

[[vk::binding(4)]] ConstantBuffer<Params> params;
[[vk::binding(0)]] Sampler2D luma;
[[vk::binding(1)]] Sampler2D chroma;

[shader("fragment")]
float4 fragment_main(float4 frag : SV_Position) : SV_Target
{
    float y = luma.Load(int3(int2(frag.xy), 0)).r;
    float2 c = chroma.Sample(frag.xy / params.size).rg;
    float4 v = float4(y, c.x, c.y, 1.0);
    return float4(saturate(dot(params.r, v)), saturate(dot(params.g, v)), saturate(dot(params.b, v)), 1.0);
}
