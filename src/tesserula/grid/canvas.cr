module Tesserula::Grid
  # :nodoc:
  # One cell of a region: *rune* its first code point, *cluster* the whole
  # grapheme cluster when it has more, *style* an index into the surface's
  # styles, *wide* 1 for the first and 2 for the second column of a double
  # width cell, *tag* the caller's mark for hit testing.
  record Cell, rune : UInt32 = 0x20_u32, cluster : String? = nil, style : UInt16 = 0_u16, wide : UInt8 = 0_u8,
    tag : UInt32 = 0_u32

  # :nodoc:
  # Text drawn larger than the cells in the block of *cols* x *rows* cells
  # at *x*, *y*; with *part* {column, row, columns, rows} only that
  # rectangle of the block.
  record BigText, x : Int32, y : Int32, cols : Int32, rows : Int32, text : String, scale : Float64, style : UInt16,
    halign : Align, valign : Align, part : {Int32, Int32, Int32, Int32}? = nil do
    # The cells drawn: left and top column and row, right and bottom ones
    # past them.
    def drawn : {Int32, Int32, Int32, Int32}
      if p = part
        {x + p[0], y + p[1], x + p[0] + p[2], y + p[1] + p[3]}
      else
        {x, y, x + cols, y + rows}
      end
    end

    # The row the drawn cells start at.
    def top : Int32
      drawn[1]
    end

    def overlaps?(x : Int32, y : Int32, w : Int32, h : Int32) : Bool
      x0, y0, x1, y1 = drawn
      x0 < x + w && x < x1 && y0 < y + h && y < y1
    end
  end

  # :nodoc:
  # An image fit into the block of *cols* x *rows* cells at *x*, *y*.
  # *x*, *y*, *cols*, *rows*: the cells it shows on, the rest cut off; *area*: its block in
  # fractions of cells; *layer*: what it is drawn over and under.
  record Picture, x : Int32, y : Int32, cols : Int32, rows : Int32, image : Render::Image, fit : Fit,
    area : {Float64, Float64, Float64, Float64}, layer : Render::ImageLayer = Render::ImageLayer::BelowText do
    def overlaps?(x : Int32, y : Int32, w : Int32, h : Int32) : Bool
      @x < x + w && x < @x + @cols && @y < y + h && y < @y + @rows
    end
  end

  # :nodoc:
  # The cells *x*...*x* + *w*, *y*...*y* + *h* drawn *dx* or *dy* pixels
  # (less than a cell) right or down, left or up when negative, with
  # *edge* in the strip that uncovers: a row of *w* cells when moved up or
  # down, a column of *h* cells when moved sideways. Pictures, the cursor
  # and the cells' marks move with them; the part that moves past the
  # rectangle is cut off.
  record Shift, x : Int32, y : Int32, w : Int32, h : Int32, dx : Int32, dy : Int32, edge : Array(Cell)

  # :nodoc:
  # The cells, big texts and pictures a region keeps between paints. Cells are
  # written through `#row`, `#set`, `#fill` and `#clear`, which stamp the rows
  # they touch, so `Screen` takes only those again.
  class Canvas
    getter cols : Int32
    getter rows : Int32
    # The number of the last write to the cells.
    getter stamp = 0_u64
    getter blocks = [] of BigText
    getter pictures = [] of Picture
    # Rectangles drawn moved by part of a cell, at most four per surface.
    getter shifts = [] of Shift
    # The cell new and cleared cells take.
    property blank = Cell.new

    @cells : Slice(Cell)
    # The write that touched each row last.
    @stamps : Slice(UInt64)

    def initialize(@cols : Int32, @rows : Int32)
      @cells = Slice(Cell).new(Math.max(@cols * @rows, 0), Cell.new)
      @stamps = Slice(UInt64).new(Math.max(@rows, 0), 0_u64)
      touch_all
    end

    # The cells of all rows, to read.
    def cells : Slice(Cell)
      Slice.new(@cells.to_unsafe, @cells.size, read_only: true)
    end

    # The cells of row *y*, to write.
    def row(y : Int32) : Slice(Cell)
      touch(y)
      @cells[y * @cols, @cols]
    end

    # Whether row *y* was written after write *stamp*.
    def written?(y : Int32, stamp : UInt64) : Bool
      0 <= y < @rows && @stamps[y] > stamp
    end

    private def touch(y : Int32) : Nil
      @stamps[y] = (@stamp += 1)
    end

    private def touch_all : Nil
      @stamps.fill(@stamp += 1)
    end

    # Keeps the cells that still fit; new cells are blank.
    def resize(cols : Int32, rows : Int32) : Nil
      cols = Math.max(cols, 0)
      rows = Math.max(rows, 0)
      return if cols == @cols && rows == @rows
      fresh = Slice(Cell).new(cols * rows, @blank)
      Math.min(rows, @rows).times do |y|
        Math.min(cols, @cols).times { |x| fresh[y * cols + x] = @cells[y * @cols + x] }
        if cols < @cols && cols > 0 && fresh[y * cols + cols - 1].wide == 1
          fresh[y * cols + cols - 1] = @blank
        end
      end
      @cells = fresh
      @cols = cols
      @rows = rows
      @stamps = Slice(UInt64).new(rows, 0_u64)
      touch_all
      @blocks.reject! { |b| b.drawn[2] > cols || b.drawn[3] > rows }
      @pictures.reject! { |p| p.x + p.cols > cols || p.y + p.rows > rows }
      @shifts.reject! { |s| s.x + s.w > cols || s.y + s.h > rows }
    end

    def []?(x : Int32, y : Int32) : Cell?
      @cells[y * @cols + x] if 0 <= x < @cols && 0 <= y < @rows
    end

    # Sets cell *x*, *y*, blanking the other half of a wide cell it breaks.
    def set(x : Int32, y : Int32, cell : Cell) : Nil
      return unless 0 <= x < @cols && 0 <= y < @rows
      touch(y)
      i = y * @cols + x
      old = @cells[i]
      if old.wide == 1 && x + 1 < @cols && cell.wide != 1
        @cells[i + 1] = Cell.new(style: @cells[i + 1].style)
      elsif old.wide == 2 && x > 0 && cell.wide != 2
        @cells[i - 1] = Cell.new(style: @cells[i - 1].style)
      end
      @cells[i] = cell
    end

    # Yields the style id of every cell, big text and the blank cell.
    def each_style(& : UInt16 ->) : Nil
      yield @blank.style
      @cells.each { |c| yield c.style }
      @blocks.each { |b| yield b.style }
    end

    # Renumbers the styles after `Styles#compact` returned *map*.
    def restyle(map : Slice(UInt16)) : Nil
      @blank = @blank.copy_with(style: map[@blank.style])
      @cells.map! { |c| c.copy_with(style: map[c.style]) }
      touch_all
      @blocks.map! { |b| b.copy_with(style: map[b.style]) }
    end

    # Fills every cell with *cell*.
    def fill(cell : Cell) : Nil
      @cells.fill(cell)
      touch_all
    end

    # Fills every cell with *cell* and drops the big texts and pictures.
    def clear(cell : Cell) : Nil
      fill(cell)
      @blocks.clear
      @pictures.clear
    end
  end
end
