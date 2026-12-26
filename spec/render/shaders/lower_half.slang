#language slang 2026
import kitty_custom_shader_types;

static const float4 PAINT = float4(1.0f, 0.0f, 0.0f, 1.0f);

public float4 fragment_main(float4 color, KittyTextures t, KittyCustomShaderData d)
{
    return t.pos.y < 0.5f ? PAINT : color;
}
