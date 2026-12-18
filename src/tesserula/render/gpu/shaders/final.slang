// src/app/render/shaders/final.slang
// Copies the frame into the target, colors inverted on request.
import common;

// `Shaders::Final`, std140 at binding 4.
struct Params
{
    int invert;
    int flip;   // Nonzero: the target's rows run top-down.
    int height; // Frame height in pixels.
};

[[vk::binding(4)]] ConstantBuffer<Params> params;
[[vk::binding(0)]] Sampler2D frame;

[shader("fragment")]
float4 fragment_main(float4 frag : SV_Position) : SV_Target
{
    int2 p = int2(frag.xy - view.origin);
    if (params.flip != 0)
        p.y = params.height - 1 - p.y;
    float4 c = frame.Load(int3(p, 0));
    return params.invert != 0 ? float4(float3(c.a, c.a, c.a) - c.rgb, c.a) : c;
}
