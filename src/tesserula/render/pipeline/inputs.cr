require "./data"
require "./pipeline"

module Tesserula::Render
  # What the host of custom shaders knows: the pointer, the cursor, the focus
  # and the events since the last frame. Positions come in pixels from the top
  # left and times in milliseconds.
  #
  # :nodoc:
  class ShaderInputs
    # Without a key or the pointer for this long, `user-idle` happens.
    IDLE_MS = 15_000.0
    # The first corners of the trail arrive within the first time, the last ones
    # within the second.
    TRAIL_FAST_MS = 100.0
    TRAIL_SLOW_MS = 400.0

    alias Corners = StaticArray({Float64, Float64}, 4)

    private record Move, from : Float4, to : Float4, at : Float64

    @width = 1
    @height = 1
    @padding = 0
    @events = [] of String
    @pointer : {Float64, Float64}? = nil
    @pressed = {-1_f32, -1_f32}
    @buttons = Float4.new(0_f32)
    @background = Float4.new(0_f32)
    @foreground = Float4.new(0_f32)
    @cursor = Float4.new(0_f32)
    @edge : Float4? = nil
    @moves = Deque(Move).new
    @trail_from = Corners.new({0.0, 0.0})
    @trail_drawn = Corners.new({0.0, 0.0})
    @trailing = false
    @bell = false
    @focus : Bool? = nil
    @alternate = false
    @alternate_at : Float64? = nil
    @running = false
    @running_at : Float64? = nil
    @input_at : Float64
    @idle = false

    # *now* counts as the last input of the user.
    def initialize(@pipelines : Array(ShaderPipeline), now : Float64)
      @input_at = now
    end

    # Queues *event* when a pipeline listens to it.
    def post(event : String) : Nil
      @events << event if @pipelines.any?(&.listens?(event))
    end

    # Returns the events since the last call, those of time passing up to *now*
    # included.
    def take(now : Float64) : Array(String)
      if @trailing && now >= trail_end
        @trailing = false
        post("cursor-trail-stop")
      end
      if !@idle && now >= @input_at + IDLE_MS
        @idle = true
        post("user-idle")
      end
      return @events if @events.empty?
      @events.tap { @events = [] of String }
    end

    # When `#take` has something to return, or nil.
    def deadline : Float64?
      return 0.0 unless @events.empty?
      trail = trail_end if @trailing && @pipelines.any?(&.listens?("cursor-trail-stop"))
      idle = @input_at + IDLE_MS if !@idle && @pipelines.any?(&.listens?("user-idle"))
      {trail, idle}.to_a.compact.min?
    end

    def resize(width : Int32, height : Int32, padding : Int32) : Nil
      return if width == @width && height == @height && padding == @padding
      @width, @height, @padding = width, height, padding
      # Positions are fractions of the size: what was recorded is off now.
      @edge = nil
      @moves.clear
      @trailing = false
    end

    # Colors as `Theme` packs them: sRGB, red lowest.
    def colors(background : UInt32, foreground : UInt32, cursor : UInt32) : Nil
      @background = linear(background)
      @foreground = linear(foreground)
      @cursor = linear(cursor)
    end

    # The user pressed a key or used the pointer.
    def activity(now : Float64) : Nil
      @input_at = now
      @idle = false
      post("user-activity")
    end

    # The pointer is at *position*, nil when it left.
    def pointer=(position : {Float64, Float64}?)
      @pointer = position
    end

    # *button* as `Embed#press` counts them: 1 left, 2 middle, 3 right.
    def press(button : Int32) : Nil
      hold(button, 1_f32)
      return unless button == 1
      if at = @pointer
        @pressed = {u(at[0]), v(at[1])}
      end
      post("pointer-left-button-press")
    end

    def release(button : Int32) : Nil
      hold(button, 0_f32)
    end

    def focus=(focus : Bool)
      return if @focus == focus
      @focus = focus
      state = focus ? "in" : "out"
      post("os-window-focus-#{state}")
      post("window-focus-#{state}")
    end

    def bell : Nil
      @bell = true
      post("bell-in-window")
    end

    def alternate_screen(on : Bool, now : Float64) : Nil
      return if on == @alternate
      @alternate = on
      @alternate_at = now
      post(on ? "alternate-screen-enter" : "alternate-screen-exit")
    end

    def command(running : Bool, now : Float64) : Nil
      return if running == @running
      @running = running
      @running_at = now
      post(running ? "command-start" : "command-finish")
    end

    # The cursor covers this rectangle.
    def cursor(x : Int32, y : Int32, width : Int32, height : Int32, now : Float64) : Nil
      edge = Float4[u(x), u(x + width), v(y), v(y + height)]
      last = @edge
      return if edge == last
      if last
        @trail_from = trail(now)
        @moves.unshift(Move.new(last, edge, now))
        @moves.pop if @moves.size > ShaderData::HISTORY
        @trailing = true
        post("cursor-trail-move")
      else
        @trail_from = @trail_drawn = corners(edge)
      end
      @edge = edge
    end

    # Returns the state for a frame at *now*.
    def data(now : Float64) : ShaderData
      data = ShaderData.new
      data.background = @background
      data.foreground = @foreground
      data.active_window_background = @background
      data.cursor_color = @cursor
      data.src_rect = data.dest_rect = data.central_area = Float4[0_f32, 0_f32, 1_f32, 1_f32]

      px, py = @padding.to_f32 / @width, @padding.to_f32 / @height
      content = Float4[px, py, 1_f32 - 2 * px, 1_f32 - 2 * py]
      data.active_window_geometry = content
      data.active_window_padding = Float4[px, py, px, py]
      data.bell_window_geometry = content if @bell

      at = @pointer
      data.mouse_pos = Float4[at ? u(at[0]) : -1_f32, at ? v(at[1]) : -1_f32, @pressed[0], @pressed[1]]
      data.mouse_button_pressed = @buttons

      data.active_window_alternate_screen = @alternate ? 1_f32 : 0_f32
      data.active_window_alternate_screen_age = age(@alternate_at, now)
      data.active_window_command_running = @running ? 1_f32 : 0_f32
      data.active_window_command_state_age = age(@running_at, now)
      cursor_data(pointerof(data), now)
      data
    end

    private def cursor_data(data : ShaderData*, now : Float64) : Nil
      ages = StaticArray(Float32, 8).new(ShaderData::NEVER)
      from = StaticArray(Float4, 8).new(Float4.new(0_f32))
      to = from
      @moves.each_with_index do |move, i|
        from[i], to[i], ages[i] = move.from, move.to, age(move.at, now)
      end
      data.value.cursor_trail_history_from = from
      data.value.cursor_trail_history_to = to
      data.value.cursor_trail_history_age = ages
      data.value.cursor_trail_age = ages[0]
      if edge = @edge
        data.value.cursor_trail_edge = edge
      end
      if move = @moves.first?
        data.value.cursor_trail_prev_edge = move.from
      end
      return unless @trailing

      drawn = trail(now)
      data.value.cursor_trail_corners_x = drawn.map(&.[0].to_f32)
      data.value.cursor_trail_corners_y = drawn.map(&.[1].to_f32)
      data.value.cursor_trail_prev_corners_x = @trail_drawn.map(&.[0].to_f32)
      data.value.cursor_trail_prev_corners_y = @trail_drawn.map(&.[1].to_f32)
      data.value.cursor_trail_state = 1_f32
      data.value.cursor_trail_color = Float4[@cursor[0], @cursor[1], @cursor[2], 1_f32]
      @trail_drawn = drawn
    end

    private def trail_end : Float64
      (@moves.first?.try(&.at) || 0.0) + TRAIL_SLOW_MS
    end

    # Where the corners of the trail are: each closes in on the cursor, those in
    # front along the move sooner than those behind.
    private def trail(now : Float64) : Corners
      return @trail_from unless move = @moves.first?
      goal = corners(move.to)
      return goal unless @trailing
      from = corners(move.from)
      # In pixels, so that the shape of the window does not turn the direction.
      dx = (goal[0][0] - from[0][0]) * @width
      dy = (goal[0][1] - from[0][1]) * @height
      ahead = goal.map { |c| c[0] * @width * dx + c[1] * @height * dy }
      least, most = ahead.min, ahead.max
      start = @trail_from
      Corners.new do |i|
        lead = most > least ? (ahead[i] - least) / (most - least) : 1.0
        time = TRAIL_SLOW_MS + (TRAIL_FAST_MS - TRAIL_SLOW_MS) * lead
        left = 2.0 ** (-10 * (now - move.at) / time)
        {goal[i][0] + (start[i][0] - goal[i][0]) * left, goal[i][1] + (start[i][1] - goal[i][1]) * left}
      end
    end

    # Top right, bottom right, bottom left, top left.
    private def corners(edge : Float4) : Corners
      left, right, top, bottom = edge.map(&.to_f64)
      Corners[{right, top}, {right, bottom}, {left, bottom}, {left, top}]
    end

    # The data has them left, right, middle, then the fourth button.
    private def hold(button : Int32, value : Float32) : Nil
      case button
      when 1 then @buttons[0] = value
      when 2 then @buttons[2] = value
      when 3 then @buttons[1] = value
      else        @buttons[3] = value
      end
    end

    private def age(at : Float64?, now : Float64) : Float32
      at ? ((now - at) / 1000).to_f32 : ShaderData::NEVER
    end

    private def u(x : Number) : Float32
      (x / @width).to_f32
    end

    private def v(y : Number) : Float32
      (1 - y / @height).to_f32
    end

    private def linear(rgba : UInt32) : Float4
      Float4.new do |i|
        value = ((rgba >> (8 * i)) & 0xff) / 255
        next value.to_f32 if i == 3
        (value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4).to_f32
      end
    end
  end
end
