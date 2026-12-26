#language slang 2026
import kitty_custom_shader_types;

// Moves the picture up by a quarter of its height, and the pointer with it.
public float4 fragment_main(float4 color, KittyTextures t, KittyCustomShaderData d)
{
    return t.backbuffer.Sample(float2(t.pos.x, t.pos.y - 0.25f));
}

public float2 pointer_map(float2 pos, KittyCustomShaderData d)
{
    return float2(pos.x, pos.y - 0.25f);
}
