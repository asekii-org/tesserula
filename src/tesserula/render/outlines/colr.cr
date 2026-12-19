module Tesserula::Render::Glyphs
  # How a color line continues outside its stops.
  enum Extend : UInt8
    Pad
    Repeat
    Reflect
  end

  # COLR v1 composite modes (Porter-Duff operators, then blend modes).
  enum CompositeMode : UInt8
    Clear
    Src
    Dest
    SrcOver
    DestOver
    SrcIn
    DestIn
    SrcOut
    DestOut
    SrcAtop
    DestAtop
    Xor
    Plus
    Screen
    Overlay
    Darken
    Lighten
    ColorDodge
    ColorBurn
    HardLight
    SoftLight
    Difference
    Exclusion
    Multiply
    HSLHue
    HSLSaturation
    HSLColor
    HSLLuminosity
  end

  # An affine transform: x' = xx x + xy y + dx, y' = yx x + yy y + dy.
  record Affine, xx : Float64, yx : Float64, xy : Float64, yy : Float64, dx : Float64, dy : Float64 do
    IDENTITY = new(1.0, 0.0, 0.0, 1.0, 0.0, 0.0)

    def self.translate(x : Float64, y : Float64) : Affine
      new(1.0, 0.0, 0.0, 1.0, x, y)
    end

    def self.scale(x : Float64, y : Float64) : Affine
      new(x, 0.0, 0.0, y, 0.0, 0.0)
    end

    # Counter-clockwise rotation by *degrees* (Y up).
    def self.rotate(degrees : Float64) : Affine
      a = degrees * Math::PI / 180
      new(Math.cos(a), Math.sin(a), -Math.sin(a), Math.cos(a), 0.0, 0.0)
    end

    # COLR v1 skew by angles in degrees (counter-clockwise).
    def self.skew(x_degrees : Float64, y_degrees : Float64) : Affine
      new(1.0, Math.tan(y_degrees * Math::PI / 180), -Math.tan(x_degrees * Math::PI / 180), 1.0, 0.0, 0.0)
    end

    # This transform about (*cx*, *cy*) instead of the origin.
    def around(cx : Float64, cy : Float64) : Affine
      Affine.translate(cx, cy) * self * Affine.translate(-cx, -cy)
    end

    # The transform applying *o* first, then this one.
    def *(o : Affine) : Affine
      Affine.new(xx * o.xx + xy * o.yx, yx * o.xx + yy * o.yx,
        xx * o.xy + xy * o.yy, yx * o.xy + yy * o.yy,
        xx * o.dx + xy * o.dy + dx, yx * o.dx + yy * o.dy + dy)
    end

    def apply(x : Float64, y : Float64) : {Float64, Float64}
      {xx * x + xy * y + dx, yx * x + yy * y + dy}
    end

    def invert : Affine?
      det = xx * yy - xy * yx
      return if det.abs < 1e-12
      ixx = yy / det
      ixy = -xy / det
      iyx = -yx / det
      iyy = xx / det
      Affine.new(ixx, iyx, ixy, iyy, -(ixx * dx + ixy * dy), -(iyx * dx + iyy * dy))
    end
  end

  # A gradient stop: offset on the color line, palette index (0xffff: the
  # foreground) and alpha.
  record Stop, offset : Float64, palette : UInt16, alpha : Float64

  # Stops sorted by offset and how the line extends past them.
  record ColorLine, extend : Extend, stops : Array(Stop)

  # A clip box in font units.
  record ClipBox, x0 : Float64, y0 : Float64, x1 : Float64, y1 : Float64

  # A node of a COLR paint graph (v0 layers become the same nodes).
  abstract class Paint
  end

  # Paints its layers in order (src-over).
  class PaintLayers < Paint
    getter layers : Array(Paint)

    def initialize(@layers : Array(Paint))
    end
  end

  # A palette color (0xffff: the foreground) times *alpha*.
  class PaintSolid < Paint
    getter palette : UInt16
    getter alpha : Float64

    def initialize(@palette : UInt16, @alpha : Float64)
    end
  end

  # A linear gradient along p0-p1, its lines parallel to p0-p2.
  class PaintLinear < Paint
    getter line : ColorLine
    getter x0 : Float64, y0 : Float64, x1 : Float64, y1 : Float64, x2 : Float64, y2 : Float64

    def initialize(@line, @x0, @y0, @x1, @y1, @x2, @y2)
    end
  end

  # A two-point conical gradient from circle (c0, r0) to (c1, r1).
  class PaintRadial < Paint
    getter line : ColorLine
    getter x0 : Float64, y0 : Float64, r0 : Float64, x1 : Float64, y1 : Float64, r1 : Float64

    def initialize(@line, @x0, @y0, @r0, @x1, @y1, @r1)
    end
  end

  # A sweep gradient around (cx, cy) from *start* to *stop* degrees,
  # counter-clockwise.
  class PaintSweep < Paint
    getter line : ColorLine
    getter cx : Float64, cy : Float64, start : Float64, stop : Float64

    def initialize(@line, @cx, @cy, @start, @stop)
    end
  end

  # *paint* clipped to outline *glyph*.
  class PaintGlyph < Paint
    getter glyph : Int32
    getter paint : Paint

    def initialize(@glyph : Int32, @paint : Paint)
    end
  end

  # Another base glyph's paint graph, cut to its clip box.
  class PaintColrGlyph < Paint
    getter paint : Paint
    getter clip : ClipBox?

    def initialize(@paint : Paint, @clip : ClipBox?)
    end
  end

  # *paint* drawn through *matrix*.
  class PaintTransform < Paint
    getter matrix : Affine
    getter paint : Paint

    def initialize(@matrix : Affine, @paint : Paint)
    end
  end

  # *source* composited onto *backdrop* with *mode*.
  class PaintComposite < Paint
    getter mode : CompositeMode
    getter source : Paint
    getter backdrop : Paint

    def initialize(@mode : CompositeMode, @source : Paint, @backdrop : Paint)
    end
  end

  # A COLR v0 or v1 table with its CPAL palette, resolved for the base
  # glyph (outline 0): the root paint, its clip box, the palette (RGBA)
  # and whether any paint uses the foreground (palette index 0xffff).
  class COLR
    # Deepest paint nesting accepted.
    MAX_DEPTH = 64

    getter root : Paint
    getter clip : ClipBox?
    getter palette : Array(UInt32)
    getter? foreground : Bool

    def initialize(@root : Paint, @clip : ClipBox?, @palette : Array(UInt32), @foreground : Bool)
    end

    # Parses *colr* (version at most *max_version*) over *outlines*
    # outlines and the palette of *cpal*.
    def self.parse(colr : Bytes, cpal : Bytes, outlines : Int32, max_version : Int32) : COLR
      Parser.new(Reader.new(colr), CPAL.parse(cpal), outlines, max_version).load.parse
    end

    # :nodoc:
    class Parser
      @foreground = false
      @paints = {} of Int64 => Paint
      @busy = Set(Int64).new
      @bases = {} of Int32 => {Paint, ClipBox?}?
      @busy_bases = Set(Int32).new
      @v1_bases = {} of Int32 => Int64
      @v0_bases = {} of Int32 => {Int32, Int32}
      @layer_offsets = [] of Int64
      @clips = [] of {Int32, Int32, Int64}
      @layers_v0 = 0_i64
      @nlayers_v0 = 0
      @vars : Variations = Variations::EMPTY

      def initialize(@r : Reader, @palette : Array(UInt32), @outlines : Int32, @max_version : Int32)
      end

      # Reads the tables' directories, which `#parse` and `#glyph?` need.
      def load : self
        version = @r.u16(0).to_i32
        Glyphs.malformed if version > @max_version
        n0 = @r.u16(2).to_i32
        bases0 = @r.u32(4).to_i64
        @layers_v0 = @r.u32(8).to_i64
        @nlayers_v0 = @r.u16(12).to_i32
        n0.times do |i|
          p = bases0 + i * 6
          @v0_bases[@r.u16(p).to_i32] = {@r.u16(p + 2).to_i32, @r.u16(p + 4).to_i32}
        end
        if version >= 1
          if (bgl = @r.u32(14).to_i64) != 0
            @r.u32(bgl).times do |i|
              p = bgl + 4 + i * 6
              @v1_bases[@r.u16(p).to_i32] = bgl + @r.u32(p + 2)
            end
          end
          if (ll = @r.u32(18).to_i64) != 0
            @r.u32(ll).times { |i| @layer_offsets << ll + @r.u32(ll + 4 + i * 4) }
          end
          if (cl = @r.u32(22).to_i64) != 0
            Glyphs.malformed unless @r.u8(cl) == 1
            @r.u32(cl + 1).times do |i|
              p = cl + 5 + i * 7
              @clips << {@r.u16(p).to_i32, @r.u16(p + 2).to_i32, cl + @r.u24(p + 4)}
            end
          end
          @vars = Variations.parse(@r, @r.u32(26), @r.u32(30))
        end
        self
      end

      # The paint graph of base glyph 0, solid in the foreground without one.
      def parse : COLR
        root, clip = base(0, 0) || {PaintGlyph.new(0, solid(0xffff_u16, 1.0)), nil}
        Glyphs.malformed if @outlines == 0
        COLR.new(root, clip, @palette, @foreground)
      end

      # The paint graph of base glyph *gid*, nil when it has none. Whether it
      # uses the foreground counts for every glyph asked for so far.
      def glyph?(gid : Int32) : COLR?
        root, clip = base(gid, 0) || return
        COLR.new(root, clip, @palette, @foreground)
      end

      # The paint graph of base glyph *gid* and its clip box.
      private def base(gid : Int32, depth : Int32) : {Paint, ClipBox?}?
        return @bases[gid] if @bases.has_key?(gid)
        Glyphs.malformed if depth > MAX_DEPTH || !@busy_bases.add?(gid)
        found = if pos = @v1_bases[gid]?
                  {paint(pos, depth + 1), clip_for(gid)}
                elsif rec = @v0_bases[gid]?
                  first, count = rec
                  Glyphs.malformed if first + count > @nlayers_v0
                  layers = Array(Paint).new(count) do |i|
                    p = @layers_v0 + (first + i) * 4
                    PaintGlyph.new(outline(@r.u16(p).to_i32), solid(@r.u16(p + 2), 1.0)).as(Paint)
                  end
                  {PaintLayers.new(layers).as(Paint), nil}
                end
        @busy_bases.delete(gid)
        @bases[gid] = found
      end

      private def clip_for(gid : Int32) : ClipBox?
        @clips.each do |(first, last, pos)|
          next unless first <= gid <= last
          format = @r.u8(pos)
          Glyphs.malformed unless format == 1 || format == 2
          var = format == 2 ? @r.u32(pos + 9) : Variations::NO_VARIATION
          return ClipBox.new(@r.i16(pos + 1) + d(var, 0), @r.i16(pos + 3) + d(var, 1),
            @r.i16(pos + 5) + d(var, 2), @r.i16(pos + 7) + d(var, 3))
        end
        nil
      end

      private def outline(gid : Int32) : Int32
        Glyphs.malformed unless 0 <= gid < @outlines
        gid
      end

      private def solid(palette : UInt16, alpha : Float64) : PaintSolid
        check_palette(palette)
        PaintSolid.new(palette, alpha)
      end

      private def check_palette(palette : UInt16) : Nil
        if palette == 0xffff
          @foreground = true
        elsif palette >= @palette.size
          Glyphs.malformed
        end
      end

      # Delta *n* of variation base *var* in raw units.
      private def d(var : UInt32, n : Int32) : Float64
        @vars.delta(var, n)
      end

      private def f2(var : UInt32, n : Int32) : Float64
        d(var, n) / 16384.0
      end

      private def child(pos : Int64, at : Int32, depth : Int32) : Paint
        off = @r.u24(pos + at)
        Glyphs.malformed if off == 0
        paint(pos + off, depth + 1)
      end

      private def paint(pos : Int64, depth : Int32) : Paint
        if p = @paints[pos]?
          return p
        end
        Glyphs.malformed if depth > MAX_DEPTH || !@busy.add?(pos)
        p = build(pos, depth)
        @busy.delete(pos)
        @paints[pos] = p
      end

      private NO_VAR = Variations::NO_VARIATION

      private def build(pos : Int64, depth : Int32) : Paint
        r = @r
        format = r.u8(pos)
        var = format.odd? && format.in?(3..31) ? var_at(pos, format) : NO_VAR
        case format
        when 1
          count = r.u8(pos + 1).to_i32
          first = r.u32(pos + 2).to_i64
          Glyphs.malformed if first + count > @layer_offsets.size
          PaintLayers.new(Array(Paint).new(count) { |i| paint(@layer_offsets[first + i], depth + 1) })
        when 2, 3
          solid(r.u16(pos + 1), r.f2dot14(pos + 3) + f2(var, 0))
        when 4, 5
          PaintLinear.new(color_line(pos + r.u24(pos + 1), format == 5),
            r.i16(pos + 4) + d(var, 0), r.i16(pos + 6) + d(var, 1), r.i16(pos + 8) + d(var, 2),
            r.i16(pos + 10) + d(var, 3), r.i16(pos + 12) + d(var, 4), r.i16(pos + 14) + d(var, 5))
        when 6, 7
          PaintRadial.new(color_line(pos + r.u24(pos + 1), format == 7),
            r.i16(pos + 4) + d(var, 0), r.i16(pos + 6) + d(var, 1), r.u16(pos + 8) + d(var, 2),
            r.i16(pos + 10) + d(var, 3), r.i16(pos + 12) + d(var, 4), r.u16(pos + 14) + d(var, 5))
        when 8, 9
          PaintSweep.new(color_line(pos + r.u24(pos + 1), format == 9),
            r.i16(pos + 4) + d(var, 0), r.i16(pos + 6) + d(var, 1),
            # Sweep angles are biased by 1.0 so that 360 degrees fits F2DOT14.
            (r.f2dot14(pos + 8) + f2(var, 2) + 1) * 180, (r.f2dot14(pos + 10) + f2(var, 3) + 1) * 180)
        when 10
          PaintGlyph.new(outline(r.u16(pos + 4).to_i32), child(pos, 1, depth))
        when 11
          found = base(r.u16(pos + 1).to_i32, depth + 1) || Glyphs.malformed
          PaintColrGlyph.new(*found)
        when 12, 13
          t = pos + r.u24(pos + 4)
          tv = format == 13 ? r.u32(t + 24) : NO_VAR
          m = Affine.new(r.fixed(t) + d(tv, 0) / 65536, r.fixed(t + 4) + d(tv, 1) / 65536,
            r.fixed(t + 8) + d(tv, 2) / 65536, r.fixed(t + 12) + d(tv, 3) / 65536,
            r.fixed(t + 16) + d(tv, 4) / 65536, r.fixed(t + 20) + d(tv, 5) / 65536)
          PaintTransform.new(m, child(pos, 1, depth))
        when 14, 15
          PaintTransform.new(Affine.translate(r.i16(pos + 4) + d(var, 0), r.i16(pos + 6) + d(var, 1)),
            child(pos, 1, depth))
        when 16, 17
          PaintTransform.new(Affine.scale(r.f2dot14(pos + 4) + f2(var, 0), r.f2dot14(pos + 6) + f2(var, 1)),
            child(pos, 1, depth))
        when 18, 19
          m = Affine.scale(r.f2dot14(pos + 4) + f2(var, 0), r.f2dot14(pos + 6) + f2(var, 1))
          PaintTransform.new(m.around(r.i16(pos + 8) + d(var, 2), r.i16(pos + 10) + d(var, 3)), child(pos, 1, depth))
        when 20, 21
          s = r.f2dot14(pos + 4) + f2(var, 0)
          PaintTransform.new(Affine.scale(s, s), child(pos, 1, depth))
        when 22, 23
          s = r.f2dot14(pos + 4) + f2(var, 0)
          m = Affine.scale(s, s).around(r.i16(pos + 6) + d(var, 1), r.i16(pos + 8) + d(var, 2))
          PaintTransform.new(m, child(pos, 1, depth))
        when 24, 25
          PaintTransform.new(Affine.rotate((r.f2dot14(pos + 4) + f2(var, 0)) * 180), child(pos, 1, depth))
        when 26, 27
          m = Affine.rotate((r.f2dot14(pos + 4) + f2(var, 0)) * 180)
          PaintTransform.new(m.around(r.i16(pos + 6) + d(var, 1), r.i16(pos + 8) + d(var, 2)), child(pos, 1, depth))
        when 28, 29
          m = Affine.skew((r.f2dot14(pos + 4) + f2(var, 0)) * 180, (r.f2dot14(pos + 6) + f2(var, 1)) * 180)
          PaintTransform.new(m, child(pos, 1, depth))
        when 30, 31
          m = Affine.skew((r.f2dot14(pos + 4) + f2(var, 0)) * 180, (r.f2dot14(pos + 6) + f2(var, 1)) * 180)
          PaintTransform.new(m.around(r.i16(pos + 8) + d(var, 2), r.i16(pos + 10) + d(var, 3)), child(pos, 1, depth))
        when 32
          mode = CompositeMode.from_value?(r.u8(pos + 4)) || Glyphs.malformed
          PaintComposite.new(mode, child(pos, 1, depth), child(pos, 5, depth))
        else
          Glyphs.malformed
        end
      end

      # The VarIndexBase of variable paint format *format* at *pos*.
      private def var_at(pos : Int64, format : UInt8) : UInt32
        at = case format
             when 3 then 5
             when 5 then 16
             when 7 then 16
             when 9 then 12
             when 13 then return NO_VAR # in its VarAffine2x3
             when 15, 17, 29 then 8
             when 19, 31     then 12
             when 21, 25     then 6
             when 23, 27     then 10
             else                 return NO_VAR
             end
        @r.u32(pos + at)
      end

      private def color_line(pos : Int64, var : Bool) : ColorLine
        spread = Extend.from_value?(@r.u8(pos)) || Extend::Pad
        count = @r.u16(pos + 1).to_i32
        size = var ? 10 : 6
        stops = Array(Stop).new(count) do |i|
          p = pos + 3 + i * size
          sv = var ? @r.u32(p + 6) : NO_VAR
          palette = @r.u16(p + 2)
          check_palette(palette)
          Stop.new(@r.f2dot14(p) + f2(sv, 0), palette, @r.f2dot14(p + 4) + f2(sv, 1))
        end
        # A stable sort: stops at the same offset keep their order (hard edges).
        sorted = stops.map_with_index { |s, i| {s, i} }.sort_by! { |(s, i)| {s.offset, i} }.map(&.[0])
        ColorLine.new(spread, sorted)
      end
    end
  end
end
