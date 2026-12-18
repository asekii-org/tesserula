// src/app/render/shaders/fill.slang
// One premultiplied color.

// `Shaders::Fill`, std140 at binding 4.
struct Params
{
    float4 fill;
};

[[vk::binding(4)]] ConstantBuffer<Params> params;

[shader("fragment")]
float4 fragment_main() : SV_Target
{
    return params.fill;
}
