// src/app/render/shaders/blur.slang
// One step of the dual Kawase blur: halves the source or doubles it back.

// `Shaders::Blur`, std140 at binding 4.
struct Params
{
    float2 size;  // The source texture's size.
    float2 used;  // The part of it holding the picture.
    float2 scale; // Source pixels per target pixel.
    float offset; // Tap spread.
    int up;       // Nonzero: doubles.
};

[[vk::binding(4)]] ConstantBuffer<Params> params;
[[vk::binding(0)]] Sampler2D src;

float4 at(float2 p)
{
    return src.Sample(clamp(p, float2(0.5, 0.5), params.used - 0.5) / params.size);
}

[shader("fragment")]
float4 fragment_main(float4 frag : SV_Position) : SV_Target
{
    float2 p = frag.xy * params.scale;
    if (params.up != 0)
    {
        float o = params.offset * 0.25;
        float e = 2.0 * o;
        return (at(p + float2(-e, 0.0)) + at(p + float2(e, 0.0)) + at(p + float2(0.0, -e)) + at(p + float2(0.0, e)) +
                2.0 * (at(p + float2(o, o)) + at(p + float2(-o, o)) + at(p + float2(o, -o)) + at(p + float2(-o, -o)))) / 12.0;
    }
    float o = params.offset;
    return (4.0 * at(p) + at(p + float2(o, o)) + at(p + float2(-o, o)) + at(p + float2(o, -o)) + at(p + float2(-o, -o))) / 8.0;
}
