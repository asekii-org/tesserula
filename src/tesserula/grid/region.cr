module Tesserula::Grid
  # Shapes of a region's text cursor.
  enum CursorShape : UInt8
    Block
    Bar
    Underline
  end

  # Returns the colors a mouse pointer shows in: its body in *foreground*, its
  # outline in *background*.
  record PointerColors, foreground : Palette::RGB, background : Palette::RGB

  # Returns where a region's text cursor is, in its content, its shape, its
  # color, nil for the theme's, and the color of the text under a block, nil
  # for the cell's background.
  record Cursor, x : Int32, y : Int32, shape : CursorShape = CursorShape::Block, color : Color? = nil,
    text_color : Color? = nil

  # Returns a named rectangle of cells on a `Surface`: it keeps what was
  # painted into it, gets events, and holds child regions drawn over it.
  #
  # A region's position is in cells of its parent's area, its content may
  # be larger than its area and scrolls in it. Children are clipped to
  # their parent and later children are drawn over earlier ones.
  #
  # ```
  # list = surface.root.add("list", focusable: true) { |w, h| {0, 0, w // 3, h} }
  # list.draw { |p| items.each_with_index { |s, i| p.text(0, i, s, tag: i.to_u32 + 1) } }
  # list.on(Event::Click) { |ev| select(ev.tag) }
  # ```
  class Region
    include ActionScope

    getter surface : Surface
    getter name : String
    getter parent : Region?
    getter x = 0
    getter y = 0
    getter width = 0
    getter height = 0
    getter scroll_x = 0
    # Returns the first content row in view, the one partly scrolled out
    # while scrolling smoothly.
    getter scroll_y = 0
    getter? visible = true
    getter? focusable : Bool
    getter background : Style
    getter cursor : Cursor? = nil
    # Whether the region's cursor shows as a hollow block while another
    # region has the focus, as a terminal's does; false hides it then.
    getter? idle_cursor = false
    # Returns the mouse pointer shape over the region; nil takes the
    # parent's.
    getter pointer : PointerShape? = nil
    # Returns the colors of the mouse pointer over the region, nil for the
    # parent's.
    getter pointer_colors : PointerColors? = nil

    @children = [] of Region
    @handlers = [] of Proc(Event, Nil)
    @layout : Proc(Int32, Int32, {Int32, Int32, Int32, Int32})? = nil
    @drawer : Proc(Painter, Nil)? = nil
    @content : {Int32, Int32}? = nil
    @canvas : Canvas
    # How far row `#scroll_y` is scrolled out, from 0.0 to 1.0.
    @lift = 0.0
    # A smooth scroll under way: from and to rows, its start time.
    @glide : {Float64, Float64, Float64?}? = nil

    # How long smooth scrolling takes, in milliseconds.
    private GLIDE_TIME = 150.0

    # :nodoc:
    def initialize(@surface : Surface, @name : String, @parent : Region?, @focusable : Bool, @background : Style)
      @canvas = Canvas.new(0, 0)
      @canvas.blank = Cell.new(style: @surface.styles.intern(@background))
    end

    # :nodoc:
    getter canvas : Canvas

    # :nodoc:
    getter keymap : Keymap { Keymap.new }

    # :nodoc:
    # Vector glyphs registered for this region's text (glyph protocol),
    # by code point; the owner invalidates the surface after changing it.
    property glyphs : Hash(UInt32, ::Tesserula::Glyphs::Vector)? = nil

    # :nodoc:
    # The part of a row the content is drawn scrolled up by, set when the
    # surface is drawn (0.0 when it is drawn at whole rows).
    property shown_lift = 0.0

    # :nodoc:
    # How far row `#scroll_y` is scrolled out, from 0.0 to 1.0.
    def lift : Float64
      @lift
    end

    # :nodoc:
    def keymap? : Keymap?
      @keymap
    end

    # Returns the child regions, bottom first.
    def children : Array(Region)
      @children.dup
    end

    # Returns the width of the content in cells.
    def content_width : Int32
      @canvas.cols
    end

    # Returns the height of the content in cells.
    def content_height : Int32
      @canvas.rows
    end

    # Returns the column of the surface the region's left edge is on.
    def screen_x : Int32
      (@parent.try(&.screen_x) || 0) + @x
    end

    # Returns the row of the surface the region's top edge is on.
    def screen_y : Int32
      (@parent.try(&.screen_y) || 0) + @y
    end

    # Adds a child region named *name* at *x*, *y* of *width* x *height*
    # cells and returns it.
    #
    # Raises `ArgumentError` when the surface has a region named *name*.
    def add(name : String, x : Int32, y : Int32, width : Int32, height : Int32, *, focusable : Bool = false,
            background : Style = @background) : Region
      child = @surface.create(name, self, focusable, background)
      @children << child
      child.place(x, y, width, height)
      child
    end

    # Adds a child region named *name* placed by *layout* and returns it.
    #
    # *layout* gets this region's width and height and returns the child's
    # x, y, width and height; it runs now and whenever this region resizes.
    # Raises `ArgumentError` when the surface has a region named *name*.
    def add(name : String, *, focusable : Bool = false, background : Style = @background,
            &layout : Int32, Int32 -> {Int32, Int32, Int32, Int32}) : Region
      child = @surface.create(name, self, focusable, background)
      @children << child
      child.layout(&layout)
      child
    end

    # Removes this region and its children from the surface.
    #
    # Raises `ArgumentError` for the root region.
    def remove : Nil
      parent = @parent || raise ArgumentError.new("cannot remove the root region")
      parent.detach(self)
      @surface.forget(self)
      @surface.invalidate
    end

    # Places the region by *layout* now and whenever its parent resizes.
    def layout(&layout : Int32, Int32 -> {Int32, Int32, Int32, Int32}) : Nil
      @layout = layout
      relayout
    end

    # Moves the region to *x*, *y* of its parent's area.
    def move(x : Int32, y : Int32) : Nil
      place(x, y, @width, @height)
    end

    # Resizes the region to *width* x *height* cells.
    def resize(width : Int32, height : Int32) : Nil
      place(@x, @y, width, height)
    end

    # Moves and resizes the region in one step.
    def place(x : Int32, y : Int32, width : Int32, height : Int32) : Nil
      width = Math.max(width, 0)
      height = Math.max(height, 0)
      resized = width != @width || height != @height
      return unless resized || x != @x || y != @y
      @x = x
      @y = y
      @width = width
      @height = height
      @surface.invalidate
      return unless resized
      @canvas.resize(*(@content || {width, height}))
      clamp_scroll
      @children.each(&.relayout)
      @drawer.try { |d| d.call(painter) }
      @surface.deliver(Event::Resize.new(self, width, height))
    end

    # Sets the content to *width* x *height* cells, larger than the area to
    # scroll; nil makes it follow the area's size.
    def content_size=(size : {Int32, Int32}?) : {Int32, Int32}?
      @content = size
      @canvas.resize(*(size || {@width, @height}))
      clamp_scroll
      @drawer.try { |d| d.call(painter) }
      @surface.invalidate
      size
    end

    # Returns the content row at the top of the area, fractional while
    # scrolled by part of a row.
    def scroll_top : Float64
      @scroll_y + @lift
    end

    # Returns whether a smooth scroll is under way.
    def scrolling? : Bool
      !@glide.nil?
    end

    # Scrolls the content so that column *x* and row *y* are at the area's
    # top left, kept within the content. *y* may be fractional to scroll by
    # part of a row; *smooth* glides there over a few frames.
    def scroll_to(x : Int32, y : Number, smooth : Bool = false) : Nil
      x = x.clamp(0, Math.max(content_width - @width, 0))
      top = y.to_f.clamp(0.0, Math.max(content_height - @height, 0).to_f)
      unless x == @scroll_x
        @scroll_x = x
        @surface.invalidate
      end
      if smooth && top != scroll_top
        @glide = {scroll_top, top, nil}
        @surface.glide(self)
      else
        @glide = nil
        self.top = (top - top.round).abs < 1e-6 ? top.round : top
      end
    end

    # Scrolls the content by *dx* columns and *dy* rows; a smooth scroll
    # under way moves its destination.
    def scroll_by(dx : Int32, dy : Number, smooth : Bool = false) : Nil
      from = @glide.try(&.[1]) || scroll_top
      scroll_to(@scroll_x + dx, from + dy.to_f, smooth)
    end

    # Shows or hides the region and its children.
    def visible=(visible : Bool) : Bool
      unless visible == @visible
        @visible = visible
        @surface.invalidate
        @surface.focus(nil) if !visible && (f = @surface.focused) && f.inside?(self)
      end
      visible
    end

    def focusable=(@focusable : Bool) : Bool
    end

    # Sets the style blank cells take: cleared cells, cells the content
    # grows by and the painter's default.
    def background=(style : Style) : Style
      @background = style
      @canvas.blank = Cell.new(style: @surface.styles.intern(style))
      style
    end

    # Draws the region over its siblings.
    def raise_to_top : Nil
      @parent.try &.restack(self, true)
    end

    # Draws the region under its siblings.
    def lower_to_bottom : Nil
      @parent.try &.restack(self, false)
    end

    # Gives the region the keyboard focus.
    def focus : Nil
      @surface.focus(self)
    end

    def focused? : Bool
      @surface.focused.same?(self)
    end

    # Whether this region is *other* or lies inside it.
    def inside?(other : Region) : Bool
      r = self
      while r
        return true if r.same?(other)
        r = r.parent
      end
      false
    end

    # Shows the text cursor at *cursor* while the region has the focus,
    # and hollow while it has not if `#idle_cursor?`; nil hides it.
    def cursor=(cursor : Cursor?) : Cursor?
      unless cursor == @cursor
        @cursor = cursor
        @surface.invalidate
      end
      cursor
    end

    # Makes the cursor show as a hollow block while another region has the
    # focus (*idle*), or only while the region has it.
    def idle_cursor=(idle : Bool) : Bool
      unless idle == @idle_cursor
        @idle_cursor = idle
        @surface.invalidate if @cursor
      end
      idle
    end

    # Sets the colors of the mouse pointer over the region; nil takes the
    # parent's, at last the pointer theme's.
    def pointer_colors=(colors : PointerColors?) : PointerColors?
      unless colors == @pointer_colors
        @pointer_colors = colors
        @surface.update_pointer
      end
      colors
    end

    # Returns whether keys typed into the region go through the input method
    # while it has the focus; on by default.
    getter? input_method = true

    # Lets keys typed into the region go through the input method, or, off,
    # arrive as typed.
    def input_method=(on : Bool) : Bool
      unless on == @input_method
        @input_method = on
        @surface.invalidate
      end
      on
    end

    # Sets the mouse pointer shape over the region; nil takes the parent's.
    def pointer=(shape : PointerShape?) : PointerShape?
      unless shape == @pointer
        @pointer = shape
        @surface.update_pointer
      end
      shape
    end

    # Yields a `Painter` on the content once.
    def paint(& : Painter ->) : Nil
      yield painter
      @surface.invalidate
    end

    # Paints the content with *block* now and again whenever the region
    # resizes or `#redraw` is called.
    def draw(&block : Painter ->) : Nil
      @drawer = block
      redraw
    end

    # Runs the block given to `#draw` again.
    def redraw : Nil
      return unless d = @drawer
      d.call(painter)
      @surface.invalidate
    end

    # Calls *block* with each event of type *type* that reaches the region;
    # with *first*, before the handlers already there (see `Event#claim`).
    def on(type : T.class, *, first : Bool = false, &block : T ->) : Nil forall T
      handler = ->(ev : Event) do
        if e = ev.as?(T)
          block.call(e)
        end
        nil
      end
      first ? @handlers.unshift(handler) : @handlers.push(handler)
    end

    # Binds *keys* to the action *action* while the region or a child has
    # the focus; *args* are passed to the action.
    #
    # *keys* is a combo like `ctrl+s` or a sequence like `g g`. The action
    # need not exist yet; a key bound to an unknown one is passed on.
    def bind(keys : String, action : String, **args) : self
      bind(keys, action, Grid.args(args))
    end

    # :ditto:
    def bind(keys : String, action : String, args : Args) : self
      keymap.bind(Binding.new(keys, action, args))
      self
    end

    # Binds *keys* to *block* while the region or a child has the focus,
    # before the bindings of the keys made earlier; a block returning false
    # passes the key on to them.
    def bind(keys : String, &block : KeyEvent -> Bool) : self
      keymap.bind(Binding.new(keys, nil, function: block))
      self
    end

    # Removes the bindings of *keys* made on this region; returns how many.
    def unbind(keys : String) : Int32
      @keymap.try(&.unbind(keys)) || 0
    end

    # Returns the bindings made on this region, in the order they were made.
    def bindings : Array(Binding)
      @keymap.try(&.bindings) || [] of Binding
    end

    # Returns the region named *name* among this region's descendants.
    def find?(name : String) : Region?
      @children.each do |c|
        return c if c.name == name
        if found = c.find?(name)
          return found
        end
      end
      nil
    end

    # Returns the tag of content cell *x*, *y* (0: none or outside).
    def tag_at(x : Int32, y : Int32) : UInt32
      @canvas[x, y]?.try(&.tag) || 0_u32
    end

    # :nodoc:
    def each_child(& : Region ->) : Nil
      @children.each { |c| yield c }
    end

    # :nodoc:
    def reverse_each_child(& : Region ->) : Nil
      @children.reverse_each { |c| yield c }
    end

    # :nodoc:
    def handle(ev : Event) : Nil
      ev.current = self
      @handlers.each do |h|
        h.call(ev)
        break if ev.claimed?
      end
    end

    # :nodoc:
    # Where the region is on the surface, in cells; fractional in layers
    # moved by part of a cell.
    def origin : {Float64, Float64}
      if parent = @parent
        px, py = parent.origin
        {px + @x, py + @y}
      else
        {@x.to_f, @y.to_f}
      end
    end

    # :nodoc:
    # The layer the region is in, nil for the root's regions.
    def layer : Layer?
      @parent.try(&.layer)
    end

    # :nodoc:
    # Advances a smooth scroll to *now*; false once it ended.
    def glide(now : Float64) : Bool
      return false unless glide = @glide
      from, to, start = glide
      start ||= now
      t = Math.min((now - start) / GLIDE_TIME, 1.0)
      ease = 1.0 - (1.0 - t) ** 3
      if t >= 1.0
        @glide = nil
        self.top = to
        return false
      end
      @glide = {from, to, start}
      self.top = from + (to - from) * ease
      true
    end

    # :nodoc:
    def relayout : Nil
      return unless l = @layout
      parent = @parent
      x, y, w, h = l.call(parent ? parent.width : @width, parent ? parent.height : @height)
      place(x, y, w, h)
    end

    # :nodoc:
    def redraw_all : Nil
      @drawer.try { |d| d.call(painter) }
      @children.each(&.redraw_all)
    end

    protected def detach(child : Region) : Nil
      @children.delete(child)
    end

    protected def restack(child : Region, top : Bool) : Nil
      return unless @children.delete(child)
      top ? @children.push(child) : @children.unshift(child)
      @surface.invalidate
    end

    private def top=(top : Float64) : Float64
      row = top.floor.to_i
      lift = top - row
      unless row == @scroll_y && lift == @lift
        @scroll_y = row
        @lift = lift
        @surface.invalidate
      end
      top
    end

    # Keeps the scroll position and a smooth scroll's end within the content.
    private def clamp_scroll : Nil
      max = Math.max(content_height - @height, 0).to_f
      if glide = @glide
        from, to, start = glide
        @glide = {from, to.clamp(0.0, max), start}
      end
      x = @scroll_x.clamp(0, Math.max(content_width - @width, 0))
      unless x == @scroll_x
        @scroll_x = x
        @surface.invalidate
      end
      self.top = scroll_top.clamp(0.0, max)
    end

    private def painter : Painter
      Painter.new(@canvas, @surface.styles, @background)
    end
  end
end
