require "./grid"
require "fenestra"

module Tesserula
  # Shows a surface in a Wayland window through a `Grid::BufferEmbed`.
  #
  # The window, the embed and the surface's callbacks all run on a thread
  # of its own while `#run` runs; `Grid::Surface#update`, `#close`,
  # `#title=`, `#font=`, `#zoom=`, `#notify`, `#fullscreen=`, `#maximized=`,
  # `#minimize` and `#icon=` may be called from any thread.
  #
  # The windows of a process share one connection to the compositor, which only
  # one thread may use: make and run one `Window` per process.
  #
  # F12 saves a screenshot and Shift+F12 starts and stops a recording into
  # *captures*; so do `#screenshot`, `#record` and the environment
  # variables `FENESTRA_SCREENSHOT`, `FENESTRA_RECORD` and `FENESTRA_CLOSE`.
  #
  # A window adds the actions `window.fullscreen`, `window.maximize` and
  # `window.minimize` to its surface while it runs, with no keys; a docked
  # one adds `window.hide` when `#hideable?`, else none. Every window adds `window.zoom_in` (ctrl+= and
  # ctrl+plus), `window.zoom_out` (ctrl+-) and `window.zoom_reset`
  # (ctrl+0), binding each key that has no binding yet.
  # It stops drawing while the compositor reports it hidden, and drops its
  # padding while tiled against other windows.
  #
  # Layers that ask for it (`Grid::Layer#detach`) show in surfaces of
  # their own: overlays that are not modal as popups, which may reach past
  # the window's edge, and lifted videos as subsurfaces.
  #
  # ```
  # surface = Tesserula::Grid::Surface.new
  # Tesserula::Window.new(surface, title: "demo").run
  # ```
  class Window
    # Places a window against an edge of the screen, on a layer of the
    # desktop, as a panel or a drop-down terminal is.
    #
    # Needs a compositor with layer shell (sway, Hyprland, KDE Plasma,
    # niri and others; not GNOME): check `.supported?`.
    #
    # ```
    # bar = Tesserula::Window::Dock.new(:top, 1, exclusive: true)
    # drop_down = Tesserula::Window::Dock.new(:top, 20)
    # Tesserula::Window.new(surface, dock: drop_down).run
    # ```
    struct Dock
      # The screen edges a dock can stick to; it spans the whole edge.
      enum Edge
        Top
        Bottom
        Left
        Right
      end

      # The layers of the desktop, from bottom to top; windows sit between
      # `Bottom` and `Top`.
      enum Layer
        Background
        Bottom
        Top
        Overlay
      end

      # When a dock takes the keyboard.
      enum Keyboard
        # Never.
        None
        # Always while shown on `Layer::Top` or `Layer::Overlay`, keeping
        # it from other windows.
        Exclusive
        # When clicked, like a window.
        OnDemand
      end

      getter edge : Edge
      # Returns the dock's thickness in cells: rows on the top or bottom
      # edge, columns on the left or right one.
      getter size : Int32
      getter layer : Layer
      getter keyboard : Keyboard
      # Returns true when other windows keep off the dock's area, as they
      # do for a panel.
      getter? exclusive : Bool
      # Returns the gap, in logical pixels, between the dock and its edge.
      getter margin : Int32

      # Returns a dock on *edge*, *size* cells thick. Raises
      # `ArgumentError` when *size* is below 1 or *margin* below 0.
      def initialize(@edge : Edge = Edge::Top, @size : Int32 = 12, *, @layer : Layer = Layer::Top,
                     @keyboard : Keyboard = Keyboard::OnDemand, @exclusive : Bool = false,
                     @margin : Int32 = 0)
        raise ArgumentError.new("dock size must be at least 1, got #{size}") if size < 1
        raise ArgumentError.new("dock margin must not be negative, got #{margin}") if margin < 0
      end

      # Returns true when the compositor can show docks; false also when
      # no compositor answers.
      def self.supported? : Bool
        Fenestra::LayerSurface.supported?
      rescue Fenestra::Error
        false
      end

      # Returns true on the top or bottom edge.
      def horizontal? : Bool
        edge.top? || edge.bottom?
      end
    end

    # Keys that type no text, by name where both enums agree.
    private KEYS = begin
      keys = {
        Fenestra::Key::Enter         => Tesserula::Key::Return,
        Fenestra::Key::KeypadEnter   => Tesserula::Key::KPEnter,
        Fenestra::Key::Mute          => Tesserula::Key::MuteVolume,
        Fenestra::Key::VolumeDown    => Tesserula::Key::LowerVolume,
        Fenestra::Key::VolumeUp      => Tesserula::Key::RaiseVolume,
        Fenestra::Key::MediaPrevious => Tesserula::Key::MediaTrackPrevious,
        Fenestra::Key::MediaNext     => Tesserula::Key::MediaTrackNext,
      }
      Fenestra::Key.values.each do |key|
        next if keys.has_key?(key)
        if same = Tesserula::Key.parse?(key.to_s)
          keys[key] = same
        end
      end
      keys
    end

    # What each text key types on a US layout, by its place: a key event's
    # base layout key.
    private BASE = begin
      base = {
        Fenestra::Key::Space => ' ', Fenestra::Key::Apostrophe => '\'', Fenestra::Key::Comma => ',',
        Fenestra::Key::Minus => '-', Fenestra::Key::Period => '.', Fenestra::Key::Slash => '/',
        Fenestra::Key::Semicolon => ';', Fenestra::Key::Equal => '=', Fenestra::Key::LeftBracket => '[',
        Fenestra::Key::Backslash => '\\', Fenestra::Key::RightBracket => ']', Fenestra::Key::Grave => '`',
      }
      ('0'..'9').each { |c| base[Fenestra::Key.parse("Digit#{c}")] = c }
      ('a'..'z').each { |c| base[Fenestra::Key.parse(c.upcase.to_s)] = c }
      base.transform_values(&.ord.to_u32)
    end

    private MODS = {
      Fenestra::Mods::Shift    => Tesserula::Mods::Shift,
      Fenestra::Mods::Control  => Tesserula::Mods::Control,
      Fenestra::Mods::Alt      => Tesserula::Mods::Alt,
      Fenestra::Mods::Super    => Tesserula::Mods::Super,
      Fenestra::Mods::Hyper    => Tesserula::Mods::Hyper,
      Fenestra::Mods::CapsLock => Tesserula::Mods::CapsLock,
      Fenestra::Mods::NumLock  => Tesserula::Mods::NumLock,
    }

    # The smallest window a user can resize to, in cells.
    private MIN_CELLS = {12, 3}

    # The actions a window adds: name, title, description and what they do.
    private ACTIONS = {
      {"window.fullscreen", "Toggle fullscreen",
       "Makes the window fill its screen, or stops; `on` sets it instead of toggling",
       ->(w : Window, on : Bool?) { w.fullscreen = on.nil? ? !w.fullscreen? : on; nil }},
      {"window.maximize", "Toggle maximized",
       "Maximizes the window, or restores it; `on` sets it instead of toggling",
       ->(w : Window, on : Bool?) { w.maximized = on.nil? ? !w.maximized? : on; nil }},
      {"window.minimize", "Minimize", "Hides the window until the user brings it back",
       ->(w : Window, on : Bool?) { w.minimize }},
    }

    # The zoom actions: name, title, description, keys and the points each
    # adds, nil to reset.
    private ZOOM_ACTIONS = {
      {"window.zoom_in", "Zoom in", "Makes the font a point larger", {"ctrl+=", "ctrl+plus"}, 1.0},
      {"window.zoom_out", "Zoom out", "Makes the font a point smaller", {"ctrl+-", nil}, -1.0},
      {"window.zoom_reset", "Reset zoom", "Gives the font its own size again", {"ctrl+0", nil}, nil},
    }

    # The action a hideable dock adds (`#hideable=`).
    private HIDE_ACTION = "window.hide"

    # Returns the names of the actions a window adds while it runs.
    def self.action_names : Array(String)
      ACTIONS.map(&.[0]).to_a + ZOOM_ACTIONS.map(&.[0]).to_a + [HIDE_ACTION]
    end

    # Returns true when the dock adds the action `window.hide`.
    getter? hideable = false

    # Makes a dock add the action `window.hide` while it runs, for a host
    # that shows it again (`#toggle`, `#hidden=`), such as a quick
    # terminal; set it before `#run`. Windows that are not docked ignore
    # it.
    setter hideable : Bool

    @native : Fenestra::Window | Fenestra::LayerSurface
    @dock : Dock?
    @embed : Grid::BufferEmbed? = nil
    @shaders = [] of Render::ShaderPipeline
    @new_shaders : Array(Render::ShaderPipeline)? = nil
    @closed = Atomic(Bool).new(false)
    @main : Target? = nil
    @aparts = {} of Grid::Layer => Apart

    private Log = ::Log.for("tesserula.window")

    # A surface showing frames of the embed: the window, or a layer shown
    # apart. It imports each buffer once and gives its frames back.
    private class Target
      getter native : Fenestra::Surface
      @cache = {} of UInt64 => Fenestra::Dmabuf
      @pending = {} of UInt64 => Grid::BufferEmbed::Frame

      def initialize(@native : Fenestra::Surface, @embed : Grid::BufferEmbed)
      end

      def show(frame : Grid::BufferEmbed::Frame) : Nil
        unless @native.dmabuf?
          # Compositors without dma-bufs get a copy.
          @native.blit(@embed.pixels(frame), frame.width, frame.height)
          @embed.recycle(frame)
          return
        end
        id = frame.buffer.id
        buffer = @cache[id]? || begin
          # Buffers of another size are gone from the embed.
          @cache.reject! do |k, b|
            next false if @pending.has_key?(k) || {b.width, b.height} == {frame.width, frame.height}
            b.close
            true
          end
          planes = frame.planes.map { |p| Fenestra::Dmabuf::Plane.new(p.fd, p.offset, p.stride) }
          @cache[id] = Fenestra::Dmabuf.new(frame.width, frame.height, frame.fourcc, planes, frame.modifier)
        end
        @pending[id] = frame
        @native.present(buffer) { @embed.recycle(frame) if @pending.delete(id) }
      end

      def close : Nil
        @native.close
        @pending.each_value { |f| @embed.recycle(f) }
        @pending.clear
        @cache.each_value(&.close)
        @cache.clear
      end
    end

    # A layer shown apart (`Grid::BufferEmbed::Apart`) and its surface.
    private class Apart
      getter target : Target
      getter spec : Grid::BufferEmbed::Apart

      def initialize(@target : Target, @spec : Grid::BufferEmbed::Apart)
      end

      def spec=(@spec : Grid::BufferEmbed::Apart)
      end
    end

    # Where a popup goes, in logical pixels: arguments of
    # `Fenestra::Popup.new` and `#reposition`.
    private record Placement, rect : {Int32, Int32, Int32, Int32}, width : Int32, height : Int32,
      anchor : Fenestra::Popup::Anchor, gravity : Fenestra::Popup::Anchor,
      adjust : Fenestra::Popup::Adjust, offset : {Int32, Int32}
    # The text of the key event just fed, to drop the `TextEvent` that
    # follows it.
    @typed : String? = nil
    @drag_update : Proc(Grid::DragUpdate, Nil)? = nil
    @title : String
    # A title set by `#title=` that the window does not show yet; `#run`
    # gives it to the compositor on its own thread.
    @new_title : String? = nil
    # A font set by `#font=` or `#zoom=` that the cells do not use yet.
    @new_font : Grid::Font? = nil
    # Padding set by `#padding=` that the window does not use yet.
    @new_padding : Int32? = nil
    @blur : Bool
    # A blur set by `#blur=` that the compositor was not asked for yet.
    @new_blur : Bool? = nil
    # Whether `#hidden=` took the dock off the screen, and the change
    # `#run` has yet to make.
    @hidden = false
    @new_hidden : Bool? = nil
    @off_screen = false
    # The desktop's settings, for the color scheme; nil without them.
    @portal : Fenestra::Portal? = nil
    @scheme_handlers = [] of Proc(Bool?, Nil)
    @zoom = 0.0
    @focused = false
    # Changes asked from any thread that `#run` makes on its own.
    @requests = [] of Proc(Fenestra::Window, Nil)
    @lock = Mutex.new
    # The thread `#run` is on, and what other threads left for it to do.
    @thread : Thread? = nil
    @tasks = [] of Proc(Nil)
    @pointer_images = PointerImages.new
    @pointer_shape = PointerShape::Default
    @pointer_colors : Grid::PointerColors? = nil
    @suspended = false
    @tiled = false
    # Whether the input method is on, as last told the compositor.
    @text_input = true
    # The minimum size or dock thickness last asked for, in logical pixels.
    @extent = {0, 0}

    # Opens the window; raises `Fenestra::Error` without a Wayland
    # compositor, or with *dock* when the compositor has no layer shell
    # (`Dock.supported?`), and `ArgumentError` when *screenshot_key* or
    # *record_key* is not a key combination such as `"shift+f12"` (nil turns
    # one off).
    #
    # *title* is the window's first title; `#title=` changes it.
    # *blur* asks the compositor to blur what shows through the background,
    # when the surface's `Theme#opacity` is below 1.0. *dock* shows the
    # surface on an edge of the screen instead, ignoring *width*, *height*
    # and *title*. *cells*, columns and rows, sizes the window to hold that
    # many cells of *font* inside *padding*, in place of *width* and
    # *height*. *app_id* is the Wayland app id (window class) desktops and
    # compositors know the window by.
    def initialize(@surface : Grid::Surface, *, @title : String = "tesserula", width : Int32 = 960,
                   height : Int32 = 600, @font : Grid::Font = Grid::Font.new, @padding : Int32 = 4,
                   captures : String = ".", screenshot_key : String? = "f12",
                   record_key : String? = "shift+f12", blur : Bool = false, @dock : Dock? = nil,
                   cells : {Int32, Int32}? = nil, @app_id : String = "tesserula")
      if cells
        cw, ch = Grid::Embed.cell_size(@font)
        width = cw * Math.max(cells[0], MIN_CELLS[0]) + 2 * @padding
        height = ch * Math.max(cells[1], MIN_CELLS[1]) + 2 * @padding
      end
      @native = if dock = @dock
                  dock_surface(dock)
                else
                  Fenestra::Window.new(@title, width, height, app_id: @app_id)
                end
      @blur = blur
      @native.blur = blur
      @native.captures = captures
      @native.screenshot_key = screenshot_key.try { |k| Fenestra::Combo.parse(k) }
      @native.record_key = record_key.try { |k| Fenestra::Combo.parse(k) }
      @portal = Fenestra::Portal.open
      watch_portal
    end

    getter dock : Dock?

    # Returns whether the desktop prefers a dark color scheme: false for
    # light and for no preference, nil while it is not known or without
    # the desktop portal.
    def dark? : Bool?
      @portal.try(&.color_scheme).try(&.dark?)
    end

    # Calls *block* with `#dark?` each time the desktop's color scheme
    # changes, on the thread the window runs on.
    def on_color_scheme(&block : Bool? ->) : Nil
      @scheme_handlers << block
    end

    private def watch_portal : Nil
      portal = @portal || return
      fd = portal.fd
      @surface.watch(fd) do
        if portal.receive
          dark = dark?
          @scheme_handlers.each &.call(dark)
        end
        @surface.unwatch(fd) if portal.closed?
      end
    end

    private def close_portal : Nil
      portal = @portal || return
      @surface.synchronize { @surface.unwatch(portal.fd) } unless portal.closed?
      portal.close
      @portal = nil
    end

    # Shows the surface until the window closes; raises `Grid::Error` when the
    # embed does not start.
    #
    # The window runs on a thread of its own, where the surface's callbacks
    # run too; fibers they spawn run in the default execution context. The
    # calling fiber waits, so other fibers (signal handlers among them) keep
    # running meanwhile.
    def run : Nil
      # A GL context works only on the thread it is current on, and the
      # default context moves a fiber to another thread after a blocking
      # syscall (`File.open`, `flock`): an isolated context keeps the loop on
      # one thread.
      error = nil
      context = Fiber::ExecutionContext::Isolated.new("tesserula-window") do
        show
      rescue ex
        error = ex
      end
      context.wait
      error.try { |e| raise e }
    end

    private def show : Nil
      @thread = Thread.current
      embed = Grid::BufferEmbed.new(@surface, @lock.synchronize { zoomed }, @padding)
      @embed = embed
      embed.shaders = shaders unless shaders.empty?
      @main = Target.new(@native, embed)
      hook(embed)
      @surface.synchronize { @surface.detachable = Grid::Detach::Popup | Grid::Detach::Subsurface }
      add_actions
      @native.text_input = @text_input = true
      embed.resize(@native.pixel_width, @native.pixel_height, @native.scale)
      fit_extent(embed)
      until @closed.get || @native.should_close?
        @native.each_event { |event| feed(embed, event) }
        @aparts.each do |layer, apart|
          apart.target.native.each_event { |event| feed_apart(embed, layer, apart, event) }
        end
        apply_requests
        run_tasks
        if @suspended || @off_screen
          @surface.synchronize { @surface.run_timers }
        else
          embed.update
          place_text_cursor(embed)
          input_method = embed.input_method?
          @native.text_input = @text_input = input_method unless input_method == @text_input
        end
        break if @closed.get || @native.should_close?
        @native.wait_events(wait(embed))
      end
    ensure
      remove_actions
      @surface.synchronize { @surface.detachable = Grid::Detach::None }
      @aparts.each_value(&.target.close)
      @aparts.clear
      if main = @main
        main.close
      else
        @native.close
      end
      @main = nil
      embed.try &.close
      close_portal
      forget_notes
    end

    # Closes the window; any thread may call it.
    def close : Nil
      @closed.set(true)
      @native.wake
    end

    # Returns the window's title: the last one given to `#title=` or the
    # constructor.
    def title : String
      @lock.synchronize { @title }
    end

    # Sets the window's title, which the compositor shows in its title bar
    # and task switcher; any thread may call it. The window shows it on its
    # next turn through `#run`, at once when the window waits. A dock
    # shows none.
    #
    # ```
    # view.on_title { |text| window.title = text.empty? ? "shell" : text }
    # ```
    def title=(title : String) : String
      @lock.synchronize do
        return title if title == @title
        @title = title
        @new_title = title
      end
      @native.wake
      title
    end

    # Returns the Wayland app id desktops and compositors know the window by.
    def app_id : String
      @lock.synchronize { @app_id }
    end

    # Sets the Wayland app id, which notifications also go by; any thread may
    # call it. A dock keeps its own.
    def app_id=(app_id : String) : String
      @lock.synchronize do
        return app_id if app_id == @app_id
        @app_id = app_id
      end
      request(&.app_id=(app_id))
      app_id
    end

    # Whether text selected in the window becomes the primary selection
    # and the middle button pastes it (`Grid::Surface#select`,
    # `Grid::Surface#paste_selection`); true by default. Any thread may set
    # it.
    property? primary_selection = true

    # Returns the font the cells are drawn in: the last one given to
    # `#font=` or the constructor.
    def font : Grid::Font
      @lock.synchronize { @font }
    end

    # Sets the font the cells are drawn in and resets `#zoom`; any thread
    # may call it. Setting the font it has does nothing. The window keeps
    # its size in pixels, so the surface gains or loses cells.
    #
    # ```
    # host.on_reload { |config| window.font = config.appearance.font }
    # ```
    def font=(font : Grid::Font) : Grid::Font
      @lock.synchronize do
        return font if font == @font
        @font = font
        @zoom = 0.0
        @new_font = zoomed
      end
      @native.wake
      font
    end

    # Returns the pixels between the window's edges and the cells.
    def padding : Int32
      @lock.synchronize { @padding }
    end

    # Sets the pixels between the window's edges and the cells; any thread
    # may call it. A tiled window keeps none.
    def padding=(padding : Int32) : Int32
      padding = Math.max(padding, 0)
      @lock.synchronize do
        return padding if padding == @padding
        @padding = padding
        @new_padding = padding
      end
      @native.wake
      padding
    end

    # Returns whether the window asks the compositor to blur what shows
    # through its background.
    def blur? : Bool
      @lock.synchronize { @blur }
    end

    # Draws the window through custom shaders, in order; none turns them off.
    #
    # ```
    # window.shaders = [Tesserula::Render::ShaderPipeline.load("snow")]
    # ```
    def shaders=(shaders : Array(Render::ShaderPipeline)) : Array(Render::ShaderPipeline)
      @lock.synchronize do
        @shaders = shaders
        @new_shaders = shaders
      end
      @native.wake
      shaders
    end

    # Returns the custom shaders the window is drawn through.
    def shaders : Array(Render::ShaderPipeline)
      @lock.synchronize { @shaders }
    end

    # Asks the compositor to blur what shows through the background while
    # the surface's `Theme#opacity` is below 1.0, or to stop; any thread
    # may call it. A compositor without blur ignores it.
    def blur=(blur : Bool) : Bool
      @lock.synchronize do
        return blur if blur == @blur
        @blur = blur
        @new_blur = blur
      end
      @native.wake
      blur
    end

    # Returns the points the zoom actions add to `#font`'s size.
    def zoom : Float64
      @lock.synchronize { @zoom }
    end

    # Draws the cells *points* larger than `#font` (smaller when negative),
    # keeping the size from 1 to 200 points; any thread may call it.
    def zoom=(points : Float64) : Float64
      @lock.synchronize do
        points = points.clamp(1.0 - @font.size, 200.0 - @font.size)
        return points if points == @zoom
        @zoom = points
        @new_font = zoomed
      end
      @native.wake
      points
    end

    # Returns `#font` grown by `#zoom`; the caller holds the lock.
    private def zoomed : Grid::Font
      @zoom == 0.0 ? @font : @font.copy_with(size: @font.size + @zoom)
    end

    # Returns true while the window has the keyboard focus.
    def focused? : Bool
      @focused
    end

    # Shows *body* under *title* as a desktop notification unless the
    # window has the keyboard focus; any thread may call it. It runs
    # `notify-send` (libnotify), and does nothing without it.
    #
    # ```
    # view.on_notify { |title, body| window.notify(title, body) }
    # ```
    def notify(title : String, body : String) : Nil
      return if @focused
      summary, text = title.empty? ? {body, ""} : {title, body}
      Window.launch("notify-send", ["--app-name=#{@app_id}", "--icon=#{@app_id}", "--", summary, text])
    end

    # Opens *uri* in the desktop's application for it, through `xdg-open`.
    # Returns false, opening nothing, when *uri* has no scheme or
    # `xdg-open` cannot run.
    #
    # ```
    # view.on_link { |uri| Tesserula::Window.open(uri) }
    # ```
    def self.open(uri : String) : Bool
      return false unless uri =~ /\A[a-zA-Z][a-zA-Z0-9+.\-]*:/
      launch("xdg-open", [uri])
    end

    # Starts *command* with *args* and reaps it in a fiber; returns false
    # when it cannot start.
    protected def self.launch(command : String, args : Array(String)) : Bool
      process = Process.new(command, args, input: :close, output: :close, error: :close)
      spawn { process.wait }
      true
    rescue ex : IO::Error | File::Error
      Log.warn { "cannot run #{command}: #{ex.message}" }
      false
    end

    # Returns true while the window fills its screen, as the compositor
    # last reported.
    def fullscreen? : Bool
      @native.as?(Fenestra::Window).try(&.fullscreen?) || false
    end

    # Asks the compositor to make the window fill its screen, or to stop;
    # any thread may call it. A dock ignores it.
    def fullscreen=(fullscreen : Bool) : Bool
      request { |w| w.fullscreen = fullscreen }
      fullscreen
    end

    # Returns true while the window is maximized, as the compositor last
    # reported.
    def maximized? : Bool
      @native.as?(Fenestra::Window).try(&.maximized?) || false
    end

    # Asks the compositor to maximize the window, or to restore it; any
    # thread may call it. A dock ignores it.
    def maximized=(maximized : Bool) : Bool
      request { |w| w.maximized = maximized }
      maximized
    end

    # Asks the compositor to hide the window until the user brings it
    # back; any thread may call it. A dock ignores it.
    def minimize : Nil
      request(&.minimize)
    end

    # Sets the window's icon to the icon theme's *name*, or back to the one
    # of the app id's `.desktop` file when nil; any thread may call it.
    # Compositors without window icons and docks ignore it.
    def icon=(name : String?) : String?
      request { |w| w.icon = name }
      name
    end

    # Returns true while `#hidden=` keeps the dock off the screen.
    def hidden? : Bool
      @lock.synchronize { @hidden }
    end

    # Takes a dock off the screen, or puts it back; any thread may call
    # it. Its programs run on meanwhile and it draws nothing. A window
    # that is not docked ignores it.
    def hidden=(hidden : Bool) : Bool
      @lock.synchronize do
        return hidden if hidden == @hidden
        @hidden = hidden
        @new_hidden = hidden
      end
      @native.wake
      hidden
    end

    # Hides a shown dock and shows a hidden one; any thread may call it,
    # a signal handler too.
    def toggle : Nil
      @lock.synchronize do
        @hidden = !@hidden
        @new_hidden = @hidden
      end
      @native.wake
    end

    # Returns true while the compositor reports the window hidden, such as
    # on another workspace; it draws nothing then.
    def suspended? : Bool
      @suspended
    end

    # Saves the window's picture as a PNG at *path*.
    def screenshot(path : String) : Nil
      @native.screenshot(path)
    end

    # Records the window as an animated GIF at *path* until `#stop` or the
    # close.
    def record(path : String) : Nil
      @native.record(path)
    end

    # Ends the recording `#record` started.
    def stop : Nil
      @native.stop
    end

    def recording? : Bool
      @native.recording?
    end

    # Opens the layer surface of *dock*, as thick as a guess at its cells
    # until `#fit_extent` knows them.
    private def dock_surface(dock : Dock) : Fenestra::LayerSurface
      thick = (dock.size * @font.size * (dock.horizontal? ? 2.0 : 1.0)).ceil.to_i + 2 * @padding
      width, height = dock.horizontal? ? {0, thick} : {thick, 0}
      m = dock.margin
      top, right, bottom, left = Fenestra::Edges::Top, Fenestra::Edges::Right, Fenestra::Edges::Bottom, Fenestra::Edges::Left
      anchor, margin = case dock.edge
                       in .top?    then {top | left | right, {m, 0, 0, 0}}
                       in .right?  then {right | top | bottom, {0, m, 0, 0}}
                       in .bottom? then {bottom | left | right, {0, 0, m, 0}}
                       in .left?   then {left | top | bottom, {0, 0, 0, m}}
                       end
      layer = case dock.layer
              in .background? then Fenestra::LayerSurface::Layer::Background
              in .bottom?     then Fenestra::LayerSurface::Layer::Bottom
              in .top?        then Fenestra::LayerSurface::Layer::Top
              in .overlay?    then Fenestra::LayerSurface::Layer::Overlay
              end
      keyboard = case dock.keyboard
                 in .none?      then Fenestra::LayerSurface::Keyboard::None
                 in .exclusive? then Fenestra::LayerSurface::Keyboard::Exclusive
                 in .on_demand? then Fenestra::LayerSurface::Keyboard::OnDemand
                 end
      Fenestra::LayerSurface.new(width, height, layer: layer, anchor: anchor,
        exclusive_zone: dock.exclusive? ? thick : 0, margin: margin, keyboard: keyboard, namespace: @app_id)
    end

    # Connects the embed's callbacks to the window.
    private def hook(embed : Grid::BufferEmbed) : Nil
      native = @native
      embed.on_wake { native.wake }
      embed.on_frame { |frame| show(frame) }
      embed.on_apart { |list| place_apart(embed, list) }
      embed.on_copy { |text| here { native.clipboard = text } }
      embed.on_paste { here { native.clipboard.try { |text| embed.paste(text) } } }
      embed.on_read_clipboard { here { embed.clipboard_text(native.clipboard) } }
      embed.on_select { |text| here { native.primary_selection = text if @primary_selection } }
      embed.on_clipboard(
        ->(data : Hash(String, Bytes), primary : Bool) {
          here do
            if !primary
              native.set_clipboard(data)
            elsif @primary_selection
              native.set_primary_selection(data)
            end
          end
        },
        ->(mime : String, primary : Bool, reply : Bytes? -> Nil) {
          here { reply.call(primary ? native.primary_selection(mime) : native.clipboard(mime)) }
        },
        ->(primary : Bool, reply : Array(String) -> Nil) {
          here { reply.call(primary ? native.primary_selection_mimes : native.clipboard_mimes) }
        })
      embed.on_paste_selection do
        next unless @primary_selection
        here { native.primary_selection.try { |text| embed.paste(text) unless text.empty? } }
      end
      embed.on_drag { |text, paths| native.start_drag(text, paths) }
      embed.on_offer_drag do |mimes, actions, update|
        @drag_update = update
        native.offer_drag(mimes, Fenestra::DragAction.new(actions.value))
      end
      embed.on_drop(
        ->(mime : String?, actions : Grid::DragAction, preferred : Grid::DragAction) {
          native.accept_drag(mime, Fenestra::DragAction.new(actions.value),
            Fenestra::DragAction.new(preferred.value))
        },
        ->(mime : String, block : Bytes? -> Nil) { native.read_drop(mime) { |bytes| block.call(bytes) } },
        ->(action : Grid::DragAction) { native.finish_drop(Fenestra::DragAction.new(action.value)) })
      native.hold_drops = true
      embed.on_activation_token { here { native.request_activation_token { |token| embed.activation_token(token) } } }
      embed.on_attention { here { native.request_attention } }
      embed.on_pointer do |shape|
        here { @pointer_shape = shape; show_pointer }
      end
      embed.on_pointer_colors do |colors|
        here { @pointer_colors = colors; show_pointer }
      end
      embed.on_watch do |fd, ready|
        if ready
          native.watch(fd, Fenestra::Ready.new(ready.value)) do |got|
            embed.ready(fd, Grid::Ready.new(got.value))
          end
        else
          native.unwatch(fd)
        end
      end
    end

    # Runs the block on the thread of `#run`, the only one that may talk to the
    # compositor: at once when called there, else on its next turn. Terminals
    # and surfaces may be used from any thread through `Grid::Surface#update`.
    private def here(&block : ->) : Nil
      return block.call if Thread.current.same?(@thread)
      @lock.synchronize { @tasks << block }
      @native.wake
    end

    private def run_tasks : Nil
      tasks = @lock.synchronize { @tasks.dup.tap { @tasks.clear } }
      tasks.each &.call
    end

    private def show_pointer : Nil
      show_pointer(@native)
      @aparts.each_value { |apart| show_pointer(apart.target.native) }
    end

    # Shows the pointer the surface wants over *native*, in the theme's colors
    # when it lacks the shape.
    private def show_pointer(native : Fenestra::Surface) : Nil
      if image = @pointer_colors.try { |colors| @pointer_images[@pointer_shape, colors] }
        native.cursor_image(image.rgba, image.width, image.height, image.hot_x, image.hot_y)
      else
        native.cursor = Fenestra::Cursor.parse(@pointer_shape.to_s)
      end
    end

    private def add_actions : Nil
      ZOOM_ACTIONS.each do |name, title, description, keys, step|
        @surface.action(name, description, title: title, category: "Window", args: {} of String => String,
          repeats: true) { step ? (self.zoom = zoom + step) : (self.zoom = 0.0); nil }
        keys.each { |key| key.try { |k| @surface.bind_default(k, name) } }
      end
      if @dock
        if @hideable
          @surface.action(HIDE_ACTION, "Takes the dock off the screen until it is shown again",
            title: "Hide", category: "Window", args: {} of String => String) { self.hidden = true; nil }
        end
        return
      end
      ACTIONS.each do |name, title, description, run|
        @surface.action(name, description, title: title, category: "Window",
          args: {"on" => "boolean?"}) { |c| run.call(self, c["on"].as?(Bool)) }
      end
    end

    private def remove_actions : Nil
      ZOOM_ACTIONS.each do |name, _, _, keys, _|
        @surface.remove_action(name)
        keys.each { |key| key.try { |k| @surface.unbind(k, name) } }
      end
      names = @dock ? {HIDE_ACTION} : ACTIONS.map(&.[0])
      names.each { |name| @surface.remove_action(name) }
    end

    # Queues a change to the toplevel for `#run`'s thread; docks have none.
    private def request(&block : Fenestra::Window -> Nil) : Nil
      return unless @native.is_a?(Fenestra::Window)
      @lock.synchronize { @requests << block }
      @native.wake
    end

    # Makes the changes `#title=`, `#font=`, `#padding=`, `#blur=` and
    # `#request` queued.
    private def apply_requests : Nil
      title, font, padding, blur, shaders, hidden, requests = @lock.synchronize do
        queued = @requests
        @requests = [] of Proc(Fenestra::Window, Nil) unless queued.empty?
        title, font, padding, blur = @new_title, @new_font, @new_padding, @new_blur
        shaders, hidden = @new_shaders, @new_hidden
        @new_title = @new_font = nil
        @new_padding = nil
        @new_blur = nil
        @new_shaders = nil
        @new_hidden = nil
        {title, font, padding, blur, shaders, hidden, queued}
      end
      @native.blur = blur unless blur.nil?
      hide(hidden) unless hidden.nil?
      if embed = @embed
        embed.font = font if font
        embed.shaders = shaders if shaders
        embed.padding = padding unless padding.nil? || @tiled
        fit_extent(embed) if font || padding
      end
      return unless window = @native.as?(Fenestra::Window)
      window.title = title if title
      requests.each &.call(window)
    end

    # Takes a dock off the screen or puts it back, drawing it whole again.
    private def hide(hidden : Bool) : Nil
      return unless native = @native.as?(Fenestra::LayerSurface)
      return if hidden == @off_screen
      @off_screen = hidden
      hidden ? native.hide : native.show
      return unless embed = @embed
      embed.suspended = @suspended || hidden
      embed.active = false if hidden
      embed.redraw unless hidden
    end

    # Fits the window's limits to the cells: a window's smallest size, a
    # dock's thickness.
    private def fit_extent(embed : Grid::BufferEmbed) : Nil
      scale = @native.scale
      pad = 2 * embed.padding
      if native = @native.as?(Fenestra::Window)
        extent = {((embed.cell_width * MIN_CELLS[0] + pad) / scale).ceil.to_i,
                  ((embed.cell_height * MIN_CELLS[1] + pad) / scale).ceil.to_i}
        return if extent == @extent
        @extent = extent
        native.min_size(*extent)
      elsif (native = @native.as?(Fenestra::LayerSurface)) && (dock = @dock)
        cell = dock.horizontal? ? embed.cell_height : embed.cell_width
        thick = ((cell * dock.size + pad) / scale).ceil.to_i
        return if thick == @extent[0]
        @extent = {thick, thick}
        dock.horizontal? ? native.resize(0, thick) : native.resize(thick, 0)
        native.exclusive_zone = thick if dock.exclusive?
      end
    end

    # Returns how long `#run` may wait for events: until the surface needs
    # a frame, or until its next timer while the window is hidden.
    private def wait(embed : Grid::BufferEmbed) : Time::Span?
      return embed.timeout.try(&.milliseconds) unless @suspended || @off_screen
      @surface.synchronize { @surface.timer_due }.try { |due| Math.max(0.0, due - Tesserula.now_ms).milliseconds }
    end

    private def feed(embed : Grid::BufferEmbed, event : Fenestra::Event) : Nil
      scale = @native.scale
      case event
      when Fenestra::KeyEvent
        embed.key(key_event(event))
      when Fenestra::TextEvent
        if @typed == event.text
          @typed = nil
        else
          embed.text(event.text)
        end
      when Fenestra::PreeditEvent
        embed.preedit(event.text, event.cursor_begin.clamp(0, event.text.bytesize))
      when Fenestra::MousePressEvent, Fenestra::MouseReleaseEvent, Fenestra::MouseMotionEvent,
           Fenestra::MouseLeaveEvent, Fenestra::ScrollEvent
        pointer(embed, event, 0, 0)
      when Fenestra::DragEvent
        if event.phase.leave?
          embed.drag_leave
        else
          embed.drag(event.x * scale, event.y * scale, event.mimes, Grid::DragAction.new(event.actions.value))
        end
      when Fenestra::DropEvent
        if !event.held
          embed.drop(event.x * scale, event.y * scale, event.paths, event.text)
        elsif !embed.drop_offer(event.x * scale, event.y * scale, event.mimes)
          @native.take_drop
        end
      when Fenestra::DragSourceEvent
        return unless update = @drag_update
        request = event.request.try do |r|
          Grid::DragRequest.new(r.mime) { |bytes| bytes ? r.reply(bytes) : r.fail }
        end
        status = case event.status
                 in .target?    then Grid::DragStatus::Target
                 in .action?    then Grid::DragStatus::Action
                 in .dropped?   then Grid::DragStatus::Dropped
                 in .request?   then Grid::DragStatus::Request
                 in .finished?  then Grid::DragStatus::Finished
                 in .cancelled? then Grid::DragStatus::Cancelled
                 end
        update.call(Grid::DragUpdate.new(status, event.mime,
          Grid::DragAction.new(event.action.value), request))
        @drag_update = nil if event.status.finished? || event.status.cancelled?
      when Fenestra::FocusEvent
        @focused = event.focused?
        embed.active = event.focused?
        embed.screen_pixels = screen_pixels
      when Fenestra::StateEvent
        @suspended = event.suspended?
        embed.suspended = @suspended || @off_screen
        embed.screen_pixels = screen_pixels
        tiled = !event.tiled.none?
        if tiled != @tiled
          @tiled = tiled
          embed.padding = tiled ? 0 : padding
          fit_extent(embed)
        end
      when Fenestra::ResizeEvent
        embed.resize(event.pixel_width, event.pixel_height, event.scale)
        embed.screen_pixels = screen_pixels
        fit_extent(embed)
      end
    end

    # Returns the size in device pixels of the screen the window entered
    # last, nil before it shows on one or when the screen reports no mode.
    private def screen_pixels : {Int32, Int32}?
      return unless o = @native.outputs.last?
      {o.pixel_width, o.pixel_height} if o.pixel_width > 0 && o.pixel_height > 0
    end

    # Converts a key event, keeping the text it types, which the window
    # also sends as a `TextEvent`.
    private def key_event(event : Fenestra::KeyEvent) : Tesserula::KeyEvent
      mods = mods(event.mods)
      action = case event.action
               in .press?   then Tesserula::KeyAction::Press
               in .repeat?  then Tesserula::KeyAction::Repeat
               in .release? then Tesserula::KeyAction::Release
               end
      if key = KEYS[event.key]?
        return Tesserula::KeyEvent.new(key: key, mods: mods, action: action)
      end
      char = keysym_char(event.keysym) || event.text.try(&.[0]?)
      code = char.try(&.downcase.ord.to_u32) || 0_u32
      shifted = event.mods.shift? && char ? char.ord.to_u32 : 0_u32
      held = event.mods & (Fenestra::Mods::Control | Fenestra::Mods::Alt | Fenestra::Mods::Super)
      text = ""
      if (typed = event.text) && held.none? && !event.action.release?
        text = typed
        @typed = typed
      end
      Tesserula::KeyEvent.new(code: code, mods: mods, action: action, text: text, shifted: shifted,
        base: BASE[event.physical]? || 0_u32)
    end

    # Returns the character of an XKB keysym that stands for one.
    private def keysym_char(sym : UInt32) : Char?
      code = if 0x20 <= sym <= 0x7e || 0xa0 <= sym <= 0xff
               sym
             elsif 0x01000100 <= sym <= 0x0110ffff
               sym - 0x01000000
             end
      code.try(&.to_i.chr)
    end

    private def mods(mods : Fenestra::Mods) : Tesserula::Mods
      result = Tesserula::Mods::None
      MODS.each { |from, to| result |= to if mods.includes?(from) }
      result
    end

    # Shows *frame*, handing it back to the embed once the compositor is
    # done with it.
    private def show(frame : Grid::BufferEmbed::Frame) : Nil
      target = frame.layer.try { |l| @aparts[l]?.try(&.target) } || (@main unless frame.layer)
      if target
        target.show(frame)
      else
        @embed.try &.recycle(frame)
      end
    end

    # Feeds a pointer *event* of a surface whose top left is *x*, *y*
    # pixels from the window's.
    private def pointer(embed : Grid::BufferEmbed, event : Fenestra::Event, x : Int32, y : Int32) : Nil
      scale = @native.scale
      case event
      when Fenestra::MousePressEvent
        embed.press(x + event.x * scale, y + event.y * scale, event.button.value, mods(event.mods))
      when Fenestra::MouseReleaseEvent
        embed.release(x + event.x * scale, y + event.y * scale, event.button.value, mods(event.mods))
      when Fenestra::MouseMotionEvent
        embed.motion(x + event.x * scale, y + event.y * scale, mods(event.mods))
      when Fenestra::MouseLeaveEvent
        embed.leave
      when Fenestra::ScrollEvent
        # The surface scrolls in cells; a gesture's end moves nothing and
        # only lets a terminal glide on.
        dx, dy = event.dx, event.dy
        ended = event.phase.ended?
        # Events that only change the phase go on for programs that follow
        # gestures.
        return if dx == 0 && dy == 0 && (event.phase.none? || event.phase.continued?)
        if event.unit.wheel?
          dx /= 120
          dy /= 120
        else
          dx *= scale / embed.cell_width
          dy *= scale / embed.cell_height
        end
        detail = Grid::ScrollDetail.new(Grid::ScrollSource.new(event.source.value),
          Grid::ScrollPhase.new(event.phase.value), event.momentum?, event.inverted?)
        embed.scroll(x + event.x * scale, y + event.y * scale, dx, dy, mods(event.mods),
          precise: !event.unit.wheel?, ended: ended, detail: detail)
      end
    end

    # Feeds an *event* of the surface showing *layer* apart. The pointer
    # over a popup reaches only its layer; a popup the compositor dismisses
    # dismisses its overlay.
    private def feed_apart(embed : Grid::BufferEmbed, layer : Grid::Layer, apart : Apart, event : Fenestra::Event) : Nil
      popup = apart.spec.detach.popup?
      case event
      when Fenestra::CloseEvent
        @surface.synchronize { @surface.perform("overlay.dismiss") } if popup
      when Fenestra::MousePressEvent, Fenestra::MouseReleaseEvent, Fenestra::MouseMotionEvent,
           Fenestra::MouseLeaveEvent, Fenestra::ScrollEvent
        @surface.synchronize { @surface.within = layer } if popup
        begin
          pointer(embed, event, apart.spec.place.x, apart.spec.place.y)
        ensure
          @surface.synchronize { @surface.within = nil } if popup
        end
      end
    end

    # Opens, moves and closes the surfaces of the layers shown apart to
    # match *list*.
    private def place_apart(embed : Grid::BufferEmbed, list : Array(Grid::BufferEmbed::Apart)) : Nil
      @aparts.reject! do |layer, apart|
        next false if list.any? { |s| s.layer.same?(layer) && s.detach == apart.spec.detach }
        apart.target.close
        true
      end
      list.each do |spec|
        apart = @aparts[spec.layer]?
        if apart.nil?
          open_apart(embed, spec).try { |a| @aparts[spec.layer] = a }
        elsif apart.spec != spec
          move_apart(embed, apart, spec)
        end
      end
    end

    # Opens a surface showing *spec*'s layer; when the compositor cannot,
    # the window stops asking for that kind.
    private def open_apart(embed : Grid::BufferEmbed, spec : Grid::BufferEmbed::Apart) : Apart?
      scale = @native.scale
      native = if spec.detach.popup?
                 p = placement(spec, scale)
                 popup = case parent = @native
                         when Fenestra::Window
                           Fenestra::Popup.new(parent, p.width, p.height, anchor_rect: p.rect, anchor: p.anchor,
                             gravity: p.gravity, adjust: p.adjust, offset: p.offset)
                         when Fenestra::LayerSurface
                           Fenestra::Popup.new(parent, p.width, p.height, anchor_rect: p.rect, anchor: p.anchor,
                             gravity: p.gravity, adjust: p.adjust, offset: p.offset)
                         else
                           return
                         end
                 popup.blur = spec.blur
                 popup
               else
                 x, y, w, h = logical(spec.place, scale)
                 Fenestra::Subsurface.new(@native, Math.max(w, 1), Math.max(h, 1), x: x, y: y, sync: false)
               end
      Apart.new(Target.new(native, embed), spec)
    rescue ex : Fenestra::Error
      Log.warn { "cannot show a layer apart (#{spec.detach}): #{ex.message}" }
      @surface.synchronize { @surface.detachable = @surface.detachable & ~spec.detach }
      nil
    end

    # Moves the surface of *apart* to *spec*'s place; a popup the
    # compositor cannot move opens anew.
    private def move_apart(embed : Grid::BufferEmbed, apart : Apart, spec : Grid::BufferEmbed::Apart) : Nil
      scale = @native.scale
      case native = apart.target.native
      when Fenestra::Popup
        p = placement(spec, scale)
        begin
          native.reposition(p.rect, width: p.width, height: p.height, anchor: p.anchor, gravity: p.gravity,
            adjust: p.adjust, offset: p.offset)
          native.blur = spec.blur unless spec.blur == apart.spec.blur
          apart.spec = spec
        rescue Fenestra::Error
          apart.target.close
          @aparts.delete(spec.layer)
          open_apart(embed, spec).try { |a| @aparts[spec.layer] = a }
        end
      when Fenestra::Subsurface
        x, y, w, h = logical(spec.place, scale)
        old = logical(apart.spec.place, scale)
        native.position(x, y) unless {x, y} == {old[0], old[1]}
        native.resize(Math.max(w, 1), Math.max(h, 1)) unless {w, h} == {old[2], old[3]}
        apart.spec = spec
      end
    end

    # Where the popup of *spec* goes: beside the cells it belongs to, on
    # the side the layer is, so the compositor flips it to the other side
    # near the screen's edge; else at its place, slid back on screen.
    private def placement(spec : Grid::BufferEmbed::Apart, scale : Float64) : Placement
      x, y, w, h = logical(spec.place, scale)
      w = Math.max(w, 1)
      h = Math.max(h, 1)
      slide = Fenestra::Popup::Adjust::SlideX | Fenestra::Popup::Adjust::SlideY
      if a = spec.anchor
        ax, ay, aw, ah = logical(a, scale)
        aw = Math.max(aw, 1)
        ah = Math.max(ah, 1)
        cx = x + w // 2
        cy = y + h // 2
        flip_y = slide | Fenestra::Popup::Adjust::FlipY
        flip_x = slide | Fenestra::Popup::Adjust::FlipX
        if cy >= ay + ah
          return Placement.new({ax, ay, aw, ah}, w, h, :bottom_left, :bottom_right, flip_y, {x - ax, y - ay - ah})
        elsif cy < ay
          return Placement.new({ax, ay, aw, ah}, w, h, :top_left, :top_right, flip_y, {x - ax, y + h - ay})
        elsif cx >= ax + aw
          return Placement.new({ax, ay, aw, ah}, w, h, :top_right, :bottom_right, flip_x, {x - ax - aw, y - ay})
        elsif cx < ax
          return Placement.new({ax, ay, aw, ah}, w, h, :top_left, :bottom_left, flip_x, {x + w - ax, y - ay})
        end
      end
      # The anchor point stays inside the window, the shadow may not.
      rx = x.clamp(0, Math.max(@native.width - 1, 0))
      ry = y.clamp(0, Math.max(@native.height - 1, 0))
      Placement.new({rx, ry, 1, 1}, w, h, :top_left, :bottom_right, slide, {x - rx, y - ry})
    end

    # Converts *rect* from pixels to logical pixels at *scale*.
    private def logical(rect : Grid::Rect, scale : Float64) : {Int32, Int32, Int32, Int32}
      {(rect.x / scale).round.to_i, (rect.y / scale).round.to_i,
       (rect.width / scale).round.to_i, (rect.height / scale).round.to_i}
    end

    # Puts the input method's popup next to the surface's text cursor.
    private def place_text_cursor(embed : Grid::BufferEmbed) : Nil
      return unless rect = embed.cursor_rect
      scale = @native.scale
      @native.text_cursor((rect.x / scale).to_i, (rect.y / scale).to_i,
        (rect.width / scale).ceil.to_i, (rect.height / scale).ceil.to_i)
    end
  end
end

require "./window/pointer_image"
require "./window/host"
