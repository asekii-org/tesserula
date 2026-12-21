require "./gfx"
require "./damage"

module Tesserula::Render
  # An atlas glyph on the frame.
  struct Quad
    # In `flags`: the color atlas, not coverage in the foreground.
    COLOR = 1_u32

    # Uploaded as is: declared in the order of `shaders/text.slang`'s
    # attributes (pos, rect, fg, flags), before any getter, since the first
    # declaration fixes an instance variable's place.
    @x : Int16
    @y : Int16
    @ax : UInt16
    @ay : UInt16
    @aw : UInt16
    @ah : UInt16
    @fg : UInt32
    @flags : UInt32

    getter fg : UInt32

    def initialize(@x : Int16, @y : Int16, @ax : UInt16, @ay : UInt16, @aw : UInt16, @ah : UInt16,
                   @fg : UInt32, @flags : UInt32)
    end

    def moved(dx : Int32, dy : Int32) : Quad
      Quad.new((@x + dx).to_i16!, (@y + dy).to_i16!, @ax, @ay, @aw, @ah, @fg, @flags)
    end

    def left : Int32
      @x.to_i32
    end

    def right : Int32
      @x.to_i32 + @aw.to_i32
    end

    def top : Int32
      @y.to_i32
    end

    def bottom : Int32
      @y.to_i32 + @ah.to_i32
    end
  end

  # An opaque rectangle drawn over everything, from the frame's top left.
  record Fill, x : Int32, y : Int32, w : Int32, h : Int32, rgba : UInt32

  # A smooth scroll region (OSC 2254) as the passes draw it: the cells
  # *left*..*right* x *top*..*bottom* moved *dx*, *dy* pixels, and the
  # edge rows *edge_top*..*edge_bottom* (none when *edge_top* is greater)
  # after the grid moved *ex*, *ey* pixels onto the strip the shift
  # uncovers. Positions are from the grid's top left.
  record Shift, left : Int32, top : Int32, right : Int32, bottom : Int32, dx : Int32, dy : Int32,
    edge_top : Int32, edge_bottom : Int32, ex : Int32, ey : Int32 do
    def includes?(col : Int32, row : Int32) : Bool
      @left <= col <= @right && @top <= row <= @bottom
    end

    def edge?(row : Int32) : Bool
      @edge_top <= row <= @edge_bottom
    end

    # The region's rectangle in frame pixels, for *cw* x *ch* cells and the
    # grid at *border*.
    def rect(cw : Int32, ch : Int32, border : {Int32, Int32}) : Rect
      Rect.new(border[0] + @left * cw, border[1] + @top * ch, (@right - @left + 1) * cw, (@bottom - @top + 1) * ch)
    end
  end

  # What the frame shows, kept between frames: each row's drawing, the
  # cell backgrounds and what changed. Plain data, no GL.
  class Scene
    # Glyphs from the atlases, sprites and decorations.
    getter rows = [] of Array(Quad)
    # Slug's glyphs.
    getter text = [] of Array(Instance)
    # Slug's glyphs cut to their row: parts of taller text.
    getter clipped = [] of Array(Instance)
    # The pixel columns, left and right, each of `clipped` is cut to.
    getter clip_x = [] of Array({Int32, Int32})
    # Whether `rows`, `text`, `clipped` or `bg` changed since `GPU` last took them.
    property? changed = true
    # Pixels each row's drawing reaches, from the grid's top: its cells and
    # glyphs reaching out of them.
    getter extents = [] of {Int32, Int32}
    # Rows drawn with something that stays put when the text moves (cursors,
    # hover, selection, search hits, the status line).
    getter volatile = [] of Bool
    # Rows to rebuild.
    getter force = [] of Bool
    getter bg = Slice(UInt32).empty
    getter damage = Damage.new
    getter cols = 0
    getter nrows = 0
    # Rows after the grid holding the edges of `#shifts`: their drawing and
    # backgrounds follow the grid's in `rows`, `text`, `clipped`, `extents`
    # and `bg`.
    getter edges = 0
    # The smooth scroll regions drawn shifted.
    getter shifts = [] of Shift
    getter border = {0, 0}
    property cw = 1
    property ch = 1
    # Scratch of `#move`, per row of the rectangle: the source's drawing
    # moved in, the backgrounds, whether the row moves and what it reaches.
    @move_quads = [] of Array(Quad)
    @move_text = [] of Array(Instance)
    @move_bg = Slice(UInt32).empty
    @move_ok = [] of Bool
    @move_ext = [] of {Int32, Int32}

    # A new grid: every row is rebuilt.
    def resize(cols : Int32, rows : Int32, border : {Int32, Int32}) : Nil
      @border = border
      @cols = cols
      @nrows = rows
      @rows = Array.new(rows) { [] of Quad }
      @text = Array.new(rows) { [] of Instance }
      @clipped = Array.new(rows) { [] of Instance }
      @clip_x = Array.new(rows) { [] of {Int32, Int32} }
      @changed = true
      @extents = Array.new(rows) { |y| cell_band(y) }
      @volatile = Array.new(rows, false)
      @bg = Slice(UInt32).new(cols * rows, 0_u32)
      @force = Array.new(rows, true)
      @edges = 0
      @shifts = [] of Shift
    end

    def shifts=(shifts : Array(Shift)) : Array(Shift)
      unless shifts == @shifts
        @changed = true
        {@shifts, shifts}.each do |list|
          list.each { |s| @damage.band(@border[1] + s.top * @ch, @border[1] + (s.bottom + 1) * @ch) }
        end
      end
      @shifts = shifts
    end

    # Makes room for *n* edge rows after the grid.
    def edges=(n : Int32) : Int32
      return n if n == @edges
      total = @nrows + n
      while @rows.size > total
        @rows.pop
        @text.pop
        @clipped.pop
        @clip_x.pop
        @extents.pop
        @volatile.pop
      end
      while @rows.size < total
        y = @rows.size
        @rows << [] of Quad
        @text << [] of Instance
        @clipped << [] of Instance
        @clip_x << [] of {Int32, Int32}
        @extents << cell_band(y)
        @volatile << false
      end
      bg = Slice(UInt32).new(@cols * total, 0_u32)
      bg.copy_from(@bg.to_unsafe, @cols * Math.min(@nrows + @edges, total))
      @bg = bg
      @changed = true
      @edges = n
    end

    def rebuild_all : Nil
      @force.fill(true)
    end

    def cell_band(y : Int32) : {Int32, Int32}
      {y * @ch, (y + 1) * @ch}
    end

    # Damages the pixels row *y*'s quads reach; the first and the last row
    # take the border above and below the grid along.
    def damage_row(y : Int32) : Nil
      return if y >= @nrows
      top, bot = @extents[y]
      y0 = top + @border[1]
      y1 = bot + @border[1]
      y0 = Math.min(y0, 0) if y == 0
      y1 = Math.max(y1, @damage.bounds.h) if y == @nrows - 1
      @damage.band(y0, y1)
    end

    # Records what row *y* reaches: its cells, its quads and *reach*, the
    # pixels its Slug glyphs reach.
    def measure_row(y : Int32, reach : {Int32, Int32}? = nil) : Nil
      top, bot = cell_band(y)
      if reach
        top = Math.min(top, reach[0])
        bot = Math.max(bot, reach[1])
      end
      @rows[y].each do |q|
        top = Math.min(top, q.top)
        bot = Math.max(bot, q.bottom)
      end
      @extents[y] = {top, bot}
    end

    # Moves the drawing of rows *top*..*bot* with the text (row y takes row
    # y + n's), so rows the terminal does not report dirty stay valid; rows
    # coming in, and rows whose drawing had something that stays put, are
    # rebuilt. *rebuild*: all of them are, nothing moves.
    def shift(top : Int32, bot : Int32, n : Int32, rebuild : Bool = false) : Nil
      bot = Math.min(bot, @nrows - 1)
      count = bot - top + 1
      k = n.abs
      return if top < 0 || k == 0 || k >= count
      if rebuild
        (top..bot).each { |y| @force[y] = true }
        return
      end
      (top..bot).each { |y| damage_row(y) }
      dy = -n * @ch
      slide(@rows, top, bot, n) { |row| row.map!(&.moved(0, dy)) }
      slide(@text, top, bot, n) { |row| Scene.move(row, 0, dy) }
      slide(@clipped, top, bot, n) { |row| Scene.move(row, 0, dy) }
      slide(@clip_x, top, bot, n) { }
      @changed = true
      vol = @volatile
      ext = @extents
      moved = n > 0 ? (top..bot - k) : (top + k..bot)
      (n > 0 ? moved.each : moved.reverse_each).each do |y|
        from = y + n.sign * k
        vol[y] = vol[from] || @force[from]
        t, b = ext[from]
        ext[y] = {t + dy, b + dy}
      end
      incoming = n > 0 ? (bot - k + 1..bot) : (top...top + k)
      incoming.each do |y|
        vol[y] = true
        ext[y] = cell_band(y)
      end
      if n > 0
        (@bg.to_unsafe + top * @cols).move_from(@bg.to_unsafe + (top + k) * @cols, (count - k) * @cols)
      else
        (@bg.to_unsafe + (top + k) * @cols).move_from(@bg.to_unsafe + top * @cols, (count - k) * @cols)
      end
      (top..bot).each do |y|
        @force[y] = true if vol[y]
        damage_row(y)
      end
    end

    # Moves the drawing of the cells a `Terminal::Move` moved: columns
    # *left*..*right* of rows *top*..*bottom* take what cell (x + *dx*,
    # y + *dy*) showed; with *scroll* the rectangle is its own source and
    # cells whose source lies outside it are blank. Rows the terminal does
    # not report dirty stay valid. Rows whose drawing reaches across the
    # edges of the parts, has something that stays put or cut parts of
    # taller text are rebuilt. *rebuild*: all of them are, nothing moves.
    def move(left : Int32, top : Int32, right : Int32, bottom : Int32, dx : Int32, dy : Int32, scroll : Bool,
             rebuild : Bool = false) : Nil
      bot = Math.min(bottom, @nrows - 1)
      right = Math.min(right, @cols - 1)
      return if top < 0 || left < 0 || top > bot || left > right
      if rebuild
        (top..bot).each { |y| @force[y] = true }
        return
      end
      count = bot - top + 1
      w = right - left + 1
      x0 = left * @cw
      x1 = (right + 1) * @cw
      # The columns that get the source's cells.
      ra, rb = scroll ? {Math.max(left, left - dx), Math.min(right, right - dx)} : {left, right}
      sx0 = (ra + dx) * @cw
      sx1 = (rb + dx + 1) * @cw
      mx = -dx * @cw
      my = -dy * @ch
      grow_moves(count, w)
      count.times do |i|
        y = top + i
        sy = y + dy
        quads = @move_quads[i].clear
        text = @move_text[i].clear
        ok = settled?(y) && apart?(@rows[y], x0, x1) && apart?(@text[y], x0, x1)
        given = ra <= rb && (scroll ? top <= sy <= bot : 0 <= sy < @nrows)
        if ok && given
          ok = settled?(sy) && take(@rows[sy], sx0, sx1, quads) { |q| q.moved(mx, my) } &&
               take(@text[sy], sx0, sx1, text) { |t| Scene.moved(t, mx, my) }
        end
        @move_ok[i] = ok
        next unless ok
        cells = @move_bg[i * w, w]
        left.upto(right) do |x|
          cells[x - left] = given && ra <= x <= rb ? @bg[sy * @cols + x + dx] : 0_u32
        end
        t, b = @extents[y]
        if given
          st, sb = @extents[sy]
          t = Math.min(t, st + my)
          b = Math.max(b, sb + my)
        end
        @move_ext[i] = {t, b}
      end
      count.times do |i|
        y = top + i
        damage_row(y)
        unless @move_ok[i]
          @force[y] = true
          next
        end
        @rows[y].reject! { |q| x0 <= q.left && q.right <= x1 }
        @rows[y].concat(@move_quads[i])
        @text[y].reject! do |t|
          lo, hi = Scene.span(t)
          x0 <= lo && hi <= x1
        end
        @text[y].concat(@move_text[i])
        @bg[y * @cols + left, w].copy_from(@move_bg[i * w, w])
        @extents[y] = @move_ext[i]
        damage_row(y)
      end
      @changed = true
    end

    # Whether row *y*'s drawing moves with its text: nothing in it stays
    # put, cuts taller text or waits to be rebuilt.
    private def settled?(y : Int32) : Bool
      !@force[y] && !@volatile[y] && @clipped[y].empty?
    end

    # Whether each of *list*'s quads lies inside pixels *x0*...*x1* or
    # outside them.
    private def apart?(list : Array(Quad), x0 : Int32, x1 : Int32) : Bool
      list.all? { |q| q.right <= x0 || q.left >= x1 || (x0 <= q.left && q.right <= x1) }
    end

    # :ditto:
    private def apart?(list : Array(Instance), x0 : Int32, x1 : Int32) : Bool
      list.all? do |t|
        lo, hi = Scene.span(t)
        hi <= x0 || lo >= x1 || (x0 <= lo && hi <= x1)
      end
    end

    # Adds the block's value for each of *list*'s items inside pixels
    # *x0*...*x1* to *into*; false when one reaches across them.
    private def take(list : Array(Quad), x0 : Int32, x1 : Int32, into : Array(Quad), & : Quad -> Quad) : Bool
      list.each do |q|
        next if q.right <= x0 || q.left >= x1
        return false unless x0 <= q.left && q.right <= x1
        into << yield q
      end
      true
    end

    # :ditto:
    private def take(list : Array(Instance), x0 : Int32, x1 : Int32, into : Array(Instance),
                     & : Instance -> Instance) : Bool
      list.each do |t|
        lo, hi = Scene.span(t)
        next if hi <= x0 || lo >= x1
        return false unless x0 <= lo && hi <= x1
        into << yield t
      end
      true
    end

    # Room in the scratch of `#move` for *count* rows of *w* columns.
    private def grow_moves(count : Int32, w : Int32) : Nil
      while @move_quads.size < count
        @move_quads << [] of Quad
        @move_text << [] of Instance
      end
      @move_ok = Array.new(count, false) if @move_ok.size < count
      @move_ext = Array.new(count, {0, 0}) if @move_ext.size < count
      @move_bg = Slice(UInt32).new(count * w, 0_u32) if @move_bg.size < count * w
    end

    # Moves the rows of *list* in *top*..*bot* by *n* like the text; rows
    # coming in are the emptied ones going out. The block gets each row moved.
    private def slide(list : Array(Array(T)), top : Int32, bot : Int32, n : Int32, & : Array(T) ->) : Nil forall T
      k = n.abs
      if n > 0
        spare = list[top, k]
        (top..bot - k).each do |y|
          list[y] = list[y + k]
          yield list[y]
        end
        k.times { |i| list[bot - k + 1 + i] = spare[i].clear }
      else
        spare = list[bot - k + 1, k]
        bot.downto(top + k) do |y|
          list[y] = list[y - k]
          yield list[y]
        end
        k.times { |i| list[top + i] = spare[i].clear }
      end
    end

    # Moves Slug's glyphs *dx* pixels right and *dy* down.
    def self.move(row : Array(Instance), dx : Int32, dy : Int32) : Nil
      row.map! { |i| Scene.moved(i, dx, dy) }
    end

    def self.moved(i : Instance, dx : Int32, dy : Int32) : Instance
      origin = i.origin
      origin[0] += dx
      origin[1] += dy
      i.origin = origin
      i
    end

    # The pixels Slug's glyph *i* reaches from left to right.
    def self.span(i : Instance) : {Float32, Float32}
      rect = i.rect
      a = i.xform[0]
      c = i.xform[2]
      lo = hi = a * rect[0] + c * rect[1]
      {a * rect[0] + c * rect[3], a * rect[2] + c * rect[1], a * rect[2] + c * rect[3]}.each do |x|
        lo = Math.min(lo, x)
        hi = Math.max(hi, x)
      end
      x = i.origin[0]
      {x + lo - i.dilation, x + hi + i.dilation}
    end
  end
end
