// src/app/render/shaders/text.slang
// Atlas glyphs: one instanced quad per `Quad`, coverage in the foreground or a color glyph.
import common;

// `Quad`'s fields in declaration order.
struct Instance
{
    [[vk::location(0)]] int2 pos : POS;     // Top left in pixels.
    [[vk::location(1)]] uint4 rect : RECT;  // Atlas x, y, width, height.
    [[vk::location(2)]] float4 fg : FG;     // Foreground color.
    [[vk::location(3)]] uint flags : FLAGS; // `Quad::COLOR`.
};

struct Varyings
{
    float4 position : SV_Position;
    float2 tex : TEXCOORD;
    nointerpolation float4 fg : FG;
    nointerpolation uint flags : FLAGS;
};

[[vk::binding(0)]] Sampler2D gray;
[[vk::binding(1)]] Sampler2D colored;

static const uint COLOR = 1;

[shader("vertex")]
Varyings vertex_main(Instance a, uint id : SV_VertexID)
{
    float2 corner = float2(id & 1, id >> 1);
    Varyings o;
    o.position = ndc(float2(a.pos) + corner * float2(a.rect.zw) + float2(view.border));
    o.tex = float2(a.rect.xy) + corner * float2(a.rect.zw);
    o.fg = a.fg;
    o.flags = a.flags;
    return o;
}

[shader("fragment")]
float4 fragment_main(Varyings v) : SV_Target
{
    int3 t = int3(int2(v.tex), 0);
    if ((v.flags & COLOR) != 0) return premultiplied(colored.Load(t));
    float a = gray.Load(t).r;
    return float4(v.fg.rgb * a, a);
}
