require "unicode_width"

module Tesserula::Grid
  # Returns drawing operations on a region's cells, given to the block of
  # `Region#paint`.
  #
  # Coordinates are cells of the region's content, top left 0, 0; drawing
  # outside it is cut off. *tag* marks the cells for pointer events
  # (`Event::Pointer#tag`); 0 marks nothing.
  #
  # ```
  # region.paint do |p|
  #   p.clear
  #   p.text(1, 0, "Inbox", Style.new(bold: true))
  #   p.fill(0, 1, p.width, 1, '─', Style.new(fg: 8))
  # end
  # ```
  struct Painter
    private CLUSTERS = UnicodeWidth::Policy.new

    # :nodoc:
    def initialize(@canvas : Canvas, @styles : Styles, @background : Style)
    end

    # Returns the content's width in cells.
    def width : Int32
      @canvas.cols
    end

    # Returns the content's height in cells.
    def height : Int32
      @canvas.rows
    end

    # Writes *text* on row *y* from column *x* and returns the columns it
    # took. Control characters take none.
    def text(x : Int32, y : Int32, text : String, style : Style = @background, tag : UInt32 = 0_u32) : Int32
      id = @styles.intern(style)
      cx = x
      UnicodeWidth.each_cluster(text, CLUSTERS) do |offset, size, w|
        next if w == 0
        put_cluster(cx, y, text.byte_slice(offset, size), w, id, tag)
        cx += w
      end
      cx - x
    end

    # Writes *char* at *x*, *y* and returns the columns it took.
    def put(x : Int32, y : Int32, char : Char | String, style : Style = @background, tag : UInt32 = 0_u32) : Int32
      text(x, y, char.to_s, style, tag)
    end

    # Fills the *w* x *h* cells at *x*, *y* with *char*.
    def fill(x : Int32, y : Int32, w : Int32, h : Int32, char : Char = ' ', style : Style = @background,
             tag : UInt32 = 0_u32) : Nil
      id = @styles.intern(style)
      cw = UnicodeWidth.of(char.ord.to_u32).clamp(1, 2)
      cluster = char.to_s
      x0 = Math.max(x, 0)
      x1 = Math.min(x + w, width)
      (Math.max(y, 0)...Math.min(y + h, height)).each do |cy|
        cx = x0
        while cx + cw <= x1
          put_cluster(cx, cy, cluster, cw, id, tag)
          cx += cw
        end
        (cx...x1).each { |rest| @canvas.set(rest, cy, Cell.new(style: id, tag: tag)) }
      end
    end

    # Blanks every cell with *style* and removes the big texts and images.
    def clear(style : Style = @background) : Nil
      @canvas.clear(Cell.new(style: @styles.intern(style)))
    end

    # Writes *text* into the *w* columns from *x*, *y* on, breaking lines
    # at spaces and newlines (inside words that do not fit), and returns
    # the rows it took.
    def wrap(x : Int32, y : Int32, w : Int32, text : String, style : Style = @background, tag : UInt32 = 0_u32) : Int32
      return 0 if w <= 0
      row = 0
      text.each_line(chomp: true) do |line|
        col = 0
        line.split(' ').each_with_index do |word, i|
          ww = UnicodeWidth.of(word, CLUSTERS)
          if i > 0
            if col + 1 + ww <= w
              col += 1
            else
              row += 1
              col = 0
            end
          end
          if ww <= w - col
            text(x + col, y + row, word, style, tag)
            col += ww
            next
          end
          UnicodeWidth.each_cluster(word, CLUSTERS) do |offset, size, cw|
            next if cw == 0
            if col + cw > w
              row += 1
              col = 0
            end
            text(x + col, y + row, word.byte_slice(offset, size), style, tag)
            col += cw
          end
        end
        row += 1
      end
      row
    end

    # Draws *text* at *scale* times the font size in the block of *w* x *h*
    # cells at *x*, *y*, aligned by *halign* and *valign* and shrunk to
    # fit. The block's cells are blanked with *style*.
    def big(x : Int32, y : Int32, w : Int32, h : Int32, text : String, scale : Float64 = 2.0,
            style : Style = @background, halign : Align = Align::Center, valign : Align = Align::Center,
            tag : UInt32 = 0_u32) : Nil
      return if w <= 0 || h <= 0 || text.empty?
      return unless x >= 0 && y >= 0 && x + w <= width && y + h <= height
      fill(x, y, w, h, ' ', style, tag)
      @canvas.blocks.reject! { |b| b.x < x + w && x < b.x + b.cols && b.y < y + h && y < b.y + b.rows }
      @canvas.blocks << BigText.new(x, y, w, h, text, scale, @styles.intern(style), halign, valign)
    end

    # Shows *image* in the block of *w* x *h* cells at *x*, *y*, fit by
    # *fit*, over the cells' backgrounds and under their text. Replaces
    # the images it overlaps.
    #
    # The cells keep their text and style; a nonzero *tag* is set on them.
    # The block must fit the region's content, or nothing is painted.
    def image(x : Int32, y : Int32, w : Int32, h : Int32, image : Image, fit : Fit = Fit::Contain,
              tag : UInt32 = 0_u32) : Nil
      return if w <= 0 || h <= 0
      return unless x >= 0 && y >= 0 && x + w <= width && y + h <= height
      @canvas.pictures.reject!(&.overlaps?(x, y, w, h))
      @canvas.pictures << Picture.new(x, y, w, h, image.image, fit, {x.to_f, y.to_f, w.to_f, h.to_f})
      return if tag == 0
      h.times do |dy|
        w.times do |dx|
          i = (y + dy) * @canvas.cols + x + dx
          @canvas.cells[i] = @canvas.cells[i].copy_with(tag: tag)
        end
      end
    end

    # Shows *image* in the block of *w* x *h* cells at *x*, *y*, given in
    # fractions of a cell so it lands on any pixel, fit by *fit*, over the
    # cells' backgrounds and under their text: sprites, cursors, images
    # that slide. Adds to the images already there, drawn after them;
    # one at the same block is replaced, and `#clear` removes them all.
    #
    # The part outside the region's content is left out.
    def image(x : Float64, y : Float64, w : Float64, h : Float64, image : Image, fit : Fit = Fit::Contain) : Nil
      return unless w > 0 && h > 0
      c0 = Math.max(x.floor.to_i, 0)
      r0 = Math.max(y.floor.to_i, 0)
      c1 = Math.min((x + w).ceil.to_i, width)
      r1 = Math.min((y + h).ceil.to_i, height)
      return if c0 >= c1 || r0 >= r1
      area = {x, y, w, h}
      @canvas.pictures.reject!(&.area.==(area))
      @canvas.pictures << Picture.new(c0, r0, c1 - c0, r1 - r0, image.image, fit, area)
    end

    private def put_cluster(x : Int32, y : Int32, cluster : String, w : Int32, id : UInt16, tag : UInt32) : Nil
      return unless 0 <= y < height
      return if x < 0 || x + w > width
      rune = cluster[0].ord.to_u32
      text = cluster.size > 1 ? cluster : nil
      if w == 2
        @canvas.set(x, y, Cell.new(rune, text, id, 1_u8, tag))
        @canvas.set(x + 1, y, Cell.new(0x20_u32, nil, id, 2_u8, tag))
      else
        @canvas.set(x, y, Cell.new(rune, text, id, 0_u8, tag))
      end
    end
  end

  # :nodoc:
  # The styles of a surface, numbered as cells keep them.
  class Styles
    @list : Array(Style) = [Style.new]
    @ids : Hash(Style, UInt16) = {Style.new => 0_u16}

    def size : Int32
      @list.size
    end

    def intern(style : Style) : UInt16
      @ids[style]? || begin
        raise ArgumentError.new("more than 65536 styles") if @list.size > UInt16::MAX
        id = @list.size.to_u16
        @list << style
        @ids[style] = id
      end
    end

    def [](id : UInt16) : Style
      @list[id]
    end

    # Counts the times `#compact` renumbered the styles.
    getter generation = 0

    # Keeps the default style and those in *used*, renumbered in order, and
    # returns the new id of each old one (0 for those dropped).
    def compact(used : Set(UInt16)) : Slice(UInt16)
      map = Slice(UInt16).new(@list.size, 0_u16)
      list = [Style.new]
      ids = {Style.new => 0_u16}
      @list.each_with_index do |style, i|
        next if i == 0 || !used.includes?(i.to_u16)
        id = list.size.to_u16
        map[i] = id
        ids[style] = id
        list << style
      end
      @list = list
      @ids = ids
      @generation += 1
      map
    end
  end
end
