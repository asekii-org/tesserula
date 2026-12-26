#language slang 2026
import kitty_custom_shader_types;

// Flips the picture from left to right, and the pointer with it.
public float4 fragment_main(float4 color, KittyTextures t, KittyCustomShaderData d)
{
    return t.backbuffer.Sample(float2(1.0f - t.pos.x, t.pos.y));
}

public float2 pointer_map(float2 pos, KittyCustomShaderData d)
{
    return float2(1.0f - pos.x, pos.y);
}
