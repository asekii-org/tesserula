
[[vk::binding(0)]]
uniform Sampler2D tesserula_color;
[[vk::binding(1)]]
uniform Sampler2D tesserula_backbuffer;
[[vk::binding(2)]]
uniform Sampler2D tesserula_a;
[[vk::binding(3)]]
uniform Sampler2D tesserula_b;
[[vk::binding(4)]]
uniform Sampler2D tesserula_persist;

[shader("fragment")]
float4 tesserula_main(float4 tesserula_position : SV_Position) : SV_Target
{
    let one = float2(1.0f);
    let max_pos = one - 0.5f / tesserula_params.size;
    let viewport = tesserula_params.viewport;
    KittyTextures t;
    t.backbuffer = KittyTexture(tesserula_backbuffer, one, max_pos);
    t.a = KittyTexture(tesserula_a, one, max_pos);
    t.b = KittyTexture(tesserula_b, one, max_pos);
    t.persist = KittyTexture(tesserula_persist, one, max_pos);
    t.pos = (tesserula_position.xy / tesserula_params.size - viewport.xy) / viewport.zw;
    t.viewport = viewport;
    t.animation_progress = tesserula_params.progress;
    t.group = tesserula_params.group;
    // targets hold premultiplied alpha, a shader sees straight alpha
    let source = tesserula_params.source;
    var color = tesserula_color.Sample(source.xy + t.pos * source.zw);
    color.rgb = color.a > 0.0f ? color.rgb / color.a : float3(0.0f);
    color = fragment_main(color, t, tesserula_params.data);
    color.a = saturate(color.a);
    return float4(color.rgb * color.a, color.a);
}
