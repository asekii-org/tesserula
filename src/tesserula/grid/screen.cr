module Tesserula::Grid
  # :nodoc:
  # One pane flattened for drawing: the base of the surface or a layer.
  # Holds every visible region's cells, clipped to its ancestors, as
  # resolved `Render::Ink`, the big texts with the rows they may draw on,
  # the images, the regions drawn scrolled by part of a row and the focused
  # region's cursor. Rows are flattened again only when their cells were
  # written since the last time, or the regions, the theme or the styles
  # changed.
  class Screen
    alias Ink = Render::Ink

    # Regions drawn scrolled by part of a row, at most: the renderer's
    # background pass takes no more.
    MAX_SLIDES = 4

    # A big text and the rows, top inclusive and bottom exclusive, its
    # region shows.
    record Big, block : Render::Block, top : Int32, bottom : Int32, owner : Int32 = -1

    # The cursor's cell, shape, whether it is drawn solid and its color
    # (RGBA), moved *dx*, *dy* pixels and clipped to the cells *clip* (x0,
    # y0, x1, y1).
    record Caret, x : Int32, y : Int32, shape : CursorShape, solid : Bool, rgba : UInt32, dx : Int32, dy : Int32,
      clip : {Int32, Int32, Int32, Int32}

    # Cells *x0*...*x1*, *y0*...*y1* drawn *dx* or *dy* pixels moved, the
    # lines of *edge* (each `#cols` wide) showing in the gap: one row when
    # moved up or down, a row per cell row holding the column at the side
    # that uncovers when moved sideways.
    record Slide, x0 : Int32, y0 : Int32, x1 : Int32, y1 : Int32, dx : Int32, dy : Int32,
      edge : Array(Slice(Ink))

    # Where a drawn region shows: cells *x0*...*x1*, *y0*...*y1* take those of
    # its canvas *dx*, *dy* further, *blank* outside the canvas's *cols* x
    # *rows*. *glyphs*: it has vector glyphs of its own.
    private record Spot, region : Region, x0 : Int32, y0 : Int32, x1 : Int32, y1 : Int32, dx : Int32, dy : Int32,
      cols : Int32, rows : Int32, blank : Cell, glyphs : Bool

    getter cols = 0
    getter rows = 0
    getter inks = Slice(Ink).empty
    # The rows flattened again since the pane drawing them reset their flag.
    getter changed = Slice(Bool).empty
    getter bigs = [] of Big
    getter caret : Caret? = nil
    # The hollow cursors of regions without the focus that keep theirs
    # (`Region#idle_cursor?`).
    getter idle_carets = [] of Caret
    getter slides = [] of Slide
    getter views = [] of Render::ImageView
    # Vector glyphs shown, by the rune standing for them in `#inks`.
    getter vectors = {} of UInt32 => ::Tesserula::Glyphs::Vector

    # Resolved styles by id; `@theme` tells when to resolve them anew.
    @looks = [] of Ink
    @theme : Theme? = nil
    @generation = 0
    # The index in `@drawn` of the region each cell shows (-1: none).
    @owners = Slice(Int32).empty
    @drawn = [] of Region
    # Where they show, now and in the last frame, and the last write to each
    # one's canvas that `@inks` has.
    @spots = [] of Spot
    @last_spots = [] of Spot
    @seen = [] of UInt64
    # Whether all rows are flattened next.
    @whole = true
    # The row whose ink holds a solid cursor.
    @solid : Int32? = nil
    # Each drawn region's clip rectangle.
    @clips = [] of {Int32, Int32, Int32, Int32}
    # The drawn region of each slide.
    @slid = [] of Int32
    # Regions scrolled by part of a row: their index.
    @candidates = [] of Int32
    # Canvas shifts: the region's index, the shift's top left on the
    # surface and the shift.
    @moves = [] of {Int32, Int32, Int32, Grid::Shift}
    # Pictures shown: the region's index, the picture, the content's offset.
    @pictures = [] of {Int32, Picture, Int32, Int32}
    # The focused region's cursor: its index and the cursor, on the surface.
    @cursor : {Int32, Cursor}? = nil
    # The idle cursors of regions without the focus, the same way.
    @idle = [] of {Int32, Cursor}
    @ox = 0
    @oy = 0
    @cw = 1
    @ch = 1
    @clear = 0_u32

    # Flattens *top* and its children, in cells of *cw* x *ch* pixels;
    # backgrounds of the *clear* color (RGBA, 0: none) are left out for the
    # pane's own background to show.
    def compose(surface : Surface, top : Region, cw : Int32, ch : Int32, clear : UInt32 = 0_u32) : Nil
      resize(top.width, top.height)
      theme = surface.theme
      styles = surface.styles
      unless theme.same?(@theme) && styles.generation == @generation
        @theme = theme
        @generation = styles.generation
        @looks.clear
        @whole = true
      end
      (@looks.size...styles.size).each { |id| @looks << styles[id.to_u16].cell(theme) }
      @cw = cw
      @ch = ch
      clear |= 0xff000000_u32 unless clear == 0
      @whole = true unless clear == @clear
      @clear = clear
      @ox = top.screen_x
      @oy = top.screen_y
      @spots, @last_spots = @last_spots, @spots
      @spots.clear
      {@bigs, @slides, @views, @drawn, @clips, @slid, @candidates, @moves, @pictures, @vectors}.each(&.clear)
      @caret = nil
      @cursor = nil
      @idle.clear
      @idle_carets.clear
      place(top, 0, 0, @cols, @rows)
      flatten
      @bigs.reject! { |big| covered?(big) }
      slide
      show_pictures
      place_caret(surface)
    end

    private def resize(cols : Int32, rows : Int32) : Nil
      return if cols == @cols && rows == @rows
      @cols = cols
      @rows = rows
      @inks = Slice(Ink).new(cols * rows, Ink.new)
      @owners = Slice(Int32).new(cols * rows, -1)
      @changed = Slice(Bool).new(rows, true)
      @whole = true
    end

    # Flattens the rows that may show other cells than in the last frame.
    private def flatten : Nil
      whole = @whole || @spots != @last_spots || @spots.any?(&.glyphs)
      @rows.times { |y| flatten(y) if whole || y == @solid || written?(y) }
      @whole = false
      @solid = nil
      @seen.clear
      @spots.each { |s| @seen << s.region.canvas.stamp }
    end

    # Whether a region showing on row *y* had the cells there written since the
    # last frame, whose regions are those of this one.
    private def written?(y : Int32) : Bool
      @spots.each_with_index do |s, i|
        return true if s.y0 <= y < s.y1 && s.region.canvas.written?(y + s.dy, @seen[i])
      end
      false
    end

    private def flatten(y : Int32) : Nil
      inks = @inks[y * @cols, @cols]
      owners = @owners[y * @cols, @cols]
      inks.fill(Ink.new)
      owners.fill(-1)
      @spots.each_with_index do |s, idx|
        next unless s.y0 <= y < s.y1
        canvas = s.region.canvas
        glyphs = s.region.glyphs if s.glyphs
        (s.x0...s.x1).each do |x|
          inks[x] = ink(cell(canvas, x + s.dx, y + s.dy, x == s.x0, x == s.x1 - 1), glyphs)
        end
        owners[s.x0, s.x1 - s.x0].fill(idx)
      end
      @changed[y] = true
    end

    # Lists what region *r* and its children show in cells *x0*...*x1*,
    # *y0*...*y1*, bottom first.
    private def place(r : Region, x0 : Int32, y0 : Int32, x1 : Int32, y1 : Int32) : Nil
      return unless r.visible?
      r.shown_lift = 0.0
      sx = r.screen_x - @ox
      sy = r.screen_y - @oy
      x0 = Math.max(x0, sx)
      y0 = Math.max(y0, sy)
      x1 = Math.min(x1, sx + r.width)
      y1 = Math.min(y1, sy + r.height)
      return if x0 >= x1 || y0 >= y1
      idx = @drawn.size
      @drawn << r
      @clips << {x0, y0, x1, y1}
      canvas = r.canvas
      dx = r.scroll_x - sx
      dy = r.scroll_y - sy
      @spots << Spot.new(r, x0, y0, x1, y1, dx, dy, canvas.cols, canvas.rows, canvas.blank,
        r.glyphs.try(&.empty?) == false)
      canvas.blocks.each do |b|
        bx = b.x - dx
        by = b.y - dy
        left, top, right, bottom = b.drawn
        next if left - dx < x0 || right - dx > x1 || bottom - dy <= y0 || top - dy >= y1
        l = @looks[b.style]
        block = Render::Block.new(bx, by, b.cols, b.rows, b.text, b.scale, l.attr, l.fg, l.ul, l.overline,
          align(b.halign), align(b.valign), b.part)
        @bigs << Big.new(block, y0, y1, idx)
      end
      canvas.pictures.each do |p|
        s = r.surface
        p.image.wake(s.object_id) { s.invalidate }
        @pictures << {idx, p, dx, dy}
      end
      @candidates << idx if r.lift > 0
      canvas.shifts.each { |s| @moves << {idx, s.x - dx, s.y - dy, s} }
      if c = r.cursor
        if r.focused?
          @cursor = {idx, c.copy_with(x: c.x - dx, y: c.y - dy)}
        elsif r.idle_cursor?
          @idle << {idx, c.copy_with(x: c.x - dx, y: c.y - dy, shape: CursorShape::Block)}
        end
      end
      r.each_child { |c| place(c, x0, y0, x1, y1) }
    end

    # Whether a region drawn later covers a cell of *big* that its own region
    # shows: a big text is drawn whole, or not at all.
    private def covered?(big : Big) : Bool
      left, top, right, bottom = big.block.drawn
      y0 = Math.max(top, big.top)
      y1 = Math.min(bottom, big.bottom)
      x0 = Math.max(left, 0)
      x1 = Math.min(right, @cols)
      (y0...y1).any? { |y| (x0...x1).any? { |x| @owners[y * @cols + x] != big.owner } }
    end

    # The cell at *x*, *y* of *canvas*, half of a wide cell blanked at the
    # clip's edges (*first*, *last*).
    private def cell(canvas : Canvas, x : Int32, y : Int32, first : Bool, last : Bool) : Cell
      cell = canvas[x, y]? || canvas.blank
      return Cell.new(style: cell.style) if (cell.wide == 2 && first) || (cell.wide == 1 && last)
      cell
    end

    # Slides the regions scrolled by part of a row and the canvas shifts
    # whose cells nothing covers; the others show at whole cells.
    private def slide : Nil
      @candidates.each do |idx|
        break if @slides.size >= MAX_SLIDES
        x0, y0, x1, y1 = @clips[idx]
        next unless owned?(idx, x0, y0, x1, y1)
        r = @drawn[idx]
        lift = (r.lift * @ch).round.to_i.clamp(0, @ch - 1)
        next if lift == 0
        @slides << Slide.new(x0, y0, x1, y1, 0, -lift, [edge(r, x0, x1, y1)])
        @slid << idx
        r.shown_lift = lift / @ch
      end
      @moves.each do |(idx, x0, y0, s)|
        break if @slides.size >= MAX_SLIDES
        x1 = x0 + s.w
        y1 = y0 + s.h
        cx0, cy0, cx1, cy1 = @clips[idx]
        next unless cx0 <= x0 && cy0 <= y0 && x1 <= cx1 && y1 <= cy1 && x0 < x1 && y0 < y1
        next if @slid.includes?(idx) || !owned?(idx, x0, y0, x1, y1)
        dx = s.dx.clamp(1 - @cw, @cw - 1)
        dy = dx == 0 ? s.dy.clamp(1 - @ch, @ch - 1) : 0
        next if dx == 0 && dy == 0
        @slides << Slide.new(x0, y0, x1, y1, dx, dy, shift_edge(@drawn[idx].glyphs, s, x0, x1, y0, y1, dx))
        @slid << idx
      end
    end

    # The lines of a shift's edge cells, placed where `Slide` takes them.
    private def shift_edge(glyphs, s : Grid::Shift, x0 : Int32, x1 : Int32, y0 : Int32, y1 : Int32,
                           dx : Int32) : Array(Slice(Ink))
      blank = Cell.new
      if dx == 0
        line = Slice(Ink).new(@cols, Ink.new)
        (x0...x1).each_with_index do |col, i|
          line[col] = ink(edge_cell(s.edge[i]? || blank, col == x0, col == x1 - 1), glyphs)
        end
        [line]
      else
        col = dx > 0 ? x0 : x1 - 1
        (y0...y1).map_with_index do |_, i|
          line = Slice(Ink).new(@cols, Ink.new)
          line[col] = ink(edge_cell(s.edge[i]? || blank, true, true), glyphs)
          line
        end
      end
    end

    private def edge_cell(cell : Cell, first : Bool, last : Bool) : Cell
      return Cell.new(style: cell.style) if (cell.wide == 2 && first) || (cell.wide == 1 && last)
      cell
    end

    # The slide moving cell *x*, *y* of drawn region *idx*.
    private def slide_at(idx : Int32, x : Int32, y : Int32) : Slide?
      @slides.each_with_index do |s, i|
        return s if @slid[i] == idx && s.x0 <= x < s.x1 && s.y0 <= y < s.y1
      end
    end

    private def owned?(idx : Int32, x0 : Int32, y0 : Int32, x1 : Int32, y1 : Int32) : Bool
      (y0...y1).all? { |row| (x0...x1).all? { |col| @owners[row * @cols + col] == idx } }
    end

    # The row of *r* that scrolls in below cells *x0*...*x1* of row *y1*.
    private def edge(r : Region, x0 : Int32, x1 : Int32, y1 : Int32) : Slice(Ink)
      line = Slice(Ink).new(@cols, Ink.new)
      dx = r.scroll_x - (r.screen_x - @ox)
      y = r.scroll_y + y1 - (r.screen_y - @oy)
      glyphs = r.glyphs
      (x0...x1).each { |col| line[col] = ink(cell(r.canvas, col + dx, y, col == x0, col == x1 - 1), glyphs) }
      line
    end

    private def show_pictures : Nil
      @pictures.each do |(idx, p, dx, dy)|
        ax, ay, aw, ah = p.area
        bx = ((ax - dx) * @cw).round.to_i
        by = ((ay - dy) * @ch).round.to_i
        bw = Math.max(((ax + aw - dx) * @cw).round.to_i - bx, 1)
        bh = Math.max(((ay + ah - dy) * @ch).round.to_i - by, 1)
        x0, y0, x1, y1 = @clips[idx]
        # The rows and columns the block shows on within the picture's cells.
        c0 = {x0, bx // @cw, p.x - dx}.max
        c1 = {x1, (bx + bw + @cw - 1) // @cw, p.x + p.cols - dx}.min
        r0 = {y0, by // @ch, p.y - dy}.max
        r1 = {y1, (by + bh + @ch - 1) // @ch, p.y + p.rows - dy}.min
        next if c0 >= c1 || r0 >= r1
        if s = slide_at(idx, c0, r0)
          src, dst = p.fit.place(p.image.width, p.image.height, bx + s.dx, by + s.dy, bw, bh)
          view(p, src, dst, {s.x0 * @cw, s.y0 * @ch, (s.x1 - s.x0) * @cw, (s.y1 - s.y0) * @ch})
        else
          src, dst = p.fit.place(p.image.width, p.image.height, bx, by, bw, bh)
          runs(idx, c0, r0, c1, r1) { |clip| view(p, src, dst, clip) }
        end
      end
    end

    # Yields the pixel rectangles of the cells region *idx* shows in cells
    # *c0*...*c1*, *r0*...*r1*: runs of columns, rows with the same runs
    # joined.
    private def runs(idx : Int32, c0 : Int32, r0 : Int32, c1 : Int32, r1 : Int32,
                     & : {Int32, Int32, Int32, Int32} ->) : Nil
      open = [] of {Int32, Int32, Int32}
      (r0..r1).each do |row|
        now = [] of {Int32, Int32}
        if row < r1
          col = c0
          while col < c1
            if @owners[row * @cols + col] == idx
              start = col
              while col < c1 && @owners[row * @cols + col] == idx
                col += 1
              end
              now << {start, col}
            else
              col += 1
            end
          end
        end
        open.reject! do |(a, b, top)|
          next false if now.includes?({a, b})
          yield({a * @cw, top * @ch, (b - a) * @cw, (row - top) * @ch})
          true
        end
        now.each { |(a, b)| open << {a, b, row} unless open.any? { |o| o[0] == a && o[1] == b } }
      end
    end

    # Shows the part of *dst* inside *clip*: the image pass draws the clip
    # and maps it into *dst*, so it must not reach past it.
    private def view(p : Picture, src : {Int32, Int32, Int32, Int32}, dst : {Int32, Int32, Int32, Int32},
                     clip : {Int32, Int32, Int32, Int32}) : Nil
      x0 = Math.max(clip[0], dst[0])
      y0 = Math.max(clip[1], dst[1])
      x1 = Math.min(clip[0] + clip[2], dst[0] + dst[2])
      y1 = Math.min(clip[1] + clip[3], dst[1] + dst[3])
      return if x0 >= x1 || y0 >= y1
      @views << Render::ImageView.new(p.image, p.layer, *src, *dst, x0, y0, x1 - x0, y1 - y0)
    end

    private def place_caret(surface : Surface) : Nil
      theme = surface.theme
      @idle.each { |(idx, c)| caret(idx, c, false, theme).try { |made| @idle_carets << made } }
      return unless focused = @cursor
      idx, cursor = focused
      solid = cursor.shape.block? && surface.active?
      return unless c = caret(idx, cursor, solid, theme)
      @caret = c
      return unless solid
      x, y = c.x, c.y
      i = y * @cols + x
      g = @inks[i]
      block = c.rgba
      # The cell's text shows in its background color, or in its own color
      # where the background looks like the cursor (a selected or reversed
      # cell).
      text = g.bg == 0 ? theme.background_rgba | 0xff000000_u32 : g.bg
      text = g.fg if alike?(text, block) && !alike?(g.fg, block)
      cursor.text_color.try { |color| text = theme.rgba(color) }
      @solid = y
      @changed[y] = true
      @inks[i] = g.copy_with(fg: text, bg: block, attr: g.attr & ~Attr::Invisible)
    end

    # Whether colors *a* and *b* (RGBA) are too close to tell apart.
    private def alike?(a : UInt32, b : UInt32) : Bool
      d = 0
      {0, 8, 16}.each { |shift| d += (((a >> shift) & 0xff).to_i - ((b >> shift) & 0xff).to_i).abs }
      d < 96
    end

    # The caret of *cursor* of region *idx*, nil where the region does not
    # show its cell.
    private def caret(idx : Int32, cursor : Cursor, solid : Bool, theme : Theme) : Caret?
      x, y, shape = cursor.x, cursor.y, cursor.shape
      clip = @clips[idx]
      x0, y0, x1, y1 = clip
      return unless x0 <= x < x1 && y0 <= y < y1 && @owners[y * @cols + x] == idx
      rgba = (cursor.color.try { |c| theme.rgba(c) } || theme.cursor_rgba) | 0xff000000_u32
      if s = slide_at(idx, x, y)
        Caret.new(x, y, shape, solid, rgba, s.dx, s.dy, {s.x0, s.y0, s.x1, s.y1})
      else
        Caret.new(x, y, shape, solid, rgba, 0, 0, clip)
      end
    end

    # The ink of *cell*; a code point *glyphs* registers stands for its
    # vector glyph by a rune past Unicode that changes with each
    # registration, so the row redraws.
    private def ink(cell : Cell, glyphs : Hash(UInt32, ::Tesserula::Glyphs::Vector)? = nil) : Ink
      l = @looks[cell.style]
      attr = l.attr
      attr |= Attr::Wide if cell.wide == 1
      attr |= Attr::Wdummy if cell.wide == 2
      bg = l.bg
      bg = 0_u32 if @clear != 0 && bg | 0xff000000_u32 == @clear
      rune = cell.rune
      if glyphs && cell.cluster.nil? && (vec = glyphs[rune]?)
        rune = 0x200000_u32 &+ vec.serial.to_u32!
        @vectors[rune] = vec
      end
      l.copy_with(rune: rune, cluster: cell.cluster, attr: attr, bg: bg)
    end

    private def align(a : Align) : UInt8
      case a
      in .start?  then 0_u8
      in .end?    then 1_u8
      in .center? then 2_u8
      end
    end
  end
end
