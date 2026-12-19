require "../gfx"
require "./font_paints"

# Rasterizes registered glyphs (glyph protocol) into a span of cells:
# outlines with FreeType, COLR paint graphs composited in premultiplied
# sRGB (gradients, transforms, clip boxes, every composite mode).
class Tesserula::Render::GlyphRaster
  # A rasterized glyph: coverage (gray) or straight RGBA pixels, placed
  # *x*, *y* pixels from the span's top left corner.
  record Result, gray : Bool, x : Int32, y : Int32, w : Int32, h : Int32, data : Bytes

  # Paint nodes visited per glyph at most (a shared subgraph counts each time).
  MAX_VISITS = 4096

  alias G = Glyphs

  @visits = 0
  @fg = 0_u32
  @palette = [] of UInt32
  @outlines : Array(G::Outline) | FontPaints = [] of G::Outline
  @cw = 0
  @ch = 0
  @ox = 0
  @oy = 0

  # :nodoc:
  def initialize(@library : LibFT::Library*)
  end

  # Draws *reg* for a span *span_w* x *span_h* pixels with the baseline
  # *ascent* below its top, in foreground *fg* (RGBA); nil when nothing
  # shows.
  def render(reg : G::Registration, span_w : Int32, span_h : Int32, ascent : Int32, fg : UInt32) : Result?
    base = GlyphRaster.layout(reg, span_w, span_h, ascent)
    # Room for overflow: the span and one span on each side.
    lx0, ly0, lx1, ly1 = -span_w, -span_h, 2 * span_w, 2 * span_h
    if colr = reg.colr
      box = colr.clip.try { |c| bounds_of_box(c, base) } || {lx0.to_f, ly0.to_f, lx1.to_f, ly1.to_f}
      canvas(box, lx0, ly0, lx1, ly1) || return
      graph(colr, reg.outlines, base, fg)
    else
      o = reg.outlines[0]? || return
      b = o.bounds || return
      box = bounds_of(o.points.map { |p| base.apply(p.x.to_f, p.y.to_f) })
      canvas(box, lx0, ly0, lx1, ly1) || return
      gray_result(coverage(o, base))
    end
  end

  # Draws color glyph *gid* of a font, as large as fits in *width* x *height*
  # pixels and centered; nil when nothing shows.
  def render(font : FontPaints, gid : UInt32, width : Int32, height : Int32, fg : UInt32) : Result?
    colr = font.glyph?(gid) || return
    b = colr.clip || font.box(gid)
    w = b.x1 - b.x0
    h = b.y1 - b.y0
    return unless w > 0 && h > 0
    s = Math.min(width / w, height / h)
    base = G::Affine.new(s, 0.0, 0.0, -s, (width - w * s) / 2 - b.x0 * s, (height - h * s) / 2 + b.y1 * s)
    canvas({0.0, 0.0, width.to_f, height.to_f}, 0, 0, width, height) || return
    graph(colr, font, base, fg)
  end

  # Draws the paint graph *colr* over *outlines* through *base* on the canvas.
  private def graph(colr : G::COLR, outlines : Array(G::Outline) | FontPaints, base : G::Affine, fg : UInt32) : Result?
    @fg = fg
    @palette = colr.palette
    @outlines = outlines
    @visits = 0
    dst = Slice(Float32).new(@cw * @ch * 4, 0_f32)
    paint(colr.root, base, colr.clip.try { |c| box_mask(c, base) }, dst)
    color_result(dst)
  end

  # Font units (Y up) to span pixels (Y down) per the registration's
  # padding, size mode and alignment. The authored descender is placed
  # like the terminal font's: its share of the line height.
  def self.layout(reg : G::Registration, span_w : Int32, span_h : Int32, ascent : Int32) : G::Affine
    t, r, b, l = reg.pad
    w2 = span_w * (1 - l - r)
    h2 = span_h * (1 - t - b)
    aw = reg.aw.to_f
    lh = reg.lh.to_f
    sx, sy = case reg.size
             in .height?  then {h2 / lh, h2 / lh}
             in .advance? then {w2 / aw, w2 / aw}
             in .contain? then {Math.min(w2 / aw, h2 / lh), Math.min(w2 / aw, h2 / lh)}
             in .cover?   then {Math.max(w2 / aw, h2 / lh), Math.max(w2 / aw, h2 / lh)}
             in .stretch? then {w2 / aw, h2 / lh}
             end
    y_min = span_h > 0 ? -lh * (span_h - ascent) / span_h : 0.0
    y_max = y_min + lh
    left = l * span_w
    top = t * span_h
    bottom = span_h - b * span_h
    tx = left + case reg.halign
    in .start?  then 0.0
    in .center? then (w2 - aw * sx) / 2
    in .end?    then w2 - aw * sx
    end
    ty = case reg.valign
         in .start?    then bottom + y_min * sy
         in .end?      then top + y_max * sy
         in .center?   then (top + bottom) / 2 + (y_min + y_max) / 2 * sy
         in .baseline? then ascent.to_f
         end
    G::Affine.new(sx, 0.0, 0.0, -sy, tx, ty)
  end

  private def bounds_of(pts : Enumerable({Float64, Float64})) : {Float64, Float64, Float64, Float64}
    x0 = y0 = Float64::INFINITY
    x1 = y1 = -Float64::INFINITY
    pts.each do |(x, y)|
      x0 = Math.min(x0, x)
      y0 = Math.min(y0, y)
      x1 = Math.max(x1, x)
      y1 = Math.max(y1, y)
    end
    {x0, y0, x1, y1}
  end

  private def box_points(c : G::ClipBox, m : G::Affine) : Array({Float64, Float64})
    [m.apply(c.x0, c.y0), m.apply(c.x0, c.y1), m.apply(c.x1, c.y1), m.apply(c.x1, c.y0)]
  end

  private def bounds_of_box(c : G::ClipBox, m : G::Affine) : {Float64, Float64, Float64, Float64}
    bounds_of(box_points(c, m))
  end

  # Sets the canvas to the pixel box (cut to the limits); false when empty.
  private def canvas(box : {Float64, Float64, Float64, Float64}, lx0 : Int32, ly0 : Int32, lx1 : Int32, ly1 : Int32) : Bool
    x0 = box[0].floor.clamp(lx0.to_f, lx1.to_f).to_i32
    y0 = box[1].floor.clamp(ly0.to_f, ly1.to_f).to_i32
    x1 = box[2].ceil.clamp(lx0.to_f, lx1.to_f).to_i32
    y1 = box[3].ceil.clamp(ly0.to_f, ly1.to_f).to_i32
    return false if x1 <= x0 || y1 <= y0
    @ox, @oy, @cw, @ch = x0, y0, x1 - x0, y1 - y0
    true
  end

  # Coverage (0-255) of outline *o* through *m* on the canvas.
  private def coverage(o : G::Outline, m : G::Affine) : Bytes
    bytes = Bytes.new(@cw * @ch)
    return bytes if o.empty?
    n = o.points.size
    pts = Slice(LibFT::Vector).new(n) do |i|
      p = o.points[i]
      x, y = m.apply(p.x.to_f, p.y.to_f)
      LibFT::Vector.new(x: ((x - @ox) * 64).round.to_i64, y: ((@ch - (y - @oy)) * 64).round.to_i64)
    end
    tags = Slice(UInt8).new(n) { |i| (p = o.points[i]).on ? 1_u8 : p.cubic ? 2_u8 : 0_u8 }
    ends = Slice(UInt16).new(o.ends.size) { |i| o.ends[i].to_u16 }
    outline = LibFT::Outline.new(n_contours: ends.size.to_u16, n_points: n.to_u16, points: pts.to_unsafe,
      tags: tags.to_unsafe, contours: ends.to_unsafe, flags: 0)
    bitmap = LibFT::Bitmap.new(rows: @ch.to_u32, width: @cw.to_u32, pitch: @cw, buffer: bytes.to_unsafe,
      num_grays: 256_u16, pixel_mode: LibFT::PIXEL_MODE_GRAY)
    LibFT.FT_Outline_Get_Bitmap(@library, pointerof(outline), pointerof(bitmap))
    bytes
  end

  private def box_mask(c : G::ClipBox, m : G::Affine) : Slice(Float32)
    pts = [c.x0, c.x0, c.x1, c.x1].zip([c.y0, c.y1, c.y1, c.y0]).map do |(x, y)|
      G::Point.new(x.round.to_i32, y.round.to_i32, true)
    end
    to_mask(coverage(G::Outline.new(pts, [3]), m))
  end

  private def to_mask(cov : Bytes) : Slice(Float32)
    Slice(Float32).new(cov.size) { |i| cov[i] / 255_f32 }
  end

  private def gray_result(cov : Bytes) : Result?
    x0, y0, x1, y1 = trim { |i| cov[i] != 0 } || return
    w = x1 - x0
    h = y1 - y0
    data = Bytes.new(w * h)
    h.times { |y| data[y * w, w].copy_from(cov[(y0 + y) * @cw + x0, w]) }
    Result.new(true, @ox + x0, @oy + y0, w, h, data)
  end

  private def color_result(px : Slice(Float32)) : Result?
    x0, y0, x1, y1 = trim { |i| px[i * 4 + 3] > 0.5_f32 / 255 } || return
    w = x1 - x0
    h = y1 - y0
    data = Bytes.new(w * h * 4)
    h.times do |y|
      w.times do |x|
        s = ((y0 + y) * @cw + x0 + x) * 4
        d = (y * w + x) * 4
        a = px[s + 3].clamp(0_f32, 1_f32)
        next if a <= 0
        3.times { |k| data[d + k] = (px[s + k] / a * 255).round.clamp(0, 255).to_u8 }
        data[d + 3] = (a * 255).round.to_u8
      end
    end
    Result.new(false, @ox + x0, @oy + y0, w, h, data)
  end

  # The bounding box of the canvas pixels for which the block is true.
  private def trim(& : Int32 -> Bool) : {Int32, Int32, Int32, Int32}?
    x0 = @cw
    y0 = @ch
    x1 = y1 = 0
    @ch.times do |y|
      @cw.times do |x|
        next unless yield y * @cw + x
        x0 = Math.min(x0, x)
        y0 = Math.min(y0, y)
        x1 = Math.max(x1, x + 1)
        y1 = Math.max(y1, y + 1)
      end
    end
    x1 > x0 && y1 > y0 ? {x0, y0, x1, y1} : nil
  end

  private def paint(p : G::Paint, ctm : G::Affine, clip : Slice(Float32)?, dst : Slice(Float32)) : Nil
    return if (@visits += 1) > MAX_VISITS
    case p
    when G::PaintLayers
      p.layers.each { |l| paint(l, ctm, clip, dst) }
    when G::PaintGlyph
      mask = to_mask(coverage(@outlines[p.glyph], ctm))
      clip.try { |c| mask.size.times { |i| mask[i] *= c[i] } }
      paint(p.paint, ctm, mask, dst)
    when G::PaintColrGlyph
      c = clip
      if box = p.clip
        m = box_mask(box, ctm)
        clip.try { |cl| m.size.times { |i| m[i] *= cl[i] } }
        c = m
      end
      paint(p.paint, ctm, c, dst)
    when G::PaintTransform
      paint(p.paint, ctm * p.matrix, clip, dst)
    when G::PaintComposite
      back = Slice(Float32).new(dst.size, 0_f32)
      paint(p.backdrop, ctm, clip, back)
      src = Slice(Float32).new(dst.size, 0_f32)
      paint(p.source, ctm, clip, src)
      Blend.composite(p.mode, src, back)
      Blend.composite(G::CompositeMode::SrcOver, back, dst)
    else
      fill(p, ctm, clip, dst)
    end
  end

  # A solid or gradient paint over the clip, src-over onto *dst*.
  private def fill(p : G::Paint, ctm : G::Affine, clip : Slice(Float32)?, dst : Slice(Float32)) : Nil
    inv = ctm.invert || return
    shade = Shade.for(p, self) || return
    @ch.times do |y|
      @cw.times do |x|
        i = y * @cw + x
        c = clip ? clip[i] : 1_f32
        next if c <= 0
        gx, gy = inv.apply(@ox + x + 0.5, @oy + y + 0.5)
        r, g, b, a = shade.at(gx, gy)
        next if a <= 0
        r *= c
        g *= c
        b *= c
        a *= c
        k = i * 4
        f = 1 - a
        dst[k] = (r + dst[k] * f).to_f32
        dst[k + 1] = (g + dst[k + 1] * f).to_f32
        dst[k + 2] = (b + dst[k + 2] * f).to_f32
        dst[k + 3] = (a + dst[k + 3] * f).to_f32
      end
    end
  end

  # Premultiplied color of palette entry *index* (0xffff: the
  # foreground) times *alpha*.
  def color(index : UInt16, alpha : Float64) : {Float64, Float64, Float64, Float64}
    rgba = index == 0xffff ? @fg : (@palette[index]? || 0_u32)
    a = ((rgba >> 24) & 0xff) / 255.0 * alpha.clamp(0.0, 1.0)
    {(rgba & 0xff) / 255.0 * a, ((rgba >> 8) & 0xff) / 255.0 * a, ((rgba >> 16) & 0xff) / 255.0 * a, a}
  end

  # Colors of a solid or gradient paint at glyph-space points.
  abstract struct Shade
    alias RGBA = {Float64, Float64, Float64, Float64}

    abstract def at(x : Float64, y : Float64) : RGBA

    def self.for(p : G::Paint, raster : GlyphRaster) : Shade?
      case p
      when G::PaintSolid  then Solid.new(raster.color(p.palette, p.alpha))
      when G::PaintLinear then Linear.new(p, Line.new(p.line, raster))
      when G::PaintRadial then Radial.new(p, Line.new(p.line, raster))
      when G::PaintSweep  then Sweep.new(p, Line.new(p.line, raster))
      end
    end
  end

  struct Solid < Shade
    def initialize(@c : RGBA)
    end

    def at(x : Float64, y : Float64) : RGBA
      @c
    end
  end

  # A color line's stops resolved to premultiplied colors.
  struct Line
    alias RGBA = {Float64, Float64, Float64, Float64}

    @offsets : Array(Float64)
    @colors : Array(RGBA)
    @extend : G::Extend

    def initialize(line : G::ColorLine, raster : GlyphRaster)
      @offsets = line.stops.map(&.offset)
      @colors = line.stops.map { |s| raster.color(s.palette, s.alpha) }
      @extend = line.extend
    end

    def at(t : Float64) : RGBA
      return {0.0, 0.0, 0.0, 0.0} if @offsets.empty?
      lo = @offsets.first
      hi = @offsets.last
      span = hi - lo
      if span > 0 && !t.nan?
        case @extend
        in .pad?
        in .repeat?
          t = lo + (t - lo) % span
        in .reflect?
          u = (t - lo) % (2 * span)
          t = lo + (u <= span ? u : 2 * span - u)
        end
      end
      return @colors.first if t.nan? || t <= lo
      return @colors.last if t >= hi
      i = 1
      while i < @offsets.size - 1 && @offsets[i] < t
        i += 1
      end
      a = @offsets[i - 1]
      b = @offsets[i]
      f = b > a ? (t - a) / (b - a) : 1.0
      c0 = @colors[i - 1]
      c1 = @colors[i]
      {c0[0] + (c1[0] - c0[0]) * f, c0[1] + (c1[1] - c0[1]) * f, c0[2] + (c1[2] - c0[2]) * f,
       c0[3] + (c1[3] - c0[3]) * f}
    end
  end

  # Linear gradient: p0-p1 turned perpendicular to p0-p2.
  struct Linear < Shade
    @x0 : Float64
    @y0 : Float64
    @dx : Float64
    @dy : Float64
    @len2 : Float64

    def initialize(p : G::PaintLinear, @line : Line)
      @x0, @y0 = p.x0, p.y0
      vx, vy = p.x1 - p.x0, p.y1 - p.y0
      nx, ny = -(p.y2 - p.y0), p.x2 - p.x0
      nn = nx * nx + ny * ny
      if nn > 0
        k = (vx * nx + vy * ny) / nn
        vx, vy = nx * k, ny * k
      end
      @dx, @dy = vx, vy
      @len2 = vx * vx + vy * vy
    end

    def at(x : Float64, y : Float64) : RGBA
      return @line.at(0.0) if @len2 == 0
      @line.at(((x - @x0) * @dx + (y - @y0) * @dy) / @len2)
    end
  end

  # Two-point conical gradient: the largest t whose circle covers the
  # point with a radius of at least 0.
  struct Radial < Shade
    def initialize(@p : G::PaintRadial, @line : Line)
    end

    def at(x : Float64, y : Float64) : RGBA
      p = @p
      cdx, cdy = p.x1 - p.x0, p.y1 - p.y0
      pdx, pdy = x - p.x0, y - p.y0
      dr = p.r1 - p.r0
      a = cdx * cdx + cdy * cdy - dr * dr
      b = pdx * cdx + pdy * cdy + p.r0 * dr
      c = pdx * pdx + pdy * pdy - p.r0 * p.r0
      t = if a.abs < 1e-9
            return {0.0, 0.0, 0.0, 0.0} if b.abs < 1e-9
            c / (2 * b)
          else
            disc = b * b - a * c
            return {0.0, 0.0, 0.0, 0.0} if disc < 0
            s = Math.sqrt(disc)
            t1 = (b + s) / a
            t2 = (b - s) / a
            hi, lo = t1 > t2 ? {t1, t2} : {t2, t1}
            if p.r0 + hi * dr >= 0
              hi
            elsif p.r0 + lo * dr >= 0
              lo
            else
              return {0.0, 0.0, 0.0, 0.0}
            end
          end
      return {0.0, 0.0, 0.0, 0.0} if p.r0 + t * dr < 0
      @line.at(t)
    end
  end

  # Sweep gradient: counter-clockwise angle around the center, from the
  # start angle (offset 0) to the end angle (offset 1).
  struct Sweep < Shade
    def initialize(@p : G::PaintSweep, @line : Line)
    end

    def at(x : Float64, y : Float64) : RGBA
      p = @p
      angle = Math.atan2(y - p.cy, x - p.cx) * 180 / Math::PI
      angle += 360 if angle < 0
      range = p.stop - p.start
      return @line.at(angle < p.start ? 0.0 : 1.0) if range == 0
      @line.at((angle - p.start) / range)
    end
  end
end

require "./blend"
require "./vector_raster"
