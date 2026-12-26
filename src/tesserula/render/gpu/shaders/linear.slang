// src/tesserula/render/gpu/shaders/linear.slang
// Converts a frame between premultiplied sRGB and premultiplied linear light.

[[vk::binding(0)]] Sampler2D frame;

float3 to_linear(float3 c) {
    return select(c <= 0.04045, c / 12.92, pow((c + 0.055) / 1.055, 2.4));
}

float3 to_srgb(float3 c) {
    return select(c <= 0.0031308, c * 12.92, 1.055 * pow(c, 1.0 / 2.4) - 0.055);
}

[shader("fragment")]
float4 decode_main(float4 frag : SV_Position) : SV_Target {
    float4 c = frame.Load(int3(int2(frag.xy), 0));
    if (c.a <= 0.0) return float4(0.0);
    return float4(to_linear(saturate(c.rgb / c.a)) * c.a, c.a);
}

[shader("fragment")]
float4 encode_main(float4 frag : SV_Position) : SV_Target {
    float4 c = frame.Load(int3(int2(frag.xy), 0));
    float a = saturate(c.a);
    if (a <= 0.0) return float4(0.0);
    return float4(to_srgb(saturate(c.rgb / a)) * a, a);
}
