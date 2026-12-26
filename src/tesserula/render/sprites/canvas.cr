require "../gfx"
require "./path"

module Tesserula::Render
  # :nodoc:
  # Draws sprites into an 8-bit coverage surface padded by a quarter cell on
  # each side, so shapes may overshoot the cell. Coordinates are cell
  # pixels; boxes overwrite, paths are antialiased (nonzero) and composited
  # over. The result is trimmed to its drawn pixels within the clip.
  #
  # What it draws is declared in the other files here, after Ghostty's sprite
  # font: `sprite` and `sprites` (`dsl.cr`) give code points their drawing in
  # the words of `shapes.cr`.
  class SpriteCanvas
    # Coverage of a sprite, placed from the top left of its cell.
    record Bitmap, width : Int32, height : Int32, left : Int32, top : Int32, data : Bytes

    @width = 0
    @height = 0
    @metrics : Font::Metrics

    @px = 0
    @py = 0
    @sw = 0
    @sh = 0
    @data = Bytes.empty
    # Signed area accumulation per pixel, rows of `@sw + 2`.
    @acc = Slice(Float32).empty
    # Saved coverage for inner strokes.
    @cov = Slice(Float32).empty
    @clip_left = 0
    @clip_top = 0
    @clip_right = 0
    @clip_bottom = 0
    @bold = false

    def initialize(@metrics : Font::Metrics, @line : Int32)
    end

    # Draws code point *cp* over *cells* cells, with light lines heavy
    # when *bold*; nil when no sprite draws *cp*.
    def glyph(cp : UInt32, cells : Int32, bold : Bool) : Bitmap?
      start(@metrics.cell_width * cells, bold)
      plot(cp) ? trim : nil
    end

    private def start(width : Int32, bold : Bool) : Nil
      @width = width
      @height = @metrics.cell_height
      @bold = bold
      @px = width // 4
      @py = @height // 4
      @sw = width + 2 * @px
      @sh = @height + 2 * @py
      size = @sw * @sh
      @data = Bytes.new(size) if @data.size < size
      @data[0, size].fill(0_u8)
      acc = (@sw + 2) * @sh
      @acc = Slice(Float32).new(acc) if @acc.size < acc
      @cov = Slice(Float32).new(size) if @cov.size < size
      @clip_left = @clip_top = @clip_right = @clip_bottom = 0
    end

    # Line thicknesses in pixels.
    private def light : Int32
      @bold ? 2 * @metrics.box_thickness : @metrics.box_thickness
    end

    private def heavy : Int32
      2 * @metrics.box_thickness
    end

    # Sets the box from (*x0*, *y0*) to (*x1*, *y1*) (exclusive) to *value*.
    private def box(x0 : Int32, y0 : Int32, x1 : Int32, y1 : Int32, value : UInt8 = 255_u8) : Nil
      x0, x1 = x1, x0 if x1 < x0
      y0, y1 = y1, y0 if y1 < y0
      sx0 = (x0 + @px).clamp(0, @sw)
      sx1 = (x1 + @px).clamp(0, @sw)
      sy0 = (y0 + @py).clamp(0, @sh)
      sy1 = (y1 + @py).clamp(0, @sh)
      return if sx0 >= sx1
      (sy0...sy1).each { |y| @data[y * @sw + sx0, sx1 - sx0].fill(value) }
    end

    private def rect(x : Int32, y : Int32, w : Int32, h : Int32, value : UInt8 = 255_u8) : Nil
      box(x, y, x + w, y + h, value)
    end

    # Sets the box between fractions of the cell: *x0*/*y0* round towards the
    # far edge, *x1*/*y1* towards the near one, so neighbors overlap rather
    # than leave gaps.
    private def fill(x0 : Float64, y0 : Float64, x1 : Float64, y1 : Float64, value : UInt8 = 255_u8) : Nil
      box(frac_min(x0, @width), frac_min(y0, @height), frac_max(x1, @width), frac_max(y1, @height), value)
    end

    private def frac_min(f : Float64, size : Int32) : Int32
      size - ((1 - f) * size).round(:ties_away).to_i32
    end

    private def frac_max(f : Float64, size : Int32) : Int32
      (f * size).round(:ties_away).to_i32
    end

    private def fill_path(path : SpritePath, value : UInt8 = 255_u8) : Nil
      @acc.fill(0_f32)
      path.subs.each { |s| add_poly(s.points) }
      composite(value)
    end

    private def stroke(path : SpritePath, width : Number, value : UInt8 = 255_u8) : Nil
      @acc.fill(0_f32)
      add_stroke(path, width / 2)
      composite(value)
    end

    # Strokes *path* only inside its fill, *width* wide.
    private def inner_stroke(path : SpritePath, width : Number, value : UInt8 = 255_u8) : Nil
      @acc.fill(0_f32)
      add_stroke(path, width.to_f)
      each_coverage { |i, cov| @cov[i] = cov.to_f32 }
      @acc.fill(0_f32)
      path.subs.each { |s| add_poly(s.points) }
      each_coverage { |i, cov| blend(i, Math.min(cov, @cov[i].to_f), value) }
    end

    private def line(x0 : Number, y0 : Number, x1 : Number, y1 : Number, width : Number, value : UInt8 = 255_u8) : Nil
      stroke(SpritePath.new.move_to(x0, y0).line_to(x1, y1), width, value)
    end

    private def invert : Nil
      size = @sw * @sh
      size.times { |i| @data[i] = 255_u8 - @data[i] }
    end

    private def flip_horizontal : Nil
      @sh.times { |y| @data[y * @sw, @sw].reverse! }
      @clip_left, @clip_right = @clip_right, @clip_left
    end

    # Keeps the output inside the cell.
    private def clip_to_cell : Nil
      @clip_left = @clip_right = @px
      @clip_top = @clip_bottom = @py
    end

    private def trim : Bitmap
      x0 = @clip_left
      x1 = @sw - @clip_right
      y0 = @clip_top
      y1 = @sh - @clip_bottom
      while y0 < y1 && row_empty?(y0, x0, x1)
        y0 += 1
      end
      while y1 > y0 && row_empty?(y1 - 1, x0, x1)
        y1 -= 1
      end
      while x0 < x1 && col_empty?(x0, y0, y1)
        x0 += 1
      end
      while x1 > x0 && col_empty?(x1 - 1, y0, y1)
        x1 -= 1
      end
      return Bitmap.new(0, 0, 0, 0, Bytes.empty) if x0 >= x1 || y0 >= y1
      w = x1 - x0
      h = y1 - y0
      bits = Bytes.new(w * h)
      h.times { |y| bits[y * w, w].copy_from(@data[(y0 + y) * @sw + x0, w]) }
      Bitmap.new(w, h, x0 - @px, y0 - @py, bits)
    end

    private def row_empty?(y : Int32, x0 : Int32, x1 : Int32) : Bool
      @data[y * @sw + x0, x1 - x0].all?(&.zero?)
    end

    private def col_empty?(x : Int32, y0 : Int32, y1 : Int32) : Bool
      (y0...y1).all? { |y| @data[y * @sw + x] == 0 }
    end

    # The stroke outline of every subpath of *path*, *hw* to each side, with
    # butt caps and miter joins.
    private def add_stroke(path : SpritePath, hw : Float64) : Nil
      path.subs.each do |sub|
        pts = [] of {Float64, Float64}
        sub.points.each { |p| pts << p unless pts.last? == p }
        pts.pop if sub.closed && pts.size > 1 && pts.first == pts.last
        next if pts.size < 2
        closed = sub.closed && pts.size > 2
        n = pts.size
        segs = closed ? n : n - 1
        normals = Array.new(segs) do |i|
          ax, ay = pts[i]
          bx, by = pts[(i + 1) % n]
          len = Math.hypot(bx - ax, by - ay)
          {(ay - by) / len, (bx - ax) / len}
        end
        offs = Array.new(n) do |i|
          if !closed && i == 0
            normals[0]
          elsif !closed && i == n - 1
            normals[segs - 1]
          else
            miter(normals[(i - 1) % segs], normals[i % segs])
          end
        end
        left = Array.new(n) { |i| {pts[i][0] + offs[i][0] * hw, pts[i][1] + offs[i][1] * hw} }
        right = Array.new(n) { |i| {pts[i][0] - offs[i][0] * hw, pts[i][1] - offs[i][1] * hw} }
        if closed
          add_poly(left)
          add_poly(right.reverse!)
        else
          add_poly(left.concat(right.reverse!))
        end
      end
    end

    # The offset direction at a join of segments with normals *a* and *b*;
    # past a miter limit of 10 the join is cut.
    private def miter(a : {Float64, Float64}, b : {Float64, Float64}) : {Float64, Float64}
      d = 1 + a[0] * b[0] + a[1] * b[1]
      return a if d < 0.02
      {(a[0] + b[0]) / d, (a[1] + b[1]) / d}
    end

    private def add_poly(pts : Array({Float64, Float64})) : Nil
      n = pts.size
      n.times do |i|
        ax, ay = pts[i]
        bx, by = pts[(i + 1) % n]
        add_line(ax + @px, ay + @py, bx + @px, by + @py)
      end
    end

    # Accumulates the signed area right of the edge from (*x0*, *y0*) to
    # (*x1*, *y1*) in surface pixels, cut to the surface rows; x is clamped.
    private def add_line(x0 : Float64, y0 : Float64, x1 : Float64, y1 : Float64) : Nil
      return if y0 == y1
      dir = 1.0
      if y0 > y1
        dir = -1.0
        x0, x1 = x1, x0
        y0, y1 = y1, y0
      end
      ys = Math.max(y0, 0.0)
      ye = Math.min(y1, @sh.to_f)
      return if ys >= ye
      stride = @sw + 2
      sw = @sw.to_f
      dxdy = (x1 - x0) / (y1 - y0)
      x = x0 + dxdy * (ys - y0)
      yi = ys.floor.to_i32
      while yi < ye
        dy = Math.min(yi + 1.0, ye) - Math.max(yi.to_f, ys)
        xnext = x + dxdy * dy
        d = (dy * dir).to_f32
        xa = x.clamp(0.0, sw)
        xb = xnext.clamp(0.0, sw)
        xa, xb = xb, xa if xa > xb
        base = yi * stride
        xaf = xa.floor
        xai = xaf.to_i32
        xbc = xb.ceil
        xbi = xbc.to_i32
        if xbi <= xai + 1
          xmf = (0.5 * (xa + xb) - xaf).to_f32
          @acc[base + xai] += d * (1 - xmf)
          @acc[base + xai + 1] += d * xmf
        else
          s = 1.0 / (xb - xa)
          x0f = xa - xaf
          a0 = 0.5 * s * (1 - x0f) ** 2
          x1f = xb - xbc + 1
          am = 0.5 * s * x1f ** 2
          @acc[base + xai] += d * a0
          if xbi == xai + 2
            @acc[base + xai + 1] += d * (1 - a0 - am)
          else
            a1 = s * (1.5 - x0f)
            @acc[base + xai + 1] += d * (a1 - a0)
            (xai + 2...xbi - 1).each { |xi| @acc[base + xi] += d * s }
            a2 = a1 + (xbi - xai - 3) * s
            @acc[base + xbi - 1] += d * (1 - a2 - am)
          end
          @acc[base + xbi] += d * am
        end
        x = xnext
        yi += 1
      end
    end

    # Yields each surface pixel index with its coverage (0..1) from the
    # accumulated edges.
    private def each_coverage(& : Int32, Float64 ->) : Nil
      stride = @sw + 2
      @sh.times do |y|
        sum = 0.0
        @sw.times do |x|
          sum += @acc[y * stride + x]
          yield y * @sw + x, Math.min(sum.abs, 1.0)
        end
      end
    end

    private def composite(value : UInt8) : Nil
      each_coverage { |i, cov| blend(i, cov, value) }
    end

    # Puts *value* at coverage *cov* over pixel *i*.
    private def blend(i : Int32, cov : Float64, value : UInt8) : Nil
      return if cov <= 0
      a = cov * value / 255
      d = @data[i] / 255
      @data[i] = ((a + d * (1 - a)) * 255).round.to_u8
    end
  end
end
