module Tesserula::Render::Glyphs
  # A point of an outline in font units (Y up); *on* tells on-curve
  # points from control points, *cubic* those of cubic curves (CFF fonts)
  # from quadratic ones.
  record Point, x : Int32, y : Int32, on : Bool, cubic : Bool = false

  # A simple TrueType glyph (OpenType `glyf` record without composites or
  # instructions): closed contours of points, walked with TrueType rules.
  class Outline
    # Most points one outline may have (FreeType's outline limit).
    MAX_POINTS = 0xffff

    private ON_CURVE = 0x01_u8
    private X_SHORT  = 0x02_u8
    private Y_SHORT  = 0x04_u8
    private REPEAT   = 0x08_u8
    private X_SAME   = 0x10_u8
    private Y_SAME   = 0x20_u8

    # An outline without points or contours.
    EMPTY = new([] of Point, [] of Int32)

    getter points : Array(Point)
    # Index of the last point of each contour.
    getter ends : Array(Int32)

    def initialize(@points : Array(Point), @ends : Array(Int32))
    end

    def empty? : Bool
      @points.empty?
    end

    # Parses a simple-glyph record; an empty record is an empty glyph.
    def self.parse(data : Bytes) : Outline
      return EMPTY if data.empty?
      r = Reader.new(data)
      contours = r.i16(0).to_i32
      raise Error.new(Reason::CompositeUnsupported) if contours < 0
      return EMPTY if contours == 0
      pos = 10
      ends = Array(Int32).new(contours)
      prev = -1
      contours.times do |i|
        e = r.u16(pos + i * 2).to_i32
        Glyphs.malformed if e <= prev
        ends << e
        prev = e
      end
      pos += contours * 2
      n = ends.last + 1
      raise Error.new(Reason::OutlineTooLarge) if n > MAX_POINTS
      ilen = r.u16(pos)
      raise Error.new(Reason::HintingUnsupported) if ilen != 0
      pos += 2

      flags = Bytes.new(n)
      i = 0
      while i < n
        f = r.u8(pos)
        pos += 1
        flags[i] = f
        i += 1
        if f & REPEAT != 0
          count = r.u8(pos).to_i32
          pos += 1
          Glyphs.malformed if i + count > n
          count.times do
            flags[i] = f
            i += 1
          end
        end
      end

      xs = Array(Int32).new(n)
      x = 0
      flags.each do |f|
        if f & X_SHORT != 0
          d = r.u8(pos).to_i32
          pos += 1
          x += f & X_SAME != 0 ? d : -d
        elsif f & X_SAME == 0
          x += r.i16(pos)
          pos += 2
        end
        xs << x
      end
      points = Array(Point).new(n)
      y = 0
      flags.each_with_index do |f, k|
        if f & Y_SHORT != 0
          d = r.u8(pos).to_i32
          pos += 1
          y += f & Y_SAME != 0 ? d : -d
        elsif f & Y_SAME == 0
          y += r.i16(pos)
          pos += 2
        end
        points << Point.new(xs[k], y, f & ON_CURVE != 0)
      end
      new(points, ends)
    end

    # Bounds of the points in font units: {x_min, y_min, x_max, y_max}.
    def bounds : {Int32, Int32, Int32, Int32}?
      return if @points.empty?
      x0 = y0 = Int32::MAX
      x1 = y1 = Int32::MIN
      @points.each do |p|
        x0 = Math.min(x0, p.x)
        y0 = Math.min(y0, p.y)
        x1 = Math.max(x1, p.x)
        y1 = Math.max(y1, p.y)
      end
      {x0, y0, x1, y1}
    end
  end
end
