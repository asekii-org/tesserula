module Tesserula::Grid
  # Returns a grid of character cells an application draws into through
  # regions, and the events, actions, key bindings, modes, timers and
  # frame hooks it works with.
  #
  # A surface does no drawing of its own: an `Embed` sizes it, feeds it
  # input and turns it into pixels. Handlers, actions, timers and hooks run
  # on the thread that calls the embed's `Embed#update`; change the surface
  # from other threads only inside `#update`.
  #
  # ```
  # surface = Tesserula::Grid::Surface.new
  # surface.action("quit", "Leave the app") { exit }
  # surface.bind("ctrl+q", "quit")
  # surface.root.draw { |p| p.text(1, 1, "hello", Style.new(fg: "#e0a050", bold: true)) }
  # ```
  class Surface
    # Milliseconds between the clicks of a double or triple click.
    CLICK_TIME = 400.0

    # Returns the region that covers the whole surface.
    getter root : Region { Region.new(self, "root", nil, false, Style::DEFAULT).tap { |r| @regions["root"] = r } }
    getter theme : Theme
    getter focused : Region? = nil
    # Returns the region under the pointer.
    getter hovered : Region? = nil
    # Returns the active mode, the top of the mode stack.
    getter mode : Mode? = nil
    # Whether the window or widget showing the surface has the focus.
    getter? active = true
    # Whether the host reports its window hidden, such as minimized or on
    # another workspace.
    getter? suspended = false
    # Returns the size in device pixels of the screen showing the
    # surface, as the host last reported it; nil when unknown.
    getter screen_pixels : {Int32, Int32}? = nil
    # Returns the mouse pointer shape: that of the region under the pointer
    # (or holding it during a drag), its nearest ancestor's with one, or
    # `PointerShape::Default`.
    getter pointer = PointerShape::Default
    # Returns the colors the mouse pointer shows in, nil for its theme's.
    getter pointer_colors : PointerColors? = nil
    # Whether frames are drawn continuously, for animation, rather than
    # when something changes.
    property? animate = false

    # :nodoc:
    getter styles = Styles.new

    @regions = {} of String => Region
    include ActionScope

    @action_hooks = [] of Proc(Action::Context, Bool)
    @depth = 0
    @modes = {} of String => Mode
    @stack = [] of {Mode, Bool}
    # :nodoc:
    getter keymap = Keymap.new
    @timers = [] of Timer
    @ticking = false
    @before = [] of Proc(Float64, Nil)
    @theme_handlers = [] of Proc(Theme, Nil)
    @after = [] of Proc(Nil)
    @frames = [] of {Timer, Proc(Float64, Nil)}
    @resized = [] of Proc(Int32, Int32, Nil)
    @layers = [] of Layer
    @gliding = [] of Region
    @lock = Mutex.new(:reentrant)
    @dirty = true
    @busy = false
    @last_frame : Float64? = nil
    @drop_offer : DropOffer? = nil
    @grab : Region? = nil
    @button = 0
    @last_click : {Region, Int32, Int32, Int32, Float64}? = nil
    @clicks = 0
    @waker : Proc(Nil)? = nil
    @copier : Proc(String, Nil)? = nil
    @clipboard_host : ClipboardHost? = nil
    @paster : Proc(Nil)? = nil
    @selector : Proc(String, Nil)? = nil
    @selection_paster : Proc(Nil)? = nil
    @dragger : Proc(String?, Array(String), Bool)? = nil
    @activator : Proc(Nil)? = nil
    # :nodoc:
    # What custom shaders are told, while the embed has any.
    property shader_inputs : Render::ShaderInputs? = nil

    @attention_host : Proc(Nil)? = nil
    @token_waiters = Deque(Proc(String?, Nil)).new
    @clipboard_reader : Proc(Nil)? = nil
    @clipboard_waiters = Deque(Proc(String?, Nil)).new
    @pointer_watcher : Proc(PointerShape, Nil)? = nil
    @pointer_colors_watcher : Proc(PointerColors?, Nil)? = nil
    @motion_watchers = [] of Proc(Int32, Int32, Nil)
    @watches = {} of Int32 => {Ready, Proc(Ready, Nil)}
    @watcher : Proc(Int32, Ready?, Nil)? = nil

    def initialize(cols : Int32 = 80, rows : Int32 = 24, @theme : Theme = Theme::DEFAULT)
      root.place(0, 0, cols, rows)
      action("mode.enter", "Make a mode active", title: "Enter mode", category: "Modes",
        args: {"name" => "string", "once" => "boolean?"}) do |c|
        push_mode(c["name"].as(String), c["once"] == true)
        true
      end
      action("mode.exit", "End the active mode", title: "Exit mode", category: "Modes") { !pop_mode.nil? }
      action("mode.exit_all", "End every active mode", title: "Exit all modes", category: "Modes") do
        @stack.clear
        @mode = nil
        true
      end
    end

    # Returns the columns of cells, the root region's `Region#width`.
    def cols : Int32
      root.width
    end

    # Returns the rows of cells, the root region's `Region#height`.
    def rows : Int32
      root.height
    end

    # Returns the width in cells, the same as `#cols`.
    def width : Int32
      cols
    end

    # Returns the height in cells, the same as `#rows`.
    def height : Int32
      rows
    end

    # Returns the columns and rows of cells.
    def size : {Int32, Int32}
      {cols, rows}
    end

    # :nodoc:
    # Drops the styles no region's cells use and renumbers the others;
    # style ids kept outside the regions' canvases go stale. For regions
    # that paint many short-lived styles, such as a terminal.
    def compact_styles : Nil
      used = Set(UInt16).new
      @regions.each_value { |r| r.canvas.each_style { |id| used << id } }
      map = styles.compact(used)
      @regions.each_value(&.canvas.restyle(map))
      invalidate
    end

    # Returns the region named *name*.
    #
    # Raises `KeyError` when there is none.
    def [](name : String) : Region
      @regions[name]? || raise KeyError.new("no region named #{name.inspect}")
    end

    # Returns the region named *name*, nil when there is none.
    def []?(name : String) : Region?
      @regions[name]?
    end

    # Sets the colors and redraws everything.
    def theme=(theme : Theme) : Theme
      @theme = theme
      invalidate
      @theme_handlers.dup.each &.call(theme)
      theme
    end

    # Calls *block* with the theme each time `#theme=` sets one; returns
    # it for `#off_theme`.
    def on_theme(&block : Theme ->) : Proc(Theme, Nil)
      @theme_handlers << block
      block
    end

    # Stops calling *block*, which `#on_theme` returned.
    def off_theme(block : Proc(Theme, Nil)) : Nil
      @theme_handlers.delete(block)
    end

    # Gives *region* the keyboard focus; nil takes it away.
    def focus(region : Region?) : Nil
      return if region.same?(@focused)
      old = @focused
      @focused = region
      reset_keys(old)
      hint_keys(region || root) if @hinted
      old.try { |r| deliver(Event::Blur.new(r)) }
      region.try { |r| deliver(Event::Focus.new(r)) }
      invalidate
    end

    # Moves the focus to the next focusable visible region in drawing
    # order, after the focused one; *back* moves it to the previous one.
    def focus_next(back : Bool = false) : Nil
      list = [] of Region
      collect_focusable(root, list)
      @layers.each { |l| collect_focusable(l, list) }
      return if list.empty?
      i = (f = @focused) ? list.index(f) : nil
      step = back ? -1 : 1
      i = i ? (i + step) % list.size : (back ? list.size - 1 : 0)
      focus(list[i])
    end

    # Returns the actions *region* can perform, nearest first: those of
    # *region* and its ancestors, then the surface's. An action hides
    # farther ones of its name.
    def actions(region : Region? = @focused) : Array(Action)
      seen = Set(String).new
      list = [] of Action
      r = region
      while r
        r.own_actions.each { |a| list << a if seen.add?(a.name) }
        r = r.parent
      end
      own_actions.each { |a| list << a if seen.add?(a.name) }
      list
    end

    # Returns the action named *name* that *region* can perform, or nil.
    def action?(name : String, region : Region? = @focused) : Action?
      r = region
      while r
        r.own_action?(name).try { |a| return a }
        r = r.parent
      end
      own_action?(name)
    end

    # Performs the action *name* with *args*, looked up from *region*, and
    # returns its result.
    #
    # Raises `ActionError` when there is no such action, the arguments do
    # not fit it, or actions nest deeper than `Action::MAX_DEPTH`.
    def perform(name : String, args : Args = Args.new, *, region : Region? = @focused,
                origin : Action::Origin = :api) : Arg
      action = action?(name, region) || raise ActionError.new("no action named #{name.inspect}")
      run(action, action.check(args), region, nil, origin)
    end

    # :ditto:
    def perform(name : String, **args) : Arg
      perform(name, Grid.args(args))
    end

    # Calls *block* before each action runs; a block returning true stops
    # the action, which then returns nil. Returns the block, for
    # `#off_action`.
    def on_action(&block : Action::Context -> Bool) : Proc(Action::Context, Bool)
      @action_hooks = @action_hooks.dup << block
      block
    end

    # Removes a block added by `#on_action`.
    def off_action(block : Proc(Action::Context, Bool)) : Nil
      @action_hooks = @action_hooks.reject(&.==(block))
    end

    # Binds *keys* to the action *action* everywhere; *args* are passed to it.
    #
    # *keys* is a combo like `ctrl+s` or a sequence like `g g`. Bindings of
    # the focused region and its ancestors come first, then those of the
    # active mode, then these. A binding replaces the ones of its keys.
    def bind(keys : String, action : String, **args) : self
      bind(keys, action, Grid.args(args))
    end

    # :ditto:
    def bind(keys : String, action : String, args : Args) : self
      @keymap.bind(Binding.new(keys, action, args))
      self
    end

    # Binds *keys* to *block* everywhere, before the bindings of the keys
    # made earlier; a block returning false passes the key on to them.
    def bind(keys : String, &block : KeyEvent -> Bool) : self
      @keymap.bind(Binding.new(keys, nil, function: block))
      self
    end

    # Removes the global bindings of *keys*; returns how many there were.
    def unbind(keys : String) : Int32
      @keymap.unbind(keys)
    end

    # Removes the global bindings of *keys* to *action*; returns how many.
    def unbind(keys : String, action : String) : Int32
      @keymap.unbind(keys, &.action.== action)
    end

    # Removes the global bindings equal to *binding*; returns how many.
    def unbind(binding : Binding) : Int32
      @keymap.unbind(binding.keys, &.same_as?(binding))
    end

    # Returns true when *keys* have a global binding.
    def bound?(keys : String) : Bool
      @keymap.binds?(keys)
    end

    # Binds *keys* to *action* everywhere unless they have a global binding.
    def bind_default(keys : String, action : String) : self
      bound?(keys) ? self : bind(keys, action)
    end

    # Returns the global bindings, in the order they were made.
    def global_bindings : Array(Binding)
      @keymap.bindings
    end

    # Returns the bindings a key pressed in *region* tries, first to last:
    # those of *region* and its ancestors, the active mode's, then the
    # global ones. Keys bound earlier in that order hide later bindings of
    # the same keys, which are left out.
    def bindings(region : Region? = @focused) : Array(Binding)
      seen = Set(String).new
      list = [] of Binding
      keymaps(region || root).each do |m|
        m.bindings.each { |b| list << b if seen.add?(b.keys) }
      end
      list
    end

    # Returns the mode named *name*, made on first use; *exclusive* sets
    # whether only its bindings act while it is active.
    def mode(name : String, exclusive : Bool? = nil) : Mode
      m = @modes[name] ||= Mode.new(name)
      exclusive.try { |e| m.exclusive = e }
      m
    end

    # Returns the modes made, in the order they were made.
    def modes : Array(Mode)
      @modes.values
    end

    # :nodoc:
    #
    # Returns a number that grows each time an action of the surface, a
    # binding, a mode or whether a mode is exclusive changes.
    def keys_version : UInt64
      @modes.each_value.sum(action_version &+ @keymap.version &+ @modes.size.to_u64) { |m| m.keymap.version }
    end

    # Returns the active modes, the newest last.
    def mode_stack : Array(Mode)
      @stack.map(&.[0])
    end

    # Makes the mode *name* active until `#pop_mode`; with *once*, it ends
    # after one of its bindings acts. Escape ends it unless it binds escape.
    def push_mode(name : String, once : Bool = false) : Mode
      m = mode(name)
      @stack.push({m, once})
      @mode = m
      m.keymap.reset
      m
    end

    # Removes the mode *name* with its bindings, blocked keys and options,
    # ending it where it is active; returns it, nil when there is none.
    def remove_mode(name : String) : Mode?
      m = @modes.delete(name) || return
      @stack.reject! { |(s, _)| s.same?(m) }
      @mode = @stack.last?.try(&.[0])
      @keymap.touch
      m
    end

    # Ends the active mode and returns it; the one below becomes active.
    def pop_mode : Mode?
      m = @stack.pop?.try(&.[0])
      @mode = @stack.last?.try(&.[0])
      m
    end

    # Runs *block* once after *ms* milliseconds.
    def after(ms : Number, &block : ->) : Timer
      add_timer(Tesserula.now_ms + ms, nil, block)
    end

    # Runs *block* every *ms* milliseconds until the timer is cancelled.
    def every(ms : Number, &block : ->) : Timer
      raise ArgumentError.new("timer interval must be positive") unless ms > 0
      add_timer(Tesserula.now_ms + ms, ms.to_f, block)
    end

    # Calls *block* before each frame with the seconds since the previous
    # one (0.0 for the first); returns it for `#off_before_frame`.
    def before_frame(&block : Float64 ->) : Proc(Float64, Nil)
      handler = ->(dt : Float64) { block.call(dt); nil }
      @before << handler
      handler
    end

    # Stops calling *block*, which `#before_frame` returned.
    def off_before_frame(block : Proc(Float64, Nil)) : Nil
      @before.delete(block)
    end

    # Calls *block* before every frame with the time of the frame in
    # milliseconds (`Tesserula.now_ms`), and keeps frames coming, until the
    # returned `Timer` is cancelled: for video and animation that follow a
    # clock rather than a step.
    #
    # ```
    # clip = surface.on_frame { |now| texture.write(video.frame_at(now - start)) }
    # clip.cancel # when the video stops
    # ```
    def on_frame(&block : Float64 ->) : Timer
      timer = Timer.new(0.0, nil, -> { })
      @frames << {timer, block}
      invalidate
      timer
    end

    # Calls *block* after each frame.
    def after_frame(&block : ->) : Nil
      @after << block
    end

    # Calls *block* with the new columns and rows when the surface resizes.
    def on_resize(&block : Int32, Int32 ->) : Nil
      @resized << block
    end

    # Runs *block* with the surface locked from any thread and draws a
    # frame after it.
    def update(& : self ->) : Nil
      @lock.synchronize { yield self }
      invalidate
    end

    # Puts *text* on the clipboard.
    def copy(text : String) : Nil
      @copier.try &.call(text)
    end

    # The types text goes by, the one to read first.
    private TEXT_TYPES = {"text/plain;charset=utf-8", "text/plain", "UTF8_STRING", "TEXT", "STRING"}

    # Puts *data* on the clipboard, or with *primary* in the primary selection:
    # the same content under each of its MIME types, of which the program that
    # pastes picks one. A host that only takes text gets that, if there is any.
    #
    # ```
    # surface.copy({"image/png" => png, "text/plain" => "a chart".to_slice})
    # ```
    def copy(data : Hash(String, Bytes), *, primary : Bool = false) : Nil
      return if data.empty?
      if host = @clipboard_host
        host.write.call(data, primary)
      elsif type = TEXT_TYPES.find { |t| data.has_key?(t) }
        text = String.new(data[type]).scrub
        primary ? self.select(text) : copy(text)
      end
    end

    # Reads the clipboard, or with *primary* the primary selection, as *mime*
    # and calls *block* with the data, nil when it has none of that type.
    # Returns false, without calling *block*, when the host cannot read it.
    def read_clipboard(mime : String, *, primary : Bool = false, &block : Bytes? ->) : Bool
      if host = @clipboard_host
        host.read.call(mime, primary, ->(data : Bytes?) { synchronize { block.call(data) }; nil })
        true
      elsif !primary && TEXT_TYPES.includes?(mime)
        read_clipboard { |text| block.call(text.try(&.to_slice)) }
      else
        false
      end
    end

    # Calls *block* with the MIME types the clipboard, or with *primary* the
    # primary selection, holds. Returns false, without calling *block*, when
    # the host cannot tell.
    def clipboard_types(*, primary : Bool = false, &block : Array(String) ->) : Bool
      return false unless host = @clipboard_host
      host.types.call(primary, ->(types : Array(String)) { synchronize { block.call(types) }; nil })
      true
    end

    # :nodoc:
    def clipboard_host=(@clipboard_host : ClipboardHost?) : ClipboardHost?
    end

    # Asks for the clipboard's text, which comes back as an `Event::Paste`
    # to the focused region.
    def paste : Nil
      @paster.try &.call
    end

    # Makes *text* the primary selection, the text pasted with the middle
    # button; does nothing where the host has none.
    def select(text : String) : Nil
      @selector.try &.call(text)
    end

    # Asks for the primary selection's text, which comes back as an
    # `Event::Paste` to the focused region; nothing comes where the host
    # has none or it is empty.
    def paste_selection : Nil
      @selection_paster.try &.call
    end

    # Marks the surface as changed so that a frame is drawn.
    def invalidate : Nil
      return if @dirty
      @dirty = true
      @waker.try &.call unless @busy
    end

    # Returns the region drawn at column *col*, row *row*, in a layer when
    # one covers the cell's middle.
    def region_at(col : Int32, row : Int32) : Region?
      locate(col, row, 0.5, 0.5)
    end

    # Adds the floating layer *name* at *x*, *y* of *width* x *height*
    # cells over the other regions and layers and returns it.
    #
    # *radius* rounds its corners, *shadow* casts a shadow of that many
    # pixels, *padding* adds pixels of background around its cells,
    # *border* draws a one pixel border of that color, *opacity* makes its
    # background see through and *blur* blurs what shows through.
    # Raises `ArgumentError` when the surface has a region named *name*.
    def layer(name : String, x : Int32, y : Int32, width : Int32, height : Int32, *,
              focusable : Bool = false, background : Style = Style::DEFAULT, radius : Int32 = 0,
              shadow : Int32 = 0, blur : Int32 = 0, padding : Int32 = 0,
              border : Color | String | Int | Nil = nil, opacity : Float64 = 1.0) : Layer
      l = new_layer(name, focusable, background, radius, shadow, blur, padding, border, opacity)
      l.place(x, y, width, height)
      l
    end

    # Adds the floating layer *name* placed by *layout* and returns it.
    #
    # *layout* gets the surface's width and height and returns the layer's
    # x, y, width and height; it runs now and whenever the surface resizes.
    # The other arguments are those of the overload above.
    def layer(name : String, *, focusable : Bool = false, background : Style = Style::DEFAULT,
              radius : Int32 = 0, shadow : Int32 = 0, blur : Int32 = 0, padding : Int32 = 0,
              border : Color | String | Int | Nil = nil, opacity : Float64 = 1.0,
              &layout : Int32, Int32 -> {Int32, Int32, Int32, Int32}) : Layer
      l = new_layer(name, focusable, background, radius, shadow, blur, padding, border, opacity)
      l.layout(&layout)
      l
    end

    # Returns the layers, bottom first.
    def layers : Array(Layer)
      @layers.dup
    end

    # :nodoc:
    # Whether no host shows the pixels of the surface, as for a remote one
    # whose windows draw their own; views then leave pictures out.
    property? headless = false

    # Returns the ways the host can show layers apart from its window
    # (`Layer#detach`): none unless the host sets them, as `Tesserula::Window`
    # does.
    getter detachable = Detach::None

    # Sets the ways the host can show layers apart (`#detachable`).
    def detachable=(detachable : Detach) : Detach
      return detachable if detachable == @detachable
      @detachable = detachable
      invalidate
      detachable
    end

    # :nodoc:
    # The layer shown apart whose input the host feeds; nil for the
    # window, whose input skips the layers shown as popups.
    property within : Layer? = nil

    # :nodoc:
    # Pixels a cell takes before scaling, for hit testing layers' padding.
    property cell_pixels : {Float64, Float64} = {8.0, 16.0}

    # :nodoc:
    # Screen pixels per pixel of `#cell_pixels`: the output's scale.
    property scale : Float64 = 1.0

    # :nodoc:
    # Moves *region*'s smooth scroll on with every frame until it ends.
    def glide(region : Region) : Nil
      @gliding << region unless @gliding.any?(&.same?(region))
      invalidate
    end

    # Calls *block* inside the surface's frame lock whenever file descriptor
    # *fd* is ready for *ready*, with what it is ready for
    # (`Ready::Hangup` is always reported). Watching *fd* again replaces the
    # block and the readiness it waits for.
    #
    # The embedder does the waiting, so watches work only once the surface
    # is embedded.
    def watch(fd : Int32, ready : Ready = Ready::Read, &block : Ready ->) : Nil
      @watches[fd] = {ready, block}
      @watcher.try &.call(fd, ready)
    end

    # Stops watching file descriptor *fd*.
    def unwatch(fd : Int32) : Nil
      return unless @watches.delete(fd)
      @watcher.try &.call(fd, nil)
    end

    # :nodoc:
    # Calls *block* with each watch now and with every change: a file
    # descriptor and what to wait for, nil once unwatched.
    def watcher=(block : Proc(Int32, Ready?, Nil)?) : Nil
      @watcher = block
      block.try { |b| @watches.each { |fd, w| b.call(fd, w[0]) } }
    end

    # :nodoc:
    # Runs the watch of *fd* with *ready*.
    def ready(fd : Int32, ready : Ready) : Nil
      return unless w = @watches[fd]?
      synchronize { w[1].call(ready) }
    end

    # :nodoc:
    def waker=(@waker : Proc(Nil)?) : Proc(Nil)?
    end

    # :nodoc:
    def copier=(@copier : Proc(String, Nil)?) : Proc(String, Nil)?
    end

    # :nodoc:
    def paster=(@paster : Proc(Nil)?) : Proc(Nil)?
    end

    # :nodoc:
    def selector=(@selector : Proc(String, Nil)?) : Proc(String, Nil)?
    end

    # :nodoc:
    def selection_paster=(@selection_paster : Proc(Nil)?) : Proc(Nil)?
    end

    # :nodoc:
    def dragger=(@dragger : Proc(String?, Array(String), Bool)?) : Proc(String?, Array(String), Bool)?
    end

    # Hands the held button's drag to the system, carrying *text* and the
    # files *paths* to another program; returns false when the host cannot
    # drag out. Call it while a button is held, typically on a
    # `Event::Motion` that is `outside?`; the press's release follows at
    # once.
    def start_drag(text : String? = nil, paths : Array(String) = [] of String) : Bool
      return false unless (d = @dragger) && @grab
      d.call(text, paths)
    end

    # :nodoc:
    def drag_offerer=(@drag_offerer : Proc(Array(String), DragAction, Proc(DragUpdate, Nil), Bool)?) : Proc(Array(String), DragAction, Proc(DragUpdate, Nil), Bool)?
    end

    # :nodoc:
    # The host's side of a drop: accept (mime, actions, preferred), read
    # (mime, callback) and finish (action).
    def drop_host=(@drop_host : {Proc(String?, DragAction, DragAction, Nil), Proc(String, Proc(Bytes?, Nil), Bool), Proc(DragAction, Nil)}?) : {Proc(String?, DragAction, DragAction, Nil), Proc(String, Proc(Bytes?, Nil), Bool), Proc(DragAction, Nil)}?
    end

    # Hands the held button's drag to the system, offering the data as the
    # MIME types *mimes* with the *actions* allowed; returns false when the
    # host cannot drag out. *block* gets the drag's `DragUpdate`s, answers
    # data requests through `DragUpdate#request` and runs like a handler.
    def offer_drag(mimes : Array(String), actions : DragAction = DragAction::Copy, &block : DragUpdate ->) : Bool
      return false unless (d = @drag_offerer) && @grab && !mimes.empty?
      d.call(mimes, actions, ->(u : DragUpdate) { synchronize { block.call(u) }; nil })
    end

    # :nodoc:
    def drop_accept(mime : String?, actions : DragAction, preferred : DragAction) : Nil
      @drop_host.try &.[0].call(mime, actions, preferred)
    end

    # :nodoc:
    def drop_read(mime : String, block : Bytes? ->) : Bool
      return false unless host = @drop_host
      host[1].call(mime, ->(data : Bytes?) { synchronize { block.call(data) }; nil })
    end

    # :nodoc:
    def drop_finish(action : DragAction) : Nil
      @drop_host.try &.[2].call(action)
    end

    # :nodoc:
    def activator=(@activator : Proc(Nil)?) : Proc(Nil)?
    end

    # Asks the host for an XDG activation token tied to the surface's window
    # and its latest input, and calls *block* with it (nil when the host
    # got none). Returns false, without calling *block*, when the host
    # cannot give tokens. Another program uses the token to bring its
    # window to the front.
    def request_activation_token(&block : String? ->) : Bool
      return false unless a = @activator
      @token_waiters << block
      a.call
      true
    end

    # :nodoc:
    def activation_token(token : String?) : Nil
      @token_waiters.shift?.try &.call(token)
    end

    # :nodoc:
    def attention_host=(@attention_host : Proc(Nil)?) : Proc(Nil)?
    end

    # :nodoc:
    def clipboard_reader=(@clipboard_reader : Proc(Nil)?) : Proc(Nil)?
    end

    # :nodoc:
    #
    # Asks the user a yes-or-no question and calls the proc it gets once
    # with the answer; returns false when it cannot ask. The host
    # sets it.
    property confirmer : Proc(String, Proc(Bool, Nil), Bool)?

    # Asks the user *question*, to allow or deny, and calls *block* once
    # with the answer (false when the question is dismissed). Returns
    # false, without calling *block*, when no one can be asked: no
    # `#confirmer` is set or another question is open.
    def confirm(question : String, &block : Bool ->) : Bool
      return false unless c = @confirmer
      c.call(question, block)
    end

    # Returns whether key sequences offer the keys that continue them: a
    # sequence under way then waits for its next key, however long, and
    # Escape cancels it.
    property? key_hints = false

    # :nodoc:
    #
    # Shows the keys that continue the sequence under way: the keys
    # pressed so far and a hint per key that follows; no hints hide them.
    # The host sets it.
    property key_hinter : Proc(String, Array(KeyHint), Nil)?

    @hinted = false

    # Reads the text on the clipboard for a program and calls *block* with
    # it (nil when the host got none). Unlike `#paste`, the text reaches
    # *block* only, never the focused region. Returns false, without
    # calling *block*, when the host cannot read the clipboard.
    def read_clipboard(&block : String? ->) : Bool
      return false unless r = @clipboard_reader
      @clipboard_waiters << block
      r.call
      true
    end

    # :nodoc:
    def clipboard_text(text : String?) : Nil
      @clipboard_waiters.shift?.try &.call(text)
    end

    # Sends an event to the custom shaders, such as `bell-in-window`, or
    # `user:NAME` for one of your own. Without shaders that listen to it,
    # nothing happens.
    def shader_event(name : String) : Nil
      report_to_shaders &.post(name)
    end

    # :nodoc:
    def report_to_shaders(& : Render::ShaderInputs ->) : Nil
      synchronize do
        next unless inputs = @shader_inputs
        yield inputs
        @waker.try &.call unless @busy
      end
    end

    # Asks the host to bring the surface's window to the front; compositors
    # may only mark it as wanting attention. Returns false when the host
    # cannot.
    def request_attention : Bool
      return false unless a = @attention_host
      a.call
      true
    end

    # :nodoc:
    def suspended=(@suspended : Bool) : Bool
    end

    # :nodoc:
    def screen_pixels=(@screen_pixels : {Int32, Int32}?) : {Int32, Int32}?
    end

    # :nodoc:
    # Calls *block* with the pointer's cell each time it moves over the
    # surface, before regions hear of it, and with -1, -1 when it leaves.
    def on_motion(&block : Int32, Int32 ->) : Nil
      @motion_watchers << block
    end

    # :nodoc:
    def pointer_watcher=(@pointer_watcher : Proc(PointerShape, Nil)?) : Proc(PointerShape, Nil)?
      @pointer_watcher.try &.call(@pointer)
      @pointer_watcher
    end

    # :nodoc:
    def pointer_colors_watcher=(@pointer_colors_watcher : Proc(PointerColors?, Nil)?) : Proc(PointerColors?, Nil)?
      @pointer_colors_watcher.try &.call(@pointer_colors)
      @pointer_colors_watcher
    end

    # :nodoc:
    # Recomputes `#pointer` and `#pointer_colors` and reports changes to the
    # embed.
    def update_pointer : Nil
      colors = nil
      r = @grab || @hovered
      while r && colors.nil?
        colors = r.pointer_colors
        r = r.parent
      end
      unless colors == @pointer_colors
        @pointer_colors = colors
        @pointer_colors_watcher.try &.call(colors)
      end
      shape = PointerShape::Default
      r = @grab || @hovered
      while r
        if s = r.pointer
          shape = s
          break
        end
        r = r.parent
      end
      return if shape == @pointer
      @pointer = shape
      @pointer_watcher.try &.call(shape)
    end

    # :nodoc:
    def synchronize(&)
      @lock.synchronize do
        busy = @busy
        @busy = true
        begin
          yield
        ensure
          @busy = busy
        end
      end
    end

    # :nodoc:
    def dirty? : Bool
      @dirty || @animate || !@gliding.empty? || @frames.any? { |(t, _)| !t.cancelled? }
    end

    # :nodoc:
    # Milliseconds (`Tesserula.now_ms`) when the surface next needs an update,
    # nil when only input or `#update` can change it.
    def deadline : Float64?
      return Tesserula.now_ms if dirty?
      timer_due
    end

    # :nodoc:
    # Milliseconds (`Tesserula.now_ms`) when the next timer is due, nil
    # without timers; a host that draws nothing waits for this alone.
    def timer_due : Float64?
      @timers.min_of?(&.due)
    end

    # :nodoc:
    def resize(cols : Int32, rows : Int32) : Nil
      return if cols == self.cols && rows == self.rows
      root.place(0, 0, cols, rows)
      @layers.each(&.relayout)
      @resized.each &.call(cols, rows)
      invalidate
    end

    # Fires the timers of `#after`, `#every` that are due at *now*, in
    # milliseconds of `Tesserula.now_ms`.
    #
    # A window calls it before each frame. Without one,
    # call it yourself, before `#begin_frame`; frames alone fire no
    # timers. A spec can pass a time of its own to step a timer; each
    # call fires a due timer once:
    #
    # ```
    # surface.run_timers(Tesserula.now_ms + 1000) # one second later
    # surface.begin_frame
    # surface.end_frame
    # ```
    def run_timers(now : Float64 = Tesserula.now_ms) : Nil
      return if @timers.empty?
      due = @timers.select { |t| t.due <= now }
      return if due.empty?
      @timers.reject! { |t| t.due <= now }
      @ticking = true
      due.each do |t|
        next if t.cancelled?
        @timers << t if t.fire(now)
      end
    ensure
      @ticking = false
    end

    # :nodoc:
    # Returns whether a timer is firing, as opposed to input or a message.
    def ticking? : Bool
      @ticking
    end

    # Starts a frame at *now* (milliseconds): moves glides, runs the
    # `#before_frame` blocks (where a `Terminal::View` draws) and
    # the `#on_frame` blocks, and marks the surface clean.
    #
    # A window calls it and `#end_frame` for each frame. Headless code and
    # specs call both, then read the canvases:
    #
    # ```
    # surface.begin_frame
    # surface.end_frame
    # ```
    #
    # It runs no timers; see `#run_timers`.
    def begin_frame(now : Float64 = Tesserula.now_ms) : Nil
      dt = (last = @last_frame) ? (now - last) / 1000.0 : 0.0
      @last_frame = now
      @gliding.reject! { |r| !r.glide(now) }
      @before.dup.each &.call(dt)
      @frames.reject!(&.[0].cancelled?)
      @frames.each { |(t, b)| b.call(now) unless t.cancelled? }
      @dirty = false
    end

    # Ends the frame that `#begin_frame` started: runs the `#after_frame`
    # blocks.
    def end_frame : Nil
      @after.each &.call
      @last_frame = nil unless dirty?
    end

    # :nodoc:
    def active=(active : Bool) : Bool
      unless active == @active
        @active = active
        @focused.try { |r| deliver(active ? Event::Activate.new(r) : Event::Deactivate.new(r)) }
        invalidate
      end
      active
    end

    # :nodoc:
    def key(ev : KeyEvent, now : Float64 = Tesserula.now_ms) : Nil
      target = @focused || root
      e = Event::Key.new(target, ev)
      deliver(e)
      return if e.stopped?
      return deliver(Event::Input.new(target, ev)) if ev.action.release?
      hinting = hinting?
      under_way = hinting && keymaps(target).any?(&.pending?)
      bound = bound_key(target, ev, now)
      hint_keys(target) if hinting
      return if bound
      return if under_way && ev.key == Key::Escape && ev.mods.none?
      exclusive = @mode.try(&.exclusive?)
      if (m = @mode) && ev.key == Key::Escape && ev.mods.none? && !m.keymap.binds?("escape")
        pop_mode
        return
      end
      return if exclusive
      input = Event::Input.new(target, ev)
      deliver(input)
      return if input.stopped?
      if text = ev.text_input
        deliver(Event::Text.new(target, text))
      end
    end

    # :nodoc:
    def text(text : String) : Nil
      deliver(Event::Text.new(@focused || root, text))
    end

    # :nodoc:
    def preedit(text : String, cursor : Int32) : Nil
      deliver(Event::Preedit.new(@focused || root, text, cursor))
    end

    # :nodoc:
    def pasted(text : String) : Nil
      deliver(Event::Paste.new(@focused || root, text))
    end

    # :nodoc:
    def motion(col : Int32, row : Int32, px : Float64, py : Float64, mods : Mods, outside : Bool = false) : Nil
      @motion_watchers.each &.call(col, row)
      hover(col, row, px, py, mods)
      return unless target = @grab || @hovered
      c, r, x, y = local(target, col, row, px, py)
      deliver(Event::Motion.new(target, c, r, x, y, mods, tag(target, c, r, y), @button, outside && !@grab.nil?))
    end

    # :nodoc:
    def press(col : Int32, row : Int32, px : Float64, py : Float64, button : Int32, mods : Mods) : Nil
      hover(col, row, px, py, mods)
      return unless target = @hovered
      if f = focusable(target)
        focus(f)
      end
      @grab = target
      @button = button
      c, r, x, y = local(target, col, row, px, py)
      deliver(Event::Press.new(target, c, r, x, y, mods, tag(target, c, r, y), button))
    end

    # :nodoc:
    def release(col : Int32, row : Int32, px : Float64, py : Float64, button : Int32, mods : Mods,
                now : Float64 = Tesserula.now_ms) : Nil
      target = @grab || locate(col, row, px, py)
      @grab = nil
      @button = 0
      update_pointer
      if target
        c, r, x, y = local(target, col, row, px, py)
        t = tag(target, c, r, y)
        deliver(Event::Release.new(target, c, r, x, y, mods, t, button))
        if (under = locate(col, row, px, py)) && under.inside?(target)
          last = @last_click
          @clicks = last && last[0].same?(target) && last[1] == col && last[2] == row && last[3] == button &&
                    now - last[4] <= CLICK_TIME ? @clicks + 1 : 1
          @last_click = {target, col, row, button, now}
          deliver(Event::Click.new(target, c, r, x, y, mods, t, button, @clicks))
        end
      end
      hover(col, row, px, py, mods)
    end

    # :nodoc:
    def scroll(col : Int32, row : Int32, px : Float64, py : Float64, dx : Float64, dy : Float64,
               mods : Mods, precise : Bool = false, ended : Bool = false, detail : ScrollDetail = ScrollDetail.new) : Nil
      hover(col, row, px, py, mods)
      return unless target = @hovered
      c, r, x, y = local(target, col, row, px, py)
      deliver(Event::Scroll.new(target, c, r, x, y, mods, tag(target, c, r, y), dx, dy, precise, ended, detail))
    end

    # :nodoc:
    def dropped(col : Int32, row : Int32, px : Float64, py : Float64, paths : Array(String), text : String?,
                mods : Mods = Mods::None) : Nil
      hover(col, row, px, py, mods)
      return unless target = @hovered
      c, r, x, y = local(target, col, row, px, py)
      deliver(Event::Dropped.new(target, c, r, x, y, mods, tag(target, c, r, y), paths, text))
    end

    # :nodoc:
    # A drag of *mimes* entering or moving over the surface.
    def drag_over(col : Int32, row : Int32, px : Float64, py : Float64, mimes : Array(String),
                  actions : DragAction) : Nil
      offer = @drop_offer
      unless offer && offer.mimes == mimes && offer.actions == actions
        offer = @drop_offer = DropOffer.new(self, mimes, actions)
      end
      hover(col, row, px, py, Mods::None)
      target = @hovered
      ev = target.try do |t|
        c, r, x, y = local(t, col, row, px, py)
        Event::DragOver.new(t, c, r, x, y, Mods::None, tag(t, c, r, y), offer)
      end
      deliver(ev) if ev
      offer.accept(offer.default_mime) unless ev.try(&.stopped?)
    end

    # :nodoc:
    # The drag left the surface.
    def drag_leave : Nil
      return unless offer = @drop_offer
      @drop_offer = nil
      offer.leave
      if h = @hovered
        deliver(Event::DragOver.new(h, -1, -1, 0.0, 0.0, Mods::None, 0_u32, offer))
      end
    end

    # :nodoc:
    # The drag was dropped; returns whether a region kept it.
    def drop_offered(col : Int32, row : Int32, px : Float64, py : Float64, mimes : Array(String)) : Bool
      offer = @drop_offer
      offer = DropOffer.new(self, mimes, DragAction::Copy) unless offer && offer.mimes == mimes
      @drop_offer = nil
      offer.drop
      hover(col, row, px, py, Mods::None)
      return false unless target = @hovered
      c, r, x, y = local(target, col, row, px, py)
      deliver(Event::DropOffered.new(target, c, r, x, y, Mods::None, tag(target, c, r, y), offer))
      offer.kept?
    end

    # :nodoc:
    def leave : Nil
      @motion_watchers.each &.call(-1, -1)
      return if @grab
      if h = @hovered
        @hovered = nil
        update_pointer
        deliver(Event::Leave.new(h, -1, -1, 0.0, 0.0, Mods::None, 0_u32))
      end
    end

    # :nodoc:
    def create(name : String, parent : Region, focusable : Bool, background : Style) : Region
      raise ArgumentError.new("a region named #{name.inspect} exists") if @regions.has_key?(name)
      @regions[name] = Region.new(self, name, parent, focusable, background)
    end

    # :nodoc:
    def forget(region : Region) : Nil
      region.each_child { |c| forget(c) }
      @regions.delete(region.name)
      @layers.delete(region) if region.is_a?(Layer)
      @gliding.delete(region)
      focus(nil) if @focused.same?(region)
      @hovered = nil if @hovered.same?(region)
      @grab = nil if @grab.same?(region)
      @last_click = nil if (l = @last_click) && l[0].same?(region)
    end

    # :nodoc:
    def deliver(ev : Event) : Nil
      r = ev.target
      while r
        r.handle(ev)
        break if ev.stopped? || ev.claimed? || !ev.bubbles?
        r = r.parent
      end
    end

    # Feeds *ev* to the keymaps *target* tries; true when a binding took it
    # or a sequence is under way.
    private def bound_key(target : Region, ev : KeyEvent, now : Float64) : Bool
      maps = keymaps(target)
      hits = [] of {Keymap, String}
      pending = false
      wait = Float64::INFINITY if hinting?
      maps.each do |m|
        if keys = m.feed(ev, now, wait)
          hits << {m, keys}
        end
        pending ||= m.pending?
      end
      hits.each do |m, keys|
        m.bindings_of(keys).each do |b|
          if b.blocks?
            maps.each &.reset
            return false
          end
          next unless key_binding(b, target, ev)
          maps.each &.reset
          pop_mode if (top = @stack.last?) && top[1] && top[0].keymap.same?(m)
          return true
        end
      end
      pending
    end

    private def hinting? : Bool
      @key_hints && !@key_hinter.nil?
    end

    # Sends the hinter the keys that continue the sequences under way in
    # *target*'s keymaps, the nearest keymap's first.
    private def hint_keys(target : Region) : Nil
      return unless hinter = @key_hinter
      prefix = nil
      hints = [] of KeyHint
      keymaps(target).each do |m|
        next unless m.pending?
        prefix ||= m.path.join(' ')
        m.next_steps.each do |combo, keys|
          text = combo.to_s
          next if hints.any?(&.keys.== text)
          hints << KeyHint.new(text, keys.try { |k| key_title(m, k, target) })
        end
      end
      return if hints.empty? && !@hinted
      @hinted = !hints.empty?
      hinter.call(prefix || "", hints)
    end

    # Returns what the binding of *keys* in *keymap* does: its action's
    # title, or its keys for a function.
    private def key_title(keymap : Keymap, keys : String, target : Region) : String
      return keys unless b = keymap.bindings_of(keys).first?
      return "function" unless name = b.action
      action?(name, target).try(&.title) || name
    end

    private def key_binding(b : Binding, target : Region, ev : KeyEvent) : Bool
      if f = b.function
        return f.call(ev)
      end
      return false unless (name = b.action) && (action = action?(name, target))
      return true if ev.action.repeat? && !action.repeats?
      run(action, action.check(b.args), target, ev, :key) != false
    rescue ex : ActionError
      Log.warn { "#{b.keys}: #{ex.message}" }
      true
    end

    private def run(action : Action, args : Args, region : Region?, key : KeyEvent?, origin : Action::Origin) : Arg
      raise ActionError.new("actions nest deeper than #{Action::MAX_DEPTH}") if @depth >= Action::MAX_DEPTH
      ctx = Action::Context.new(self, region, action, args, key, origin)
      return nil if @action_hooks.any? &.call(ctx)
      @depth += 1
      begin
        action.call(ctx)
      ensure
        @depth -= 1
      end
    end

    private def add_timer(due : Float64, interval : Float64?, block : Proc(Nil)) : Timer
      t = Timer.new(due, interval, block)
      @timers << t
      @waker.try &.call unless @busy
      t
    end

    private def keymaps(target : Region) : Array(Keymap)
      if (m = @mode) && m.exclusive?
        return [m.keymap]
      end
      maps = [] of Keymap
      r = target
      while r
        r.keymap?.try { |k| maps << k }
        r = r.parent
      end
      @mode.try { |m| maps << m.keymap }
      maps << @keymap
      maps
    end

    private def reset_keys(from : Region?) : Nil
      keymaps(from || root).each &.reset
    end

    private def hover(col : Int32, row : Int32, px : Float64, py : Float64, mods : Mods) : Nil
      return if @grab
      now = locate(col, row, px, py)
      return if now.same?(@hovered)
      old = @hovered
      @hovered = now
      update_pointer
      {old, now}.each_with_index do |r, i|
        next unless r
        c, w, x, y = local(r, col, row, px, py)
        t = tag(r, c, w, y)
        deliver(i == 0 ? Event::Leave.new(r, c, w, x, y, mods, t) : Event::Enter.new(r, c, w, x, y, mods, t))
      end
    end

    # The tag of the content cell under column *col*, row *row* and *py* of
    # a row, of the region's surface cells.
    private def tag(r : Region, col : Int32, row : Int32, py : Float64) : UInt32
      r.tag_at(col - r.screen_x + r.scroll_x, (row + py - r.screen_y + r.shown_lift).floor.to_i + r.scroll_y)
    end

    # The region under the point *px*, *py* of cell *col*, *row*: in the top
    # layer that covers it, padding included, else among the root's.
    private def locate(col : Int32, row : Int32, px : Float64, py : Float64) : Region?
      fx = col + px
      fy = row + py
      if l = @within
        ox, oy = l.origin
        return nil unless l.visible? && ox <= fx < ox + l.width && oy <= fy < oy + l.height
        c, r, _, _ = local(l, col, row, px, py)
        return hit(l, c, r, 0, 0, cols, rows) || l
      end
      @layers.reverse_each do |l|
        next unless l.visible?
        next if l.apart.popup?
        ox, oy = l.origin
        padx = l.padding / @cell_pixels[0]
        pady = l.padding / @cell_pixels[1]
        next unless ox - padx <= fx < ox + l.width + padx && oy - pady <= fy < oy + l.height + pady
        c, r, _, _ = local(l, col, row, px, py)
        return hit(l, c, r, 0, 0, cols, rows) || l
      end
      hit(root, col, row, 0, 0, cols, rows)
    end

    # The point *col*, *row*, *px*, *py* in the cells of *r*'s layer, which
    # its offset moves.
    private def local(r : Region, col : Int32, row : Int32, px : Float64,
                      py : Float64) : {Int32, Int32, Float64, Float64}
      return {col, row, px, py} unless l = r.layer
      ox, oy = l.offset
      return {col, row, px, py} if ox == 0 && oy == 0
      fx = col + px - ox
      fy = row + py - oy
      c = fx.floor
      w = fy.floor
      {c.to_i, w.to_i, fx - c, fy - w}
    end

    private def new_layer(name : String, focusable : Bool, background : Style, radius : Int32, shadow : Int32,
                          blur : Int32, padding : Int32, border : Color | String | Int | Nil,
                          opacity : Float64) : Layer
      raise ArgumentError.new("a region named #{name.inspect} exists") if @regions.has_key?(name)
      l = Layer.new(self, name, root, focusable, background, radius: Math.max(radius, 0),
        shadow: Math.max(shadow, 0), blur: Math.max(blur, 0), padding: Math.max(padding, 0),
        border: border.try { |c| Style.color(c) }, opacity: opacity.clamp(0.0, 1.0))
      @regions[name] = l
      @layers << l
      invalidate
      l
    end

    protected def restack(layer : Layer, top : Bool) : Nil
      return unless @layers.delete(layer)
      top ? @layers.push(layer) : @layers.unshift(layer)
      invalidate
    end

    private def focusable(r : Region) : Region?
      x = r
      while x
        return x if x.focusable?
        x = x.parent
      end
    end

    private def hit(r : Region, col : Int32, row : Int32, x0 : Int32, y0 : Int32, x1 : Int32, y1 : Int32) : Region?
      return unless r.visible?
      sx = r.screen_x
      sy = r.screen_y
      x0 = Math.max(x0, sx)
      y0 = Math.max(y0, sy)
      x1 = Math.min(x1, sx + r.width)
      y1 = Math.min(y1, sy + r.height)
      return unless x0 <= col < x1 && y0 <= row < y1
      r.reverse_each_child do |c|
        if found = hit(c, col, row, x0, y0, x1, y1)
          return found
        end
      end
      r
    end

    private def collect_focusable(r : Region, list : Array(Region)) : Nil
      return unless r.visible?
      list << r if r.focusable? && !r.same?(root)
      r.each_child { |c| collect_focusable(c, list) }
    end
  end
end
