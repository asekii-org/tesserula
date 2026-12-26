require "../gfx"
require "../gpu/atlas"
require "../sprites"
require "./glyph_raster"
require "./outlines"

module Tesserula::Render
  # A glyph in an atlas: in the color (RGBA) atlas when *color*, else in
  # the coverage one; *x*, *y* its corner there and *w* x *h* its size in
  # pixels. *left* and *top* place its bitmap: from the pen on the baseline
  # (FreeType's `bitmap_left`, `bitmap_top`) for font glyphs, from the
  # span's top left corner for registered ones. An empty glyph is all 0.
  record AtlasGlyph, color : Bool, x : UInt16, y : UInt16, w : UInt16, h : UInt16, left : Int16, top : Int16

  # A glyph Slug draws. *template* is its instance at the origin in em;
  # *layered* glyphs (color layers) are emitted per use instead. *size* is
  # the face's pixels per em, *slant* the shear of its synthetic italic and
  # *x0* to *y1* its bounds in em.
  record OutlineGlyph, font : OutlineFont, gid : UInt32, template : Instance, empty : Bool,
    layered : Bool, size : Float32, slant : Float32, x0 : Float32, y0 : Float32, x1 : Float32, y1 : Float32

  # A registered glyph Slug draws: its path in em stored as *shape*, with
  # bounds *x0* to *y1* in em.
  record RegisteredOutline, shape : Shape, empty : Bool, x0 : Float32, y0 : Float32, x1 : Float32, y1 : Float32

  # Where a row's cells go: *cell_w* pixels per cell from *x0*; glyphs
  # are scaled by *sx* and *sy* and laid out in a box from *top*, *height*
  # high with the baseline *ascent* below its top. A clipped row keeps
  # what falls in *clip_top*...*clip_bot* (a slice of a taller box).
  record Layout, x0 : Int32, cell_w : Int32, top : Int32, height : Int32, ascent : Int32,
    sx : Float64, sy : Float64, clip : Bool = false, clip_top : Int32 = 0, clip_bot : Int32 = 0,
    clip_left : Int32 = Int32::MIN, clip_right : Int32 = Int32::MAX do
    def scaled? : Bool
      sx != 1.0 || sy != 1.0
    end
  end

  # The glyphs in the atlases: font glyphs by face, glyph id, span and
  # scale, sprites (decorations, cursors), box drawing shapes and
  # registered glyphs (glyph protocol). Lookups return nil once an atlas
  # is full (`#full?`): the caller empties the cache and draws again.
  class GlyphCache
    # The face index in the keys of sprite glyphs (box drawing, block
    # elements and the like), which no font face has.
    SPRITE_FACE = UInt16::MAX
    # Registered glyphs rasterized at most before the atlases are emptied.
    REGISTERED_MAX = 4096

    getter gray : Atlas
    getter color : Atlas
    property? full = false
    # Counts `#clear`s: the renderers sharing the cache rebuild their rows
    # when it moved.
    getter generation = 0

    @glyphs = {} of {UInt16, UInt32, UInt8, Float32, Float32} => AtlasGlyph?
    # By face and glyph id; nil: rasterized instead.
    @outlines = {} of {UInt16, UInt32} => OutlineGlyph?
    # The atlas generation `@outlines` and `@registered_outlines` were
    # built with.
    @outline_gen = 0
    # Registered glyphs Slug draws, by terminal, serial and synthetic bold;
    # nil: rasterized.
    @registered_outlines = {} of {UInt64, UInt64, Bool} => RegisteredOutline?
    # Drawn glyphs by code point, cells and bold (unscaled rows only).
    @drawn = {} of {UInt32, Int32, Bool} => AtlasGlyph?
    # By terminal, serial, span size, ascent and foreground (0 unless the
    # paint uses it); left and top place them in the span.
    @registered = {} of {UInt64, UInt64, Int32, Int32, Int32, UInt32} => AtlasGlyph?
    @vectors = {} of {UInt64, Int32, Int32, UInt32} => AtlasGlyph?
    # The color paint graphs of each face, nil for faces without.
    @paints = {} of Int32 => FontPaints?
    @raster : GlyphRaster
    @canvas : SpriteCanvas

    # :nodoc:
    def initialize(@fonts : Font::Collection, line : Int32)
      @gray = Atlas.new(GL::R8, GL::RED, 1)
      @color = Atlas.new(GL::RGBA8, GL::RGBA, 4)
      @canvas = SpriteCanvas.new(@fonts.metrics, line)
      @raster = GlyphRaster.new(@fonts.library)
    end

    def clear : Nil
      @generation &+= 1
      @glyphs.clear
      @outlines.clear
      @registered_outlines.clear
      @drawn.clear
      @registered.clear
      @vectors.clear
      @gray.clear
      @color.clear
    end

    # Glyph *gid* of face *face_id* as an outline; nil when it has to be
    # rasterized.
    def outline(face_id : Int32, gid : UInt32) : OutlineGlyph?
      sync_outlines
      key = {face_id.to_u16!, gid}
      @outlines.fetch(key) { build_outline(key, face_id, gid) }
    end

    # Registered glyph *reg* of terminal *owner* as an outline, grown when
    # *bold*; nil when it has to be rasterized.
    def registered_outline(owner : UInt64, reg : Glyphs::Registration, bold : Bool = false) : RegisteredOutline?
      sync_outlines
      key = {owner, reg.serial, bold}
      @registered_outlines.fetch(key) { build_registered(key, reg, bold) }
    end

    # Drops the outlines an atlas trim invalidated.
    private def sync_outlines : Nil
      return if @outline_gen == Outlines.generation
      @outline_gen = Outlines.generation
      @outlines.clear
      @registered_outlines.clear
    end

    private def build_registered(key : {UInt64, UInt64, Bool}, reg : Glyphs::Registration, bold : Bool) : RegisteredOutline?
      @full = true if @registered_outlines.size >= REGISTERED_MAX
      return if @full
      return @registered_outlines[key] = nil unless path = Outlines.path(reg)
      begin
        shape = Outlines.atlas.add_path(path, embolden: bold ? Font::Face::EMBOLDEN.to_f32 : 0.0_f32)
      rescue ex : Error
        @full = true if ex.result.limit? || ex.result.out_of_memory?
        return @full ? nil : (@registered_outlines[key] = nil)
      end
      instance = ::GfxUtil.emit_shape(Style.new, shape)
      x0, y0, x1, y1 = instance ? bounds([instance]) : {0_f32, 0_f32, 0_f32, 0_f32}
      @registered_outlines[key] = RegisteredOutline.new(shape, instance.nil?, x0, y0, x1, y1)
    end

    # The instance of registered glyph *glyph* drawn with *style*; nil when
    # empty or Slug refuses *style*.
    def emit(glyph : RegisteredOutline, style : Style) : Instance?
      ::GfxUtil.emit_shape(style, glyph.shape)
    rescue Error
    end

    # Instances of *glyph* drawn with *style*.
    def emit(glyph : OutlineGlyph, style : Style) : Array(Instance)
      emit_into(glyph.font, glyph.gid, style) || [] of Instance
    end

    private def emit_into(font : OutlineFont, gid : UInt32, style : Style) : Array(Instance)?
      ::GfxUtil.emit_glyphs(Outlines.atlas, font, style, [Placement.new(glyph_id: gid)])
    rescue ex : Error
      @full = true if ex.result.limit? || ex.result.out_of_memory?
      nil
    end

    private def build_outline(key : {UInt16, UInt32}, face_id : Int32, gid : UInt32) : OutlineGlyph?
      face = @fonts.faces[face_id]
      return @outlines[key] = nil if paints(face_id).try(&.glyph?(gid))
      return @outlines[key] = nil unless font = Outlines.font(@fonts.library, face)
      instances = emit_into(font, gid, Style.new)
      return nil if @full
      return @outlines[key] = nil unless instances
      size = face.size.to_f32
      slant = face.slanted? ? Font::Face::SLANT.to_f32 : 0_f32
      template = instances[0]? || Instance.new
      layered = color?(font, gid)
      x0, y0, x1, y1 = bounds(instances)
      @outlines[key] = OutlineGlyph.new(font, gid, template, instances.empty?, layered, size, slant, x0, y0, x1, y1)
    end

    private def paints(face_id : Int32) : FontPaints?
      @paints.fetch(face_id) { @paints[face_id] = FontPaints.load(@fonts.faces[face_id].ft) }
    end

    # Whether the glyph has color layers of its own.
    private def color?(font : OutlineFont, gid : UInt32) : Bool
      Outlines.atlas.color(font, gid)[0].color?
    rescue Error
      false
    end

    # The box of *instances* at the origin.
    private def bounds(instances : Array(Instance)) : {Float32, Float32, Float32, Float32}
      x0 = y0 = Float32::INFINITY
      x1 = y1 = -Float32::INFINITY
      instances.each do |i|
        r = i.rect
        m = i.xform
        o = i.origin
        { {r[0], r[1]}, {r[2], r[1]}, {r[0], r[3]}, {r[2], r[3]} }.each do |(x, y)|
          px = m[0] * x + m[2] * y + o[0]
          py = m[1] * x + m[3] * y + o[1]
          x0 = Math.min(x0, px)
          y0 = Math.min(y0, py)
          x1 = Math.max(x1, px)
          y1 = Math.max(y1, py)
        end
      end
      instances.empty? ? {0_f32, 0_f32, 0_f32, 0_f32} : {x0, y0, x1, y1}
    end

    # Glyph *gid* of face *face_id* for *span* cells at the scale of *lay*.
    def glyph(face_id : Int32, gid : UInt32, span : Int32, lay : Layout) : AtlasGlyph?
      key = {face_id.to_u16!, gid, span.to_u8!, lay.sx.to_f32, lay.sy.to_f32}
      @glyphs.fetch(key) { render_glyph(key, face_id, gid, span, lay) }
    end

    def sprite(sprite : Sprite) : AtlasGlyph?
      key = {SPRITE_FACE, sprite.value, 1_u8, 1.0_f32, 1.0_f32}
      @glyphs.fetch(key) do
        bm = @canvas.draw(sprite)
        @glyphs[key] = store_gray(bm.width, bm.height, bm.data, bm.width, bm.left, bm.top)
      end
    end

    # Code point *cp* drawn as a sprite *cells* wide, heavier when *bold*;
    # nil when no sprite covers it or the atlas is full.
    def drawn(cp : UInt32, cells : Int32, bold : Bool) : AtlasGlyph?
      key = {cp, cells, bold}
      @drawn.fetch(key) do
        bm = @canvas.glyph(cp, cells, bold)
        @drawn[key] = bm && store_gray(bm.width, bm.height, bm.data, bm.width, bm.left, bm.top)
      end
    end

    # Registered glyph *reg* of terminal *owner* (registrations are per
    # terminal) in foreground *fg*, laid out for a span *span_w* pixels wide
    # in the box of *lay*.
    def registered(owner : UInt64, reg : Glyphs::Registration, span_w : Int32, lay : Layout,
                   fg : UInt32) : AtlasGlyph?
      key = {owner, reg.serial, span_w, lay.height, lay.ascent, reg.colr.try(&.foreground?) ? fg : 0_u32}
      return @registered[key] if @registered.has_key?(key)
      @full = true if @registered.size >= REGISTERED_MAX
      return if @full
      res = @raster.render(reg, span_w, lay.height, lay.ascent, fg)
      stored = res.try { |r| store_registered(r) }
      return if @full
      @registered[key] = stored
    end

    # Vector glyph *vec* (glyph protocol `vg`) in foreground *fg*, drawn
    # into a span *span_w* pixels wide in the box of *lay*.
    def registered(vec : ::Tesserula::Glyphs::Vector, span_w : Int32, lay : Layout, fg : UInt32) : AtlasGlyph?
      key = {vec.serial, span_w, lay.height, vec.uses_foreground? && !vec.foreground? ? fg : 0_u32}
      return @vectors[key] if @vectors.has_key?(key)
      @full = true if @vectors.size >= REGISTERED_MAX
      return if @full
      res = @raster.render(vec, span_w, lay.height, fg)
      stored = res.try { |r| store_registered(r) }
      return if @full
      @vectors[key] = stored
    end

    def close : Nil
      @gray.close
      @color.close
    end

    private def render_glyph(key : {UInt16, UInt32, UInt8, Float32, Float32}, face_id : Int32, gid : UInt32,
                             span : Int32, lay : Layout) : AtlasGlyph?
      face = @fonts.faces[face_id]
      ag = nil
      if (font = paints(face_id)) && font.glyph?(gid)
        # The key holds no foreground: what a font paints in it shows white.
        if drawn = @raster.render(font, gid, span * lay.cell_w, lay.height, 0xffffffff_u32)
          ag = store_registered(drawn)
        end
      elsif slot = face.render(gid, lay.sx, lay.sy)
        bm = slot.value.bitmap
        w = bm.width.to_i32
        h = bm.rows.to_i32
        left = slot.value.bitmap_left
        top = slot.value.bitmap_top
        if w > 0 && h > 0
          case bm.pixel_mode
          when LibFT::PIXEL_MODE_GRAY
            ag = store_gray(w, h, Slice.new(bm.buffer, bm.pitch.abs * h), bm.pitch.abs, left, top)
          when LibFT::PIXEL_MODE_MONO
            ag = store_gray(w, h, expand_mono(bm, w, h), w, left, top)
          when LibFT::PIXEL_MODE_BGRA
            ag = store_color(bm, w, h, face.scale * (face.scalable? ? 1.0 : Math.min(lay.sx, lay.sy)),
              span * lay.cell_w, lay.height)
          end
        else
          ag = AtlasGlyph.new(false, 0, 0, 0, 0, 0, 0)
        end
      end
      return nil if @full
      @glyphs[key] = ag
    end

    private def store_registered(r : GlyphRaster::Result) : AtlasGlyph?
      atlas = r.gray ? @gray : @color
      unless place = atlas.insert(r.w, r.h, r.data, r.gray ? r.w : r.w * 4)
        @full = true
        return
      end
      AtlasGlyph.new(!r.gray, place[0].to_u16, place[1].to_u16, r.w.to_u16, r.h.to_u16, r.x.to_i16!, r.y.to_i16!)
    end

    private def expand_mono(bm : LibFT::Bitmap, w : Int32, h : Int32) : Bytes
      bits = Bytes.new(w * h)
      h.times do |y|
        row = bm.buffer + y * bm.pitch.abs
        w.times { |x| bits[y * w + x] = (row[x >> 3] >> (7 - (x & 7))) & 1 != 0 ? 255_u8 : 0_u8 }
      end
      bits
    end

    private def store_gray(w : Int32, h : Int32, data : Bytes, pitch : Int32, left : Int32, top : Int32) : AtlasGlyph?
      return AtlasGlyph.new(false, 0, 0, 0, 0, 0, 0) if w == 0 || h == 0
      unless place = @gray.insert(w, h, data, pitch)
        @full = true
        return nil
      end
      AtlasGlyph.new(false, place[0].to_u16, place[1].to_u16, w.to_u16, h.to_u16, left.to_i16, top.to_i16)
    end

    # A color (emoji) bitmap scaled down by area averaging to fit
    # *box_w* x *box_h*, unpremultiplied (FreeType's BGRA is premultiplied).
    private def store_color(bm : LibFT::Bitmap, w : Int32, h : Int32, scale : Float64, box_w : Int32,
                            box_h : Int32) : AtlasGlyph?
      s = Math.min(scale, Math.min(box_w / w, box_h / h))
      dw = Math.max(1, (w * s).round.to_i32)
      dh = Math.max(1, (h * s).round.to_i32)
      pixels = Bytes.new(dw * dh * 4)
      pitch = bm.pitch.abs
      dh.times do |dy|
        sy0 = dy * h / dh
        sy1 = (dy + 1) * h / dh
        dw.times do |dx|
          sx0 = dx * w / dw
          sx1 = (dx + 1) * w / dw
          acc = StaticArray(Float64, 4).new(0.0)
          total = 0.0
          y = sy0.floor.to_i32
          while y < sy1 && y < h
            wy = Math.min(y + 1.0, sy1) - Math.max(y.to_f, sy0)
            x = sx0.floor.to_i32
            while x < sx1 && x < w
              wx = Math.min(x + 1.0, sx1) - Math.max(x.to_f, sx0)
              p = bm.buffer + y * pitch + x * 4
              k = wx * wy
              4.times { |c| acc[c] += p[c] * k }
              total += k
              x += 1
            end
            y += 1
          end
          o = (dy * dw + dx) * 4
          a = total > 0 ? acc[3] / total : 0.0
          if a > 0
            pixels[o] = (acc[2] / total / a * 255).round.clamp(0, 255).to_u8
            pixels[o + 1] = (acc[1] / total / a * 255).round.clamp(0, 255).to_u8
            pixels[o + 2] = (acc[0] / total / a * 255).round.clamp(0, 255).to_u8
            pixels[o + 3] = a.round.clamp(0, 255).to_u8
          end
        end
      end
      unless place = @color.insert(dw, dh, pixels, dw * 4)
        @full = true
        return nil
      end
      AtlasGlyph.new(true, place[0].to_u16, place[1].to_u16, dw.to_u16, dh.to_u16, 0_i16, 0_i16)
    end
  end
end
