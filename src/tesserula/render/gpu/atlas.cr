require "../gfx"

# A GL texture that glyph bitmaps are packed into, on shelves of rows of
# similar height. It starts at `INITIAL` pixels a side and doubles (height
# first) up to `GL::MAX_TEXTURE_SIZE`, keeping what it holds.
class Tesserula::Render::Atlas
  # The width and height of a new atlas, in pixels.
  INITIAL = 512

  # The GL texture name.
  getter texture = 0_u32
  # The texture's size in pixels.
  getter width = INITIAL
  # :ditto:
  getter height = INITIAL
  # Counts the times `#clear` emptied the atlas: places from an earlier
  # generation are gone.
  getter generation = 0

  @shelves = [] of {Int32, Int32, Int32}
  @max : Int32

  # An atlas of texture format *internal* (`GL::R8`, `GL::RGBA8`) filled
  # from pixels in *format* (`GL::RED`, `GL::RGBA`) of *bpp* bytes each.
  # Needs a current GL context.
  def initialize(@internal : UInt32, @format : UInt32, @bpp : Int32)
    max = 0
    GL.get_integerv(GL::MAX_TEXTURE_SIZE, pointerof(max))
    @max = Math.max(max, INITIAL)
    @texture = make_texture(@width, @height)
  end

  private def make_texture(w : Int32, h : Int32) : UInt32
    tex = 0_u32
    GL.gen_textures(1, pointerof(tex))
    GL.bind_texture(GL::TEXTURE_2D, tex)
    GL.tex_parameteri(GL::TEXTURE_2D, GL::TEXTURE_MIN_FILTER, GL::NEAREST)
    GL.tex_parameteri(GL::TEXTURE_2D, GL::TEXTURE_MAG_FILTER, GL::NEAREST)
    GL.tex_parameteri(GL::TEXTURE_2D, GL::TEXTURE_WRAP_S, GL::CLAMP_TO_EDGE)
    GL.tex_parameteri(GL::TEXTURE_2D, GL::TEXTURE_WRAP_T, GL::CLAMP_TO_EDGE)
    GL.tex_image2d(GL::TEXTURE_2D, 0, @internal, w, h, 0, @format, GL::UNSIGNED_BYTE, Pointer(Void).null)
    tex
  end

  # Copies a bitmap of *w* x *h* pixels, rows *pitch* bytes apart, into the
  # atlas and returns its top left corner there. Nil when it does not fit
  # at the largest size: the atlas is then cleared and the caller starts
  # over.
  def insert(w : Int32, h : Int32, data : Bytes, pitch : Int32) : {Int32, Int32}?
    place = find(w, h)
    until place
      return nil unless grow
      place = find(w, h)
    end
    x, y = place
    GL.bind_texture(GL::TEXTURE_2D, @texture)
    GL.pixel_storei(GL::UNPACK_ALIGNMENT, 1)
    GL.pixel_storei(GL::UNPACK_ROW_LENGTH, pitch // @bpp)
    GL.tex_sub_image2d(GL::TEXTURE_2D, 0, x, y, w, h, @format, GL::UNSIGNED_BYTE, data.to_unsafe.as(Void*))
    GL.pixel_storei(GL::UNPACK_ROW_LENGTH, 0)
    place
  end

  private def find(w : Int32, h : Int32) : {Int32, Int32}?
    @shelves.each_with_index do |(top, sh, x), i|
      next unless h <= sh && h * 4 >= sh * 3 && x + w <= @width
      @shelves[i] = {top, sh, x + w + 1}
      return {x, top}
    end
    top = @shelves.empty? ? 0 : @shelves.last[0] + @shelves.last[1] + 1
    return nil if top + h > @height || w > @width
    @shelves << {top, h, w + 1}
    {0, top}
  end

  private def grow : Bool
    if @height >= @max && @width >= @max
      clear
      return false
    end
    nw = @width
    nh = @height
    if nh <= nw && nh < @max
      nh *= 2
    else
      nw *= 2
    end
    tex = make_texture(nw, nh)
    GL.copy_image_sub_data(@texture, GL::TEXTURE_2D, 0, 0, 0, 0, tex, GL::TEXTURE_2D, 0, 0, 0, 0,
      @width, @height, 1)
    GL.delete_textures(1, pointerof(@texture))
    @texture = tex
    @width = nw
    @height = nh
    true
  end

  # Forgets every place (the texture keeps its size) and bumps
  # `#generation`.
  def clear : Nil
    @shelves.clear
    @generation += 1
  end

  # Deletes the texture.
  def close : Nil
    GL.delete_textures(1, pointerof(@texture))
  end
end
