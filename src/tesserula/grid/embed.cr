module Tesserula::Grid
  # Returns the font a surface is drawn in: *family* a fontconfig pattern,
  # *size* in points, *features* OpenType features in HarfBuzz syntax
  # (`"-liga"` turns ligatures off).
  # A font for a surface's cells: *features* in HarfBuzz syntax, and
  # *line_height* scaling the height the font gives a line.
  record Font, family : String = "monospace", size : Float64 = 12.0, features : Array(String) = [] of String,
    line_height : Float64 = 1.0 do
    # :nodoc:
    def options : Render::Font::Options
      Render::Font::Options.new(family, size, features: features,
        adjust_cell_height: Render::Font::Adjust.new((line_height - 1.0) * 100, true))
    end
  end

  # Returns a rectangle in pixels, *y* down from the top.
  record Rect, x : Int32, y : Int32, width : Int32, height : Int32

  # Returns what draws a `Surface` into pixels for a host application and
  # takes the host's input for it.
  #
  # The host owns the loop: it calls the input methods and `#update` from
  # one thread, after `#on_wake` fires (from any thread) or when
  # `#timeout` runs out. Handlers, actions, timers and hooks of the surface
  # run inside those calls. Input positions are in pixels of the target.
  abstract class Embed
    getter surface : Surface
    getter font : Font
    # Returns the pixels between the target's edge and the cells.
    getter padding : Int32
    getter width = 0
    getter height = 0
    # Returns the device pixels per logical pixel.
    getter scale = 1.0

    # One FreeType library for the process: `Render::Font::Cache` shares
    # collections, which keep the library they were opened with, between
    # embeds.
    @@library : Render::LibFT::Library*? = nil
    @@library_lock = Mutex.new
    @fonts : Render::Font::Collection
    @renderer : Renderer? = nil
    @waker : Proc(Nil)? = nil
    @stale = [] of Render::Font::Collection
    @pipelines = [] of Render::ShaderPipeline
    @relink = false
    # No buffer is free: a shader frame that is due cannot be drawn, and must
    # not keep `#timeout` at 0.
    @starved = false

    # :nodoc:
    def initialize(@surface : Surface, @font : Font, @padding : Int32)
      @fonts = load_fonts
      @surface.waker = -> { @waker.try &.call; nil }
    end

    # Returns the width of a cell in pixels.
    def cell_width : Int32
      @fonts.metrics.cell_width
    end

    # Returns the height of a cell in pixels.
    def cell_height : Int32
      @fonts.metrics.cell_height
    end

    # Calls *block*, from any thread, when `#update` has work to do.
    def on_wake(&block : ->) : Nil
      @waker = block
    end

    # Calls *block* with each file descriptor the surface watches and what
    # to wait for (nil: stop watching), now and on every change. Report
    # readiness with `#ready`.
    def on_watch(&block : Int32, Ready? ->) : Nil
      @surface.watcher = block
    end

    # Runs the surface's watch of file descriptor *fd*, which is ready for
    # *ready*; call `#update` afterwards.
    def ready(fd : Int32, ready : Ready) : Nil
      @surface.ready(fd, ready)
    end

    # Calls *block* with text for the clipboard.
    def on_copy(&block : String ->) : Nil
      @surface.copier = block
    end

    # Calls *block* when the surface wants the clipboard's text; answer
    # with `#paste`.
    def on_paste(&block : ->) : Nil
      @surface.paster = block
    end

    # Calls *block* with text for the primary selection
    # (`Surface#select`).
    def on_select(&block : String ->) : Nil
      @surface.selector = block
    end

    # Calls *block* when the surface wants the primary selection's text
    # (`Surface#paste_selection`); answer with `#paste`.
    def on_paste_selection(&block : ->) : Nil
      @surface.selection_paster = block
    end

    # Calls *block* with the text and file paths a drag carries out of the
    # surface (`Surface#start_drag`); the block starts the host's drag and
    # returns whether it did.
    def on_drag(&block : String?, Array(String) -> Bool) : Nil
      @surface.dragger = block
    end

    # Calls *block* with the MIME types and actions of a drag out of the
    # surface (`Surface#offer_drag`) and the callback for its updates; the
    # block starts the host's drag and returns whether it did.
    def on_offer_drag(&block : Array(String), DragAction, Proc(DragUpdate, Nil) -> Bool) : Nil
      @surface.drag_offerer = block
    end

    # Calls *accept* with what a drop would take (MIME type, nil none;
    # actions; preferred action), *read* to read the held drop as a MIME
    # type, answering through the callback, and *finish* with the action
    # that ended it. Feed drags with `#drag`, `#drag_leave` and
    # `#drop_offer`.
    def on_drop(accept : String?, DragAction, DragAction ->, read : String, Proc(Bytes?, Nil) -> Bool,
                finish : DragAction ->) : Nil
      @surface.drop_host = {accept, read, finish}
    end

    # Calls *block* when the surface wants an XDG activation token
    # (`Surface#request_activation_token`); answer each call with
    # `#activation_token`.
    def on_activation_token(&block : ->) : Nil
      @surface.activator = block
    end

    # Feeds the XDG activation token asked for by the surface, nil when the
    # host got none.
    def activation_token(token : String?) : Nil
      @surface.synchronize { @surface.activation_token(token) }
    end

    # Lets the surface share data of any type through the clipboard, or the
    # primary selection where the `Bool` is true: *write* takes data by MIME
    # type, *read* answers with the data of a type (nil: none) and *types* with
    # the types there are.
    #
    # Without it only text goes through `#on_copy`, `#on_select` and
    # `#on_read_clipboard`.
    def on_clipboard(write : Hash(String, Bytes), Bool ->, read : String, Bool, Proc(Bytes?, Nil) ->,
                     types : Bool, Proc(Array(String), Nil) ->) : Nil
      @surface.clipboard_host = ClipboardHost.new(write, read, types)
    end

    # Calls *block* when the surface wants the text on the clipboard
    # (`Surface#read_clipboard`); answer each call with `#clipboard_text`.
    def on_read_clipboard(&block : ->) : Nil
      @surface.clipboard_reader = block
    end

    # Feeds the clipboard text asked for by the surface, nil when the host
    # got none.
    def clipboard_text(text : String?) : Nil
      @surface.synchronize { @surface.clipboard_text(text) }
    end

    # Calls *block* when the surface asks for the user's attention
    # (`Surface#request_attention`).
    def on_attention(&block : ->) : Nil
      @surface.attention_host = block
    end

    # Calls *block* with the mouse pointer shape the surface wants, now and
    # on every change.
    def on_pointer(&block : PointerShape ->) : Nil
      @surface.pointer_watcher = block
    end

    # Calls *block* with the colors the mouse pointer should show in, nil for
    # its theme's, now and on every change.
    def on_pointer_colors(&block : PointerColors? ->) : Nil
      @surface.pointer_colors_watcher = block
    end

    # Returns the milliseconds until `#update` is due without a wake: 0
    # now, nil never.
    def timeout : Int32?
      deadline = @surface.synchronize { [@surface.deadline, shader_deadline].compact.min? }
      return unless deadline
      Math.max(0.0, deadline - Tesserula.now_ms).ceil.to_i
    end

    # Sets the target's size in device pixels and the device pixels per
    # logical pixel, which scales the font.
    def resize(width : Int32, height : Int32, scale : Float64 = @scale) : Nil
      @surface.synchronize do
        if scale != @scale
          @scale = scale
          reload_fonts
        end
        @width = Math.max(width, 0)
        @height = Math.max(height, 0)
        fit
      end
    end

    # Draws the surface through custom shaders, in order; none turns them off.
    #
    # Shaders that the driver refuses are logged, and the surface is drawn
    # without them.
    def shaders=(pipelines : Array(Render::ShaderPipeline)) : Array(Render::ShaderPipeline)
      @surface.synchronize do
        @pipelines = pipelines
        @relink = true
        inputs = pipelines.empty? ? nil : Render::ShaderInputs.new(pipelines, Tesserula.now_ms)
        inputs.try &.focus = @surface.active?
        @surface.shader_inputs = inputs
        @surface.invalidate
      end
      pipelines
    end

    # Sets the font and redraws everything.
    def font=(font : Font) : Font
      @surface.synchronize do
        @font = font
        reload_fonts
        fit
      end
      font
    end

    # Sets the pixels between the target's edge and the cells, refitting
    # the grid to the room left.
    def padding=(padding : Int32) : Int32
      @surface.synchronize do
        @padding = Math.max(padding, 0)
        fit
      end
      padding
    end

    # Returns whether keys go through the input method: the focused region's
    # `Region#input_method?`, true without one.
    def input_method? : Bool
      @surface.synchronize { @surface.focused.try(&.input_method?) != false }
    end

    # Returns the pixel rectangle of the cursor, for placing an input
    # method's window; nil when no region shows one.
    def cursor_rect : Rect?
      @surface.synchronize do
        return unless (r = @surface.focused) && (c = r.cursor)
        ox, oy = r.origin
        x = ox + c.x - r.scroll_x
        y = oy + c.y - r.scroll_y - r.shown_lift
        return unless 0 <= x < @surface.cols && 0 <= y + r.shown_lift < @surface.rows
        Rect.new(@padding + (x * cell_width).round.to_i, @padding + (y * cell_height).round.to_i, cell_width,
          cell_height)
      end
    end

    # Feeds a key press, repeat or release.
    def key(ev : KeyEvent) : Nil
      @surface.synchronize do
        shader_input
        @surface.key(ev)
      end
    end

    # Feeds text an input method committed.
    def text(text : String) : Nil
      @surface.synchronize do
        shader_input
        @surface.text(text)
      end
    end

    # Feeds the text an input method composes, *cursor* a byte offset.
    def preedit(text : String, cursor : Int32 = text.bytesize) : Nil
      @surface.synchronize { @surface.preedit(text, cursor) }
    end

    # Feeds the clipboard's or primary selection's text asked for by the
    # surface.
    def paste(text : String) : Nil
      @surface.synchronize do
        shader_input
        @surface.pasted(text)
      end
    end

    # Feeds pointer motion to *x*, *y*.
    def motion(x : Float64, y : Float64, mods : Mods = Mods::None) : Nil
      @surface.synchronize do
        x, y = mapped(x, y)
        shader_input(x, y)
        col, row, px, py = cell(x, y)
        @surface.motion(col, row, px, py, mods, x < 0 || y < 0 || x >= @width || y >= @height)
      end
    end

    # Feeds a press of *button* (1 left, 2 middle, 3 right) at *x*, *y*.
    def press(x : Float64, y : Float64, button : Int32, mods : Mods = Mods::None) : Nil
      @surface.synchronize do
        x, y = mapped(x, y)
        shader_input(x, y) { |i| i.press(button) }
        col, row, px, py = cell(x, y)
        @surface.press(col, row, px, py, button, mods)
      end
    end

    # Feeds a release of *button* at *x*, *y*.
    def release(x : Float64, y : Float64, button : Int32, mods : Mods = Mods::None) : Nil
      @surface.synchronize do
        x, y = mapped(x, y)
        shader_input(x, y) { |i| i.release(button) }
        col, row, px, py = cell(x, y)
        @surface.release(col, row, px, py, button, mods)
      end
    end

    # Feeds scrolling at *x*, *y* by *dx* columns and *dy* rows: *precise*
    # for a touchpad's pixels, *ended* for the event that ends its gesture,
    # *detail* what else the windowing system says of it.
    def scroll(x : Float64, y : Float64, dx : Float64, dy : Float64, mods : Mods = Mods::None, *,
               precise : Bool = false, ended : Bool = false, detail : ScrollDetail = ScrollDetail.new) : Nil
      @surface.synchronize do
        x, y = mapped(x, y)
        shader_input(x, y)
        col, row, px, py = cell(x, y)
        @surface.scroll(col, row, px, py, dx, dy, mods, precise, ended || detail.phase.ended?, detail)
      end
    end

    # Feeds files (their *paths*) or *text* dropped from another program at
    # *x*, *y*.
    def drop(x : Float64, y : Float64, paths : Array(String), text : String? = nil) : Nil
      @surface.synchronize do
        x, y = mapped(x, y)
        shader_input(x, y)
        col, row, px, py = cell(x, y)
        @surface.dropped(col, row, px, py, paths, text)
      end
    end

    # Feeds a drag of the MIME types *mimes*, allowing *actions*, entering
    # or moving over *x*, *y*.
    def drag(x : Float64, y : Float64, mimes : Array(String), actions : DragAction) : Nil
      @surface.synchronize do
        x, y = mapped(x, y)
        shader_input(x, y)
        col, row, px, py = cell(x, y)
        @surface.drag_over(col, row, px, py, mimes, actions)
      end
    end

    # Feeds the drag leaving the target.
    def drag_leave : Nil
      @surface.synchronize { @surface.drag_leave }
    end

    # Feeds a drop of *mimes* at *x*, *y*, before reading it; returns
    # whether a region keeps it to read through `#on_drop`. When it does
    # not, read the drop as files or text and feed it to `#drop`.
    def drop_offer(x : Float64, y : Float64, mimes : Array(String)) : Bool
      @surface.synchronize do
        col, row, px, py = cell(*mapped(x, y))
        @surface.drop_offered(col, row, px, py, mimes)
      end
    end

    # Feeds the pointer leaving the target.
    def leave : Nil
      @surface.synchronize do
        @surface.shader_inputs.try &.pointer = nil
        @surface.leave
      end
    end

    # Feeds whether the host's window has the keyboard focus.
    def active=(active : Bool) : Bool
      @surface.synchronize do
        @surface.shader_inputs.try &.focus = active
        @surface.active = active
      end
    end

    # Feeds whether the host's window is hidden, such as minimized or on
    # another workspace.
    def suspended=(suspended : Bool) : Bool
      @surface.synchronize { @surface.suspended = suspended }
    end

    # Feeds the size in device pixels of the screen showing the host's
    # window, nil when unknown.
    def screen_pixels=(size : {Int32, Int32}?) : {Int32, Int32}?
      @surface.synchronize { @surface.screen_pixels = size }
    end

    # Releases the fonts; GL resources go with `#close` of the subclass.
    protected def close_fonts : Nil
      @stale.each { |f| Render::Font::Cache.release(f) }
      @stale.clear
      Render::Font::Cache.release(@fonts)
    end

    # Draws a frame into *framebuffer*, rows bottom first, which holds the
    # frame drawn *age* frames ago (0: none), if the surface changed or
    # *force*; returns the rectangles it changed (nil: all) or nothing when
    # it drew nothing.
    protected def frame(framebuffer : UInt32, age : Int32, force : Bool = false) : {Array(Rect)?}?
      @surface.run_timers
      return if @width <= 0 || @height <= 0
      renderer = @renderer ||= begin
        @relink = !@pipelines.empty?
        Renderer.new(@fonts)
      end
      unless renderer.fonts.same?(@fonts)
        renderer.fonts = @fonts
        @stale.each { |f| Render::Font::Cache.release(f) }
        @stale.clear
      end
      renderer.resize(@width, @height, @padding, @scale)
      if @relink
        @relink = false
        renderer.shaders = @pipelines
      end
      inputs = @surface.shader_inputs
      if @surface.dirty?
        @surface.begin_frame
        renderer.build(@surface)
        shaders_due?(renderer, inputs)
        copy = renderer.present(framebuffer, @surface.theme, age, inputs)
        @surface.end_frame
      elsif force
        shaders_due?(renderer, inputs)
        copy = renderer.present(framebuffer, @surface.theme, age, inputs)
      elsif inputs && shaders_due?(renderer, inputs) && renderer.shadeable?
        renderer.shade(framebuffer, inputs)
        copy = nil
      else
        return
      end
      {Embed.rects(copy)}
    end

    # Returns *rects* as `Rect`s, nil for nil.
    protected def self.rects(rects : Array(Render::Rect)?) : Array(Rect)?
      rects.try &.map { |r| Rect.new(r.x, r.y, r.w, r.h) }
    end

    # Releases the GL resources, fonts and buffers. Needs the embed's GL
    # context where it has none of its own.
    abstract def close : Nil

    protected def close_renderer : Nil
      @renderer.try &.close
      @renderer = nil
    end

    protected def self.library : Render::LibFT::Library*
      @@library_lock.synchronize do
        @@library ||= begin
          ft = Pointer(Render::LibFT::Library).null
          raise Error.new("FreeType does not start") unless Render::LibFT.FT_Init_FreeType(pointerof(ft)) == 0
          ft
        end
      end
    end

    # Tells the shaders what the surface looks like now and hands them the
    # events since the last frame. True when they have a frame to draw.
    private def shaders_due?(renderer : Renderer, inputs : Render::ShaderInputs?) : Bool
      return false unless inputs && (chain = renderer.chain)
      now = Tesserula.now_ms
      theme = @surface.theme
      inputs.resize(@width, @height, @padding)
      inputs.colors(theme.background_rgba, theme.rgba(theme.foreground), theme.cursor_rgba)
      if r = cursor_rect
        inputs.cursor(r.x, r.y, r.width, r.height, now)
      end
      chain.advance(now, inputs.take(now))
    end

    private def shader_deadline : Float64?
      return if @starved || @surface.suspended?
      return unless (inputs = @surface.shader_inputs) && (chain = @renderer.try(&.chain))
      [inputs.deadline, chain.deadline].compact.min?
    end

    # Reports input from the keyboard or the pointer to the shaders.
    private def shader_input(x : Number? = nil, y : Number? = nil, & : Render::ShaderInputs ->) : Nil
      return unless inputs = @surface.shader_inputs
      inputs.activity(Tesserula.now_ms)
      inputs.pointer = {x.to_f64, y.to_f64} if x && y
      yield inputs
    end

    private def shader_input(x : Number? = nil, y : Number? = nil) : Nil
      shader_input(x, y) { }
    end

    # The place of the cells that the shaders show at *x*, *y*.
    private def mapped(x : Float64, y : Float64) : {Float64, Float64}
      (chain = @renderer.try(&.chain)) ? chain.map_pointer(x, y) : {x, y}
    end

    private def cell(x : Float64, y : Float64) : {Int32, Int32, Float64, Float64}
      fx = (x - @padding) / cell_width
      fy = (y - @padding) / cell_height
      col = fx.floor.to_i.clamp(0, Math.max(@surface.cols - 1, 0))
      row = fy.floor.to_i.clamp(0, Math.max(@surface.rows - 1, 0))
      {col, row, (fx - col).clamp(0.0, 1.0), (fy - row).clamp(0.0, 1.0)}
    end

    private def fit : Nil
      cols = Math.max((@width - 2 * @padding) // cell_width, 1)
      rows = Math.max((@height - 2 * @padding) // cell_height, 1)
      @surface.cell_pixels = {cell_width / @scale, cell_height / @scale}
      @surface.scale = @scale
      @surface.resize(cols, rows)
      @surface.invalidate
    end

    # :nodoc:
    # Returns the width and height in pixels of a cell of *font* at
    # *scale* device pixels per logical pixel.
    def self.cell_size(font : Font, scale : Float64 = 1.0) : {Int32, Int32}
      fonts = Render::Font::Cache.acquire(library, font.options, 0.0, scale)
      begin
        {fonts.metrics.cell_width, fonts.metrics.cell_height}
      ensure
        Render::Font::Cache.release(fonts)
      end
    end

    private def load_fonts : Render::Font::Collection
      Render::Font::Cache.acquire(Embed.library, @font.options, 0.0, @scale)
    end

    private def reload_fonts : Nil
      old = @fonts
      @fonts = load_fonts
      @renderer ? @stale << old : Render::Font::Cache.release(old)
    end
  end

  # Returns an error setting up fonts, GL or buffers.
  class Error < Exception
  end
end
