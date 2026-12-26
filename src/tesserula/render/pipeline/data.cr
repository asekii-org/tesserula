require "../gfx"

module Tesserula::Render
  # :nodoc:
  alias Float4 = StaticArray(Float32, 4)

  # :nodoc:
  #
  # `KittyCustomShaderData` of `shaders/kitty_custom_shader_types.slang`, field
  # by field in its std140 layout.
  @[Extern]
  struct ShaderData
    ZERO = Float4.new(0_f32)
    # An age or a position that never happened.
    NEVER = -1_f32
    # The moves of the cursor a shader can see.
    HISTORY = 8

    property src_rect : Float4 = Float4[0_f32, 0_f32, 1_f32, 1_f32]
    property dest_rect : Float4 = Float4[0_f32, 0_f32, 1_f32, 1_f32]
    property background : Float4 = ZERO
    property foreground : Float4 = ZERO
    property active_window_background : Float4 = ZERO
    property mouse_pos : Float4 = Float4.new(NEVER)
    property mouse_button_pressed : Float4 = ZERO
    property active_window_geometry : Float4 = Float4[0_f32, 0_f32, 1_f32, 1_f32]
    property active_window_padding : Float4 = ZERO
    property bell_window_geometry : Float4 = ZERO
    property central_area : Float4 = Float4[0_f32, 0_f32, 1_f32, 1_f32]
    property cursor_trail_corners_x : Float4 = ZERO
    property cursor_trail_corners_y : Float4 = ZERO
    property cursor_trail_prev_corners_x : Float4 = ZERO
    property cursor_trail_prev_corners_y : Float4 = ZERO
    property cursor_trail_edge : Float4 = ZERO
    property cursor_trail_prev_edge : Float4 = ZERO
    property cursor_color : Float4 = ZERO
    property cursor_trail_color : Float4 = ZERO
    property cursor_trail_history_from : StaticArray(Float4, 8) = StaticArray(Float4, 8).new(ZERO)
    property cursor_trail_history_to : StaticArray(Float4, 8) = StaticArray(Float4, 8).new(ZERO)
    property cursor_trail_history_age : StaticArray(Float32, 8) = StaticArray(Float32, 8).new(NEVER)
    property viewport_size_pixels : StaticArray(UInt32, 2) = StaticArray(UInt32, 2).new(0_u32)
    property mouse_pointer_hidden : Float32 = 0_f32
    property cursor_trail_state : Float32 = 0_f32
    property timestamp : Float32 = 0_f32
    property last_rendered_at : Float32 = 0_f32
    property frame_counter : UInt32 = 0_u32
    property cursor_trail_change_time : Float32 = 0_f32
    property timestamp_seconds : UInt32 = 0_u32
    property timestamp_fraction : Float32 = 0_f32
    property time_since_last_render : Float32 = 0_f32
    property cursor_trail_age : Float32 = NEVER
    property active_window_alternate_screen : Float32 = 0_f32
    property active_window_command_running : Float32 = 0_f32
    property active_window_alternate_screen_age : Float32 = NEVER
    property active_window_command_state_age : Float32 = NEVER

    def initialize
    end
  end

  # :nodoc:
  #
  # The uniform block of `shaders/entry_params.slang`, 704 bytes. *viewport* is the part of
  # the target drawn into and *source* the part of the color texture that holds
  # the input, both x, y, width and height from the bottom left in 0 to 1.
  @[Extern]
  struct ShaderParams
    # The uniform block binding of the entry shaders.
    BINDING = 6

    def initialize(@data : ShaderData, @viewport : Float4, @source : Float4,
                   @size : StaticArray(Float32, 2), @progress : Float32, @group : Int32)
    end
  end
end
