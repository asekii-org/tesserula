#language slang 2026
import kitty_custom_shader_types;

// One field per column, read from both ends of the uniform block.
public float4 fragment_main(float4 color, KittyTextures t, KittyCustomShaderData d)
{
    let column = int(t.pos.x * float(d.viewport_size_pixels.x));
    var value = 0.0f;
    if (column == 0) value = d.background.g;
    if (column == 1) value = d.mouse_pos.y;
    if (column == 2) value = d.cursor_trail_history_age[1][3];
    if (column == 3) value = d.active_window_command_state_age;
    if (column == 4) value = t.animation_progress;
    if (column == 5) value = float(d.viewport_size_pixels.y) / 16.0f;
    return float4(value, value, value, 1.0f);
}
