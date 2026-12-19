require "../gfx"
require "../outlines"

# The color glyphs of a font with a `COLR` version 1 table, such as Noto Color
# Emoji, whose gradients and composites neither FreeType nor Slug draws.
class Tesserula::Render::FontPaints
  alias G = Glyphs

  private CPAL = LibFT::ULong.new(0x4350414c)
  # Outline flags of a point: on the curve, and else a cubic control point.
  private ON    = 1_u8
  private CUBIC = 2_u8

  @glyphs = {} of UInt32 => G::COLR?
  @outlines = {} of Int32 => G::Outline

  # Returns the color glyphs of *face*, nil when it has none of version 1. The
  # face must outlive them.
  def self.load(face : LibFT::Face*) : self?
    return unless colr = table(face, LibFT::TAG_COLR)
    return unless colr.size >= 2 && colr[0] == 0 && colr[1] == 1
    parser = G::COLR::Parser.new(G::Reader.new(colr), G::CPAL.parse(table(face, CPAL) || Bytes.empty),
      face.value.num_glyphs.to_i32, 1)
    new(face, parser.load)
  rescue G::Error
    nil
  end

  private def self.table(face : LibFT::Face*, tag : LibFT::ULong) : Bytes?
    length = LibFT::ULong.new(0)
    return unless LibFT.FT_Load_Sfnt_Table(face, tag, 0, Pointer(UInt8).null, pointerof(length)) == 0
    data = Bytes.new(length.to_i32)
    data if LibFT.FT_Load_Sfnt_Table(face, tag, 0, data.to_unsafe, pointerof(length)) == 0
  end

  # :nodoc:
  def initialize(@face : LibFT::Face*, @parser : G::COLR::Parser)
  end

  # Returns the paint graph of glyph *gid*, nil when it has none or a broken
  # one.
  def glyph?(gid : UInt32) : G::COLR?
    @glyphs.fetch(gid) do
      @glyphs[gid] = begin
        @parser.glyph?(gid.to_i32)
      rescue G::Error
        nil
      end
    end
  end

  # Returns outline *gid* in font units; an empty one when it cannot be loaded.
  def [](gid : Int32) : G::Outline
    @outlines[gid] ||= outline(gid)
  end

  # Returns the box of glyph *gid* without a clip box: its advance by the
  # font's height.
  def box(gid : UInt32) : G::ClipBox
    face = @face.value
    advance = load(gid) ? face.glyph.value.metrics.hori_advance.to_f : face.units_per_em.to_f
    G::ClipBox.new(0.0, face.descender.to_f, advance, face.ascender.to_f)
  end

  private def load(gid : UInt32) : Bool
    LibFT.FT_Load_Glyph(@face.as(Void*), gid,
      LibFT::LOAD_NO_SCALE | LibFT::LOAD_NO_HINTING | LibFT::LOAD_NO_BITMAP) == 0
  end

  private def outline(gid : Int32) : G::Outline
    return G::Outline::EMPTY unless load(gid.to_u32)
    slot = @face.value.glyph
    return G::Outline::EMPTY unless slot.value.format == LibFT::GLYPH_FORMAT_OUTLINE
    source = slot.value.outline
    points = Array(G::Point).new(source.n_points.to_i32) do |i|
      tag = source.tags[i]
      on = tag & ON != 0
      G::Point.new(source.points[i].x.to_i32, source.points[i].y.to_i32, on, !on && tag & CUBIC != 0)
    end
    G::Outline.new(points, Array(Int32).new(source.n_contours.to_i32) { |i| source.contours[i].to_i32 })
  end
end
