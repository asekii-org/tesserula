#language slang 2026
// What a custom shader receives. Names and order follow kitty's module of the
// same name, so a shader written for kitty imports this one unchanged.
// Colors are linear RGB with straight alpha, but `KittyTexture.Sample` returns
// premultiplied ones. Positions are in [0, 1] with the
// origin at the bottom left. Ages are in seconds, negative when it never
// happened.
module kitty_custom_shader_types;

public struct KittyCustomShaderData
{
    public float4 src_rect;
    public float4 dest_rect;
    public float4 background;
    public float4 foreground;
    public float4 active_window_background;
    // xy: the pointer, outside [0, 1] when it is elsewhere.
    // zw: where the left button was last pressed.
    public float4 mouse_pos;
    // left, right, middle, button 4: above 0 while pressed.
    public float4 mouse_button_pressed;
    // xy: bottom left corner, zw: size.
    public float4 active_window_geometry;
    // left, bottom, right, top.
    public float4 active_window_padding;
    public float4 bell_window_geometry;
    public float4 central_area;
    // Corners: top right, bottom right, bottom left, top left.
    public float4 cursor_trail_corners_x;
    public float4 cursor_trail_corners_y;
    public float4 cursor_trail_prev_corners_x;
    public float4 cursor_trail_prev_corners_y;
    // left, right, top, bottom.
    public float4 cursor_trail_edge;
    public float4 cursor_trail_prev_edge;
    public float4 cursor_color;
    public float4 cursor_trail_color;
    public float4 cursor_trail_history_from[8];
    public float4 cursor_trail_history_to[8];
    // The age of entry i is [i / 4][i % 4].
    public float4 cursor_trail_history_age[2];
    public uint2 viewport_size_pixels;
    public float mouse_pointer_hidden;
    public float cursor_trail_state;
    // Seconds since the shaders started.
    public float timestamp;
    public float last_rendered_at;
    public uint frame_counter;
    public float cursor_trail_change_time;
    // The same time in two parts, which stays exact after days.
    public uint timestamp_seconds;
    public float timestamp_fraction;
    public float time_since_last_render;
    public float cursor_trail_age;
    public float active_window_alternate_screen;
    public float active_window_command_running;
    public float active_window_alternate_screen_age;
    public float active_window_command_state_age;

    // The time modulo a period, without losing precision.
    public float wrapped_time(uint period_seconds)
    {
        return float(timestamp_seconds % period_seconds) + timestamp_fraction;
    }
}

public struct KittyTexture
{
    public Sampler2D tex;
    public float2 scale;
    public float2 max_pos;

    public float4 Sample(float2 pos)
    {
        return tex.Sample(clamp(pos, float2(0.0f), max_pos) * scale);
    }
}

public struct KittyTextures
{
    public KittyTexture backbuffer;
    public KittyTexture a;
    public KittyTexture b;
    public KittyTexture persist;
    // The pixel's position in the viewport.
    public float2 pos;
    // xy: bottom left corner, zw: size, on the screen.
    public float4 viewport;
    public float animation_progress;
    public int group;
}
