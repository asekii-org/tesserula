// src/app/render/shaders/float.slang
// A floating pane over what lies beneath it, in GL window coordinates: its frame inside the rounded
// area, the ring color out to the rounded frame, a shadow under it and the backdrop around it.

// `Shaders::Floating`, std140 at binding 4.
struct Params
{
    float4 area;   // The pane: x, y, width, height.
    float4 frame;  // The ring's outer edge.
    float2 back;   // Where the backdrop textures start.
    float2 bsize;  // The blurred backdrop's size.
    float2 radii;  // Corner radius of area and frame.
    float2 shadow; // Shadow size and drop.
    float4 ring;   // Premultiplied ring color.
    float4 dim;    // Premultiplied color over the pane.
    int invert;    // Nonzero: the pane's colors inverted.
};

[[vk::binding(4)]] ConstantBuffer<Params> params;
[[vk::binding(0)]] Sampler2D pane;
[[vk::binding(1)]] Sampler2D sharp;
[[vk::binding(2)]] Sampler2D blurred;

static const float SHADOW = 0.45;

// Signed distance from p to rectangle r with corners of radius rad.
float box(float2 p, float4 r, float rad)
{
    float2 q = abs(p - r.xy - r.zw * 0.5) - r.zw * 0.5 + rad;
    return length(max(q, float2(0.0, 0.0))) + min(max(q.x, q.y), 0.0) - rad;
}

[shader("fragment")]
float4 fragment_main(float4 frag : SV_Position) : SV_Target
{
    float2 p = frag.xy;
    float4 c = sharp.Load(int3(int2(p - params.back), 0));
    if (params.shadow.x > 0.0)
    {
        float a = SHADOW * (1.0 - smoothstep(-0.5 * params.shadow.x, params.shadow.x,
                                             box(p + float2(0.0, params.shadow.y), params.frame, params.radii.y)));
        c = float4(c.rgb * (1.0 - a), a + c.a * (1.0 - a));
    }
    c = lerp(c, params.ring, clamp(0.5 - box(p, params.frame, params.radii.y), 0.0, 1.0));
    float inner = clamp(0.5 - box(p, params.area, params.radii.x), 0.0, 1.0);
    if (inner > 0.0)
    {
        float4 f = pane.Load(int3(clamp(int2(p - params.area.xy), int2(0, 0), int2(params.area.zw) - 1), 0));
        if (params.invert != 0) f = float4(float3(f.a, f.a, f.a) - f.rgb, f.a);
        float4 v = f + blurred.Sample((p - params.back) / params.bsize) * (1.0 - f.a);
        c = lerp(c, params.dim + v * (1.0 - params.dim.a), inner);
    }
    return c;
}
