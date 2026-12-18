require "../gfx"

# The glyph outlines of the process, drawn by Slug: one atlas for every
# window and a Slug font per distinct face, size-independent unless the
# font is hinted. All of it runs on the "ui" thread.
module Tesserula::Render::Outlines
  # Atlas bytes before idle glyphs are dropped.
  BUDGET = 96_i64 * 1024 * 1024
  # Frames a glyph stays once the atlas is over `BUDGET`.
  KEEP_FRAMES = 3600_u32
  # Rows the atlas textures start with: each is 4 KiB texels wide.
  INITIAL_ROWS = 16_u32

  private alias Key = {String, Array(Float32), Font::Hinting, Float32, Bool, Float32}

  @@atlas = CurveAtlas.new(CurveAtlasDesc.new(initial_rows: INITIAL_ROWS))
  @@fonts = {} of Key => OutlineFont
  # Counts the times every emitted instance became invalid.
  class_getter generation = 0

  def self.atlas : CurveAtlas
    @@atlas
  end

  # :nodoc:
  # The Slug font of *face*, nil when *face* has to be rasterized. Its
  # FreeType face is its own, as Slug changes the face's size and loads
  # glyphs on it.
  def self.font(library : LibFT::Library*, face : Font::Face) : OutlineFont?
    return nil unless face.outlines?
    style = face.outline_style
    coords = face.coords
    key = {face.spec, coords, style.hinting, style.pixels_per_em, style.autohint?, style.embolden}
    @@fonts.fetch(key) do
      next unless ft = Font::Face.open_ft(library, face.spec)
      next unless font = adopt(ft)
      begin
        font.variation = coords unless coords.empty?
        font.outline_style = style
      rescue Error
        font.close
        next
      end
      @@fonts[key] = font
    end
  end

  # Outline 0 of *reg* as a path in em, y up; nil when it has to be
  # rasterized: color glyphs and variations need data a path cannot hold.
  def self.path(reg : Glyphs::Registration) : Path?
    return if reg.colr || varied?(reg.tables.colr)
    return unless outline = reg.outlines[0]?
    scale = 1.0_f32 / reg.upm
    path = Path.new
    first = 0
    outline.ends.each do |last|
      contour(path, outline.points[first..last], scale) if last > first
      first = last + 1
    end
    path
  end

  # Adds the TrueType contour *points* to *path*, scaled by *scale*: two
  # off-curve points imply the on-curve point between them.
  private def self.contour(path : Path, points : Array(Glyphs::Point), scale : Float32) : Nil
    points = points.rotate(points.index(&.on) || 0)
    head = points[0]
    start = head.on ? {head.x * scale, head.y * scale} : mid({points[-1].x * scale, points[-1].y * scale}, {head.x * scale, head.y * scale})
    path.move_to(*start)
    ctrl = nil.as({Float32, Float32}?)
    (head.on ? points.skip(1) : points).each do |p|
      pt = {p.x * scale, p.y * scale}
      if p.on
        (c = ctrl) ? path.quad_to(*c, *pt) : path.line_to(*pt)
        ctrl = nil
      else
        if c = ctrl
          path.quad_to(*c, *mid(c, pt))
        end
        ctrl = pt
      end
    end
    path.quad_to(*ctrl, *start) if ctrl
  end

  private def self.mid(a : {Float32, Float32}, b : {Float32, Float32}) : {Float32, Float32}
    {(a[0] + b[0]) / 2, (a[1] + b[1]) / 2}
  end

  # Slug's font of *face*, which it then owns; nil when Slug cannot read it.
  private def self.adopt(face : LibFT::Face*) : OutlineFont?
    OutlineFont.adopt(face)
  rescue Error
  end

  # Whether the `COLR` table *colr* has a variation index map or store.
  def self.varied?(colr : Bytes) : Bool
    return false if colr.size < 34 || colr[1] == 0
    colr[26, 8].any? { |b| b != 0 }
  end

  # Starts a frame; drops idle glyphs when the atlas is over `BUDGET`.
  def self.next_frame : Nil
    atlas = self.atlas
    atlas.tick
    return if bytes <= BUDGET
    begin
      atlas.trim(KEEP_FRAMES)
    rescue Error
      return
    end
    @@generation &+= 1
    Log.info { "glyph atlas trimmed to #{bytes} bytes" }
  end

  # Empties the atlas of what is not in use: for when it cannot grow.
  def self.compact : Nil
    begin
      atlas.trim(0)
    rescue Error
      return
    end
    @@generation &+= 1
  end

  private def self.bytes : Int64
    {atlas.curves, atlas.bands}.sum(0_i64) { |p| p.used.to_i64 * p.texel_size }
  end
end
