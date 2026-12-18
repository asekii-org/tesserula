// src/app/render/shaders/image.slang
// A graphics image: filtered and blended as stored, like browsers.
import common;

// `Shaders::Image`, std140 at binding 4.
struct Params
{
    float4 dst; // Shown part in pixels: x, y, width, height.
    float4 src; // Its texture coordinates: left, top, right, bottom.
};

[[vk::binding(4)]] ConstantBuffer<Params> params;
[[vk::binding(0)]] Sampler2D image;

struct Varyings
{
    float4 position : SV_Position;
    float2 uv : TEXCOORD;
};

[shader("vertex")]
Varyings vertex_main(uint id : SV_VertexID)
{
    float2 corner = float2(id & 1, id >> 1);
    Varyings o;
    o.position = ndc(params.dst.xy + corner * params.dst.zw + float2(view.border));
    o.uv = lerp(params.src.xy, params.src.zw, corner);
    return o;
}

[shader("fragment")]
float4 fragment_main(Varyings v) : SV_Target
{
    return premultiplied(image.Sample(v.uv));
}
