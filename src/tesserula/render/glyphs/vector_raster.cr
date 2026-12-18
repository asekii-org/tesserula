# Rasterizes `vg` glyphs: layers of fills, strokes and clips with
# FreeType, painted with solid colours or gradients interpolated in
# straight sRGB, composited src-over. A glyph whose colours are all the
# foreground comes out as coverage; any other in straight RGBA, with the
# foreground opaque.
class Tesserula::Render::GlyphRaster
  private alias VG = ::Tesserula::Glyphs

  # Draws *vec* for a span *span_w* x *span_h* pixels in foreground *fg*
  # (RGBA); nil when nothing shows.
  def render(vec : VG::Vector, span_w : Int32, span_h : Int32, fg : UInt32) : Result?
    place = vec.placement(span_w.to_f, span_h.to_f)
    box = vector_bounds(vec, place) || return
    canvas(box, -span_w, -span_h, 2 * span_w, 2 * span_h) || return
    gray = vec.foreground?
    dst = Slice(Float32).new(@cw * @ch * (gray ? 1 : 4), 0_f32)
    clip = nil
    covered = 0
    vec.layers.each do |l|
      m = l.matrix.then(place)
      if l.kind.clip?
        clip = to_mask(vector_fill(l.path, m, l.rule))
        covered = l.clips
        next
      end
      mask = covered > 0 ? clip : nil
      covered -= 1 if covered > 0
      cov = l.kind.stroke? ? vector_stroke(l, m) : vector_fill(l.path, m, l.rule)
      paint = l.paint
      vector_paint(paint, m, cov, mask, dst, gray, fg) if cov && paint
    end
    if gray
      gray_result(Bytes.new(dst.size) { |i| (dst[i].clamp(0_f32, 1_f32) * 255).round.to_u8 })
    else
      color_result(dst)
    end
  end

  # The pixel box the fills and strokes of *vec* reach through *place*.
  private def vector_bounds(vec : VG::Vector, place : VG::Matrix) : {Float64, Float64, Float64, Float64}?
    x0 = y0 = Float64::INFINITY
    x1 = y1 = -Float64::INFINITY
    vec.layers.each do |l|
      next if l.kind.clip?
      m = l.matrix.then(place)
      pen = 1.0
      if l.kind.stroke?
        reach = l.join.miter? ? Math.max(l.miter_limit, 1.5) : 1.5
        pen += l.width / 2 * m.singular_values[1] * reach
      end
      pts = l.path.points
      (pts.size // 2).times do |i|
        x, y = m.apply(pts[2 * i], pts[2 * i + 1])
        x0 = Math.min(x0, x - pen)
        y0 = Math.min(y0, y - pen)
        x1 = Math.max(x1, x + pen)
        y1 = Math.max(y1, y + pen)
      end
    end
    x1 > x0 && y1 > y0 ? {x0, y0, x1, y1} : nil
  end

  # A span pixel position as a canvas point in 26.6, Y up.
  private def canvas_point(x : Float64, y : Float64) : LibFT::Vector
    lim = 16_777_216.0
    LibFT::Vector.new(x: ((x - @ox).clamp(-lim, lim) * 64).round.to_i64,
      y: ((@ch - (y - @oy)).clamp(-lim, lim) * 64).round.to_i64)
  end

  # Coverage of the filled *path* through *m*.
  private def vector_fill(path : VG::Path, m : VG::Matrix, rule : VG::Rule) : Bytes
    pts = [] of LibFT::Vector
    tags = [] of UInt8
    ends = [] of UInt16
    start = 0
    pp = path.points
    path.each do |op, i|
      if op.move? && pts.size > start
        ends << (pts.size - 1).to_u16
        start = pts.size
      end
      n = VG::Path.values(op) // 2
      n.times do |k|
        x, y = m.apply(pp[i + 2 * k], pp[i + 2 * k + 1])
        pts << canvas_point(x, y)
        tags << (k == n - 1 ? LibFT::CURVE_TAG_ON : (op.quad? ? LibFT::CURVE_TAG_CONIC : LibFT::CURVE_TAG_CUBIC))
      end
    end
    ends << (pts.size - 1).to_u16 if pts.size > start
    rasterize(pts, tags, ends, rule.even_odd? ? LibFT::OUTLINE_EVEN_ODD_FILL : LibFT::OUTLINE_NONE)
  end

  # Coverage of the stroke of *l* through *m*. The path is stroked scaled
  # by *m*'s larger factor, then mapped by *m* shrunk by it, so the pen
  # takes *m*'s shape.
  private def vector_stroke(l : VG::Layer, m : VG::Matrix) : Bytes?
    k = m.singular_values[1]
    return nil unless k > 0
    return nil if LibFT.FT_Stroker_New(@library, out stroker) != 0
    begin
      cap = case l.cap
            in .butt?   then LibFT::STROKER_LINECAP_BUTT
            in .round?  then LibFT::STROKER_LINECAP_ROUND
            in .square? then LibFT::STROKER_LINECAP_SQUARE
            end
      join = case l.join
             in .round? then LibFT::STROKER_LINEJOIN_ROUND
             in .bevel? then LibFT::STROKER_LINEJOIN_BEVEL
             in .miter? then LibFT::STROKER_LINEJOIN_MITER_VARIABLE
             end
      LibFT.FT_Stroker_Set(stroker, (l.width * k * 32).round.to_i64, cap, join, (l.miter_limit * 65536).round.to_i64)
      stroke_subpaths(stroker, l.path, k) || return nil
      return nil if LibFT.FT_Stroker_GetCounts(stroker, out np, out nc) != 0
      return nil if np == 0 || np > 0xffff || nc > 0xffff
      pts = Slice(LibFT::Vector).new(np.to_i32, LibFT::Vector.new(x: 0, y: 0))
      tags = Bytes.new(np.to_i32)
      ends = Slice(UInt16).new(nc.to_i32)
      outline = LibFT::Outline.new(n_contours: 0_u16, n_points: 0_u16, points: pts.to_unsafe, tags: tags.to_unsafe,
        contours: ends.to_unsafe, flags: 0)
      LibFT.FT_Stroker_Export(stroker, pointerof(outline))
      n = outline.n_points.to_i32
      n.times do |i|
        v = pts[i]
        x, y = m.apply(v.x / 64.0 / k, v.y / 64.0 / k)
        pts[i] = canvas_point(x, y)
      end
      rasterize(pts[0, n].to_a, tags[0, n].to_a, ends[0, outline.n_contours.to_i32].to_a, LibFT::OUTLINE_NONE)
    ensure
      LibFT.FT_Stroker_Done(stroker) if stroker
    end
  end

  # Feeds the subpaths of *path*, scaled by *k*, to *stroker*; false on
  # a FreeType error.
  private def stroke_subpaths(stroker : LibFT::Stroker*, path : VG::Path, k : Float64) : Bool
    pp = path.points
    v = ->(i : Int32) { LibFT::Vector.new(x: (pp[i] * k * 64).round.to_i64, y: (pp[i + 1] * k * 64).round.to_i64) }
    segs = [] of {VG::Path::Op, Int32}
    path.each { |op, i| segs << {op, i} }
    j = 0
    while j < segs.size
      op, i = segs[j]
      j += 1
      next unless op.move?
      stop = j
      while stop < segs.size && !segs[stop][0].move? && !segs[stop][0].close?
        stop += 1
      end
      closed = stop < segs.size && segs[stop][0].close?
      next if stop == j
      to = v.call(i)
      return false if LibFT.FT_Stroker_BeginSubPath(stroker, pointerof(to), closed ? 0_u8 : 1_u8) != 0
      (j...stop).each do |s|
        sop, si = segs[s]
        err = case sop
              when .line?
                a = v.call(si)
                LibFT.FT_Stroker_LineTo(stroker, pointerof(a))
              when .quad?
                a = v.call(si)
                b = v.call(si + 2)
                LibFT.FT_Stroker_ConicTo(stroker, pointerof(a), pointerof(b))
              else
                a = v.call(si)
                b = v.call(si + 2)
                c = v.call(si + 4)
                LibFT.FT_Stroker_CubicTo(stroker, pointerof(a), pointerof(b), pointerof(c))
              end
        return false if err != 0
      end
      return false if LibFT.FT_Stroker_EndSubPath(stroker) != 0
      j = stop
    end
    true
  end

  # Coverage (0-255) of an outline in canvas points.
  private def rasterize(pts : Array(LibFT::Vector), tags : Array(UInt8), ends : Array(UInt16), flags : Int32) : Bytes
    bytes = Bytes.new(@cw * @ch)
    return bytes if pts.empty? || pts.size > 0xffff
    outline = LibFT::Outline.new(n_contours: ends.size.to_u16, n_points: pts.size.to_u16, points: pts.to_unsafe,
      tags: tags.to_unsafe, contours: ends.to_unsafe, flags: flags)
    bitmap = LibFT::Bitmap.new(rows: @ch.to_u32, width: @cw.to_u32, pitch: @cw, buffer: bytes.to_unsafe,
      num_grays: 256_u16, pixel_mode: LibFT::PIXEL_MODE_GRAY)
    LibFT.FT_Outline_Get_Bitmap(@library, pointerof(outline), pointerof(bitmap))
    bytes
  end

  # Paints *paint* through coverage *cov* and *mask* src-over onto *dst*:
  # alpha only when *gray*, else premultiplied RGBA.
  private def vector_paint(paint : VG::Paint, m : VG::Matrix, cov : Bytes, mask : Slice(Float32)?,
                           dst : Slice(Float32), gray : Bool, fg : UInt32) : Nil
    if paint.is_a?(VG::Color)
      solid = straight(paint, gray, fg)
    else
      ramp = VectorRamp.new(paint, paint.matrix.then(m), gray, fg, self)
    end
    @ch.times do |y|
      @cw.times do |x|
        i = y * @cw + x
        c = cov[i] / 255.0
        c *= mask[i] if mask
        next if c <= 0
        r, g, b, a = solid || ramp.not_nil!.at(@ox + x + 0.5, @oy + y + 0.5)
        a *= c
        next if a <= 0
        if gray
          dst[i] = (a + dst[i] * (1 - a)).to_f32
        else
          k = i * 4
          f = 1 - a
          dst[k] = (r * a + dst[k] * f).to_f32
          dst[k + 1] = (g * a + dst[k + 1] * f).to_f32
          dst[k + 2] = (b * a + dst[k + 2] * f).to_f32
          dst[k + 3] = (a + dst[k + 3] * f).to_f32
        end
      end
    end
  end

  # Straight RGBA of *c*: the foreground is opaque *fg*, white when *gray*.
  protected def straight(c : VG::Color, gray : Bool, fg : UInt32) : {Float64, Float64, Float64, Float64}
    return {c.r.to_f64, c.g.to_f64, c.b.to_f64, c.a.to_f64} unless c.fg
    return {1.0, 1.0, 1.0, c.a.to_f64} if gray
    {(fg & 0xff) / 255.0, ((fg >> 8) & 0xff) / 255.0, ((fg >> 16) & 0xff) / 255.0, c.a.to_f64}
  end

  # Straight colors of a `vg` gradient at span pixels.
  private struct VectorRamp
    @offsets : Array(Float64)
    @colors : Array({Float64, Float64, Float64, Float64})
    @inv : VG::Matrix?

    def initialize(@g : VG::Gradient, m : VG::Matrix, gray : Bool, fg : UInt32, raster : GlyphRaster)
      @offsets = @g.stops.map(&.offset)
      @colors = @g.stops.map { |s| raster.straight(s.color, gray, fg) }
      @inv = m.invert
    end

    def at(x : Float64, y : Float64) : {Float64, Float64, Float64, Float64}
      inv = @inv || return @colors.last
      px, py = inv.apply(x, y)
      c = @g.coords
      if @g.radial?
        fx, fy, fr, cx, cy, r = c[0], c[1], c[2], c[3], c[4], c[5]
        cdx = cx - fx
        cdy = cy - fy
        dr = r - fr
        return @colors.last if cdx == 0 && cdy == 0 && dr == 0
        pdx = px - fx
        pdy = py - fy
        qa = cdx * cdx + cdy * cdy - dr * dr
        qb = pdx * cdx + pdy * cdy + fr * dr
        qc = pdx * pdx + pdy * pdy - fr * fr
        t = if qa.abs < 1e-12
              return {0.0, 0.0, 0.0, 0.0} if qb == 0
              qc / (2 * qb)
            else
              disc = qb * qb - qa * qc
              return {0.0, 0.0, 0.0, 0.0} if disc < 0
              sq = Math.sqrt(disc)
              t1 = (qb + sq) / qa
              t2 = (qb - sq) / qa
              hi, lo = t1 > t2 ? {t1, t2} : {t2, t1}
              if fr + hi * dr >= 0
                hi
              elsif fr + lo * dr >= 0
                lo
              else
                return {0.0, 0.0, 0.0, 0.0}
              end
            end
        return {0.0, 0.0, 0.0, 0.0} if fr + t * dr < 0
      else
        dx = c[2] - c[0]
        dy = c[3] - c[1]
        len = dx * dx + dy * dy
        return @colors.last if len == 0
        t = ((px - c[0]) * dx + (py - c[1]) * dy) / len
      end
      ramp(spread(t))
    end

    private def spread(t : Float64) : Float64
      case @g.spread
      in .pad?    then t.clamp(0.0, 1.0)
      in .repeat? then t - t.floor
      in .reflect?
        u = t % 2.0
        u > 1 ? 2 - u : u
      end
    end

    private def ramp(t : Float64) : {Float64, Float64, Float64, Float64}
      return @colors.first if t <= @offsets.first
      return @colors.last if t >= @offsets.last
      i = @offsets.size - 2
      (0...@offsets.size - 1).each do |k|
        if t < @offsets[k + 1]
          i = k
          break
        end
      end
      span = @offsets[i + 1] - @offsets[i]
      return @colors[i + 1] if span <= 0
      f = (t - @offsets[i]) / span
      a = @colors[i]
      b = @colors[i + 1]
      {a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f, a[2] + (b[2] - a[2]) * f, a[3] + (b[3] - a[3]) * f}
    end
  end
end
