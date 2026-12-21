require "unicode_width"
require "./gfx"
require "./glyphs/glyph_cache"
require "./scene"

module Tesserula::Render
  # :nodoc:
  # A cell as drawn, colors resolved: *rune* its first code point,
  # *cluster* its whole grapheme cluster when it has more, *attr* its flags
  # (`Attr::Wide`, `Attr::Wdummy` for the second column of a wide cell,
  # `Attr::Invisible` hides the text), *fg*, *bg* and *ul* packed RGBA (red
  # in the low byte; *bg* alpha 0 shows the clear color, *ul* 0 the
  # foreground) and *overline*.
  record Ink, rune : UInt32 = 0x20_u32, cluster : String? = nil, attr : Attr = Attr::None, fg : UInt32 = 0xffffffff_u32,
    bg : UInt32 = 0_u32, ul : UInt32 = 0_u32, overline : Bool = false do
    # Whether the cell draws no text.
    def blank? : Bool
      cluster.nil? && (rune == 0x20 || rune == 0)
    end
  end

  # :nodoc:
  # Text drawn larger than the cells: *text* at *scale* times the font
  # size in a block of *cols* x *rows* cells whose top left cell is *x*,
  # *y*, aligned in it by *halign* and *valign* (0 start, 1 end, 2
  # centered) and shrunk to fit. *attr* gives the style and decorations.
  record Block, x : Int32, y : Int32, cols : Int32, rows : Int32, text : String, scale : Float64,
    attr : Attr = Attr::None, fg : UInt32 = 0xffffffff_u32, ul : UInt32 = 0_u32, overline : Bool = false,
    halign : UInt8 = 0_u8, valign : UInt8 = 0_u8, part : {Int32, Int32, Int32, Int32}? = nil do
    # The cells drawn, as `Grid::BigText#drawn`.
    def drawn : {Int32, Int32, Int32, Int32}
      if p = part
        {x + p[0], y + p[1], x + p[0] + p[2], y + p[1] + p[3]}
      else
        {x, y, x + cols, y + rows}
      end
    end
  end

  # :nodoc:
  # How a `RowBuilder` draws: *boxdraw* draws box drawing, block and
  # legacy computing characters as sprites, *braille* braille too, *bold*
  # draws them heavier in bold cells.
  record BuilderOptions, boxdraw : Bool = true, braille : Bool = true, bold : Bool = false

  # :nodoc:
  # Turns rows of `Ink` and `Block`s into their drawing in a `Scene`:
  # backgrounds, shaped runs, sprites, decorations. No GL of its own.
  class RowBuilder
    private SHAPES_MAX          = 4096
    private CELLS               = UnicodeWidth::Policy.new
    private VARIATION_SELECTORS = 0xFE00_u32..0xFE0F_u32

    @cells = [] of Ink
    @hidden = [] of Bool
    @cps = [] of UInt32
    @clusters = [] of Int32
    @rel = [] of Int32
    @shapes = {} of {Int32, Array(UInt32), Array(Int32)} => Array(Font::ShapedGlyph)
    @reach_top = 0
    @reach_bot = 0
    @lay = Layout.new(0, 1, 0, 1, 0, 1.0, 1.0)
    @shaper = Font::Shaper.new

    property options : BuilderOptions

    # Vector glyphs (glyph protocol `vg`) by the rune that stands for them
    # in `Ink#rune`.
    property vectors : Hash(UInt32, ::Tesserula::Glyphs::Vector)? = nil

    def initialize(@fonts : Font::Collection, @glyph_cache : GlyphCache, @scene : Scene,
                   @options : BuilderOptions = BuilderOptions.new)
    end

    def set_fonts(fonts : Font::Collection, cache : GlyphCache) : Nil
      @fonts = fonts
      @glyph_cache = cache
      @shapes.clear
    end

    # A grid of *cols* columns.
    def resize(cols : Int32) : Nil
      @cells = Array.new(cols, Ink.new)
      @hidden = Array.new(cols, false)
    end

    delegate close, to: @shaper

    # Draws row *y* of *line* into the scene, with the slices of *blocks*
    # that cross it. *volatile* marks a row the scene must not move with a
    # scroll.
    def build_row(y : Int32, line : Slice(Ink), blocks : Enumerable(Block), volatile : Bool = false) : Nil
      @scene.damage_row(y)
      @scene.rows[y].clear
      @scene.text[y].clear
      @scene.clipped[y].clear
      @scene.clip_x[y].clear
      @scene.changed = true
      @reach_top = Int32::MAX
      @reach_bot = Int32::MIN
      @lay = Layout.new(0, @scene.cw, y * @scene.ch, @scene.ch, @fonts.metrics.ascent, 1.0, 1.0)
      cols = Math.min(@scene.cols, line.size)
      base = y * @scene.cols
      cols.times do |x|
        g = line[x]
        @cells[x] = g
        @scene.bg[base + x] = g.bg
        @hidden[x] = g.attr.wdummy? || g.attr.invisible?
      end
      (cols...@scene.cols).each { |x| @scene.bg[base + x] = 0_u32 }

      build_text(y, cols)
      build_decorations(y, cols)
      lay = @lay
      blocks.each { |b| emit_block(y, b) if b.drawn[1] <= y < b.drawn[3] }
      @lay = lay
      @scene.volatile[y] = volatile
      @scene.measure_row(y, @reach_top <= @reach_bot ? {@reach_top, @reach_bot} : nil)
      @scene.damage_row(y)
    end

    # Packed RGBA *c* as Slug's float RGBA.
    def self.color(c : UInt32) : StaticArray(Float32, 4)
      StaticArray[(c & 0xff) / 255_f32, ((c >> 8) & 0xff) / 255_f32, ((c >> 16) & 0xff) / 255_f32, 1_f32]
    end

    private def emoji?(cp : UInt32) : Bool
      return true if 0x1F1E6 <= cp <= 0x1F1FF
      props = UnicodeWidth.props(cp)
      props.pictographic? && CELLS.cells(props) == 2
    end

    # Shapes the row in runs of cells sharing a style and a face; a run
    # ends at blanks, hidden cells, grapheme clusters and sprites.
    private def build_text(y : Int32, cols : Int32) : Nil
      x = 0
      while x < cols
        g = @cells[x]
        if @hidden[x] || g.blank?
          x += 1
          next
        end
        if vec = vector(g)
          emit_vector(x, y, g, vec)
          x += 1
          next
        end
        if drawn?(g)
          emit_drawn(x, y, g)
          x += 1
          next
        end
        style = Font::Style.of(g.attr.bold?, g.attr.italic?)
        if text = g.cluster
          emit_cluster(x, y, text, style)
          x += 1
          next
        end
        face = @fonts.face_for(g.rune, style, emoji?(g.rune))
        @cps.clear
        @clusters.clear
        start = x
        while x < cols
          c = @cells[x]
          if c.attr.wdummy? && x != start
            x += 1
            next
          end
          if x != start
            break if @hidden[x] || c.blank? || c.cluster || vector(c) || drawn?(c) || Font::Style.of(c.attr.bold?, c.attr.italic?) != style ||
                     @fonts.face_for(c.rune, style, emoji?(c.rune)) != face
          end
          @cps << c.rune
          @clusters << x
          x += 1
        end
        emit_shaped(face, y)
      end
    end

    # The run in @cps/@clusters shaped with clusters from its first cell,
    # cached: unchanged text is not shaped again.
    private def shaped(face_id : Int32) : Array(Font::ShapedGlyph)
      base = @clusters[0]? || 0
      @rel.clear
      @clusters.each { |c| @rel << c - base }
      key = {face_id, @cps, @rel}
      if glyphs = @shapes[key]?
        return glyphs
      end
      @shapes.clear if @shapes.size >= SHAPES_MAX
      out = @shaper.shape(@fonts.faces[face_id], @cps, @rel, @fonts.features).dup
      @shapes[{face_id, @cps.dup, @rel.dup}] = out
    end

    private def emit_shaped(face_id : Int32, y : Int32) : Nil
      base = @clusters[0]? || 0
      lay = @lay
      pen = 0.0
      last = -1
      shaped(face_id).each do |sg|
        cell = base + sg.cluster
        if cell != last
          last = cell
          pen = (lay.x0 + cell * lay.cell_w).to_f
        end
        emit_glyph(face_id, sg.gid, cell, pen + sg.x_offset * lay.sx, sg.y_offset * lay.sy, y)
        pen += sg.x_advance * lay.sx
      end
    end

    private def emit_cluster(x : Int32, y : Int32, text : String, style : Font::Style) : Nil
      first = text[0].ord.to_u32
      emoji = !text.includes?('\u{FE0E}') && (text.includes?('\u{FE0F}') || emoji?(first))
      face_id = @fonts.face_for(first, style, emoji)
      @cps.clear
      @clusters.clear
      text.each_char do |ch|
        @cps << ch.ord.to_u32
        @clusters << x
      end
      if shaped(face_id).none? { |sg| sg.gid == 0 }
        emit_shaped(face_id, y)
        return
      end
      text.each_char do |ch|
        cp = ch.ord.to_u32
        next if VARIATION_SELECTORS.includes?(cp)
        f = @fonts.face_for(cp, style)
        emit_glyph(f, @fonts.faces[f].glyph_index(cp), x, (@lay.x0 + x * @lay.cell_w).to_f, 0.0, y)
      end
    end

    private def add_text(y : Int32, i : Instance, top : Int32, bot : Int32) : Nil
      if @lay.clip
        @scene.clipped[y] << i
        @scene.clip_x[y] << {@lay.clip_left, @lay.clip_right}
      else
        @scene.text[y] << i
        @reach_top = Math.min(@reach_top, top)
        @reach_bot = Math.max(@reach_bot, bot)
      end
    end

    private def emit_glyph(face_id : Int32, gid : UInt32, cell : Int32, px : Float64, yoff : Float64, y : Int32) : Nil
      ink = @cells[cell]
      emit_glyph(face_id, gid, ink.attr.wide? ? 2 : 1, cell, px, yoff, y, ink.fg)
    end

    private def emit_glyph(face_id : Int32, gid : UInt32, span : Int32, cell : Int32, px : Float64, yoff : Float64,
                           y : Int32, fg : UInt32) : Nil
      lay = @lay
      if ol = @glyph_cache.outline(face_id, gid)
        if ol.layered
          emit_layers(y, ol, lay.x0 + cell * lay.cell_w, lay.top, span * lay.cell_w, lay.height, fg)
        else
          baseline = lay.top + lay.ascent - yoff.round.to_i32
          if symbol?(@cells[cell]) && (k = fit(ol, cell, span)) < 1.0
            # Centered in its cells and about its own middle.
            width = (ol.x1 - ol.x0) * ol.size * lay.sx * k
            left = lay.x0 + cell * lay.cell_w + (span * lay.cell_w - width) / 2
            middle = (ol.y0 + ol.y1) / 2 * ol.size * lay.sy
            stamp(y, ol, (left - ol.x0 * ol.size * lay.sx * k).round.to_i32, (baseline - middle * (1 - k)).round.to_i32,
              fg, k.to_f32)
          else
            stamp(y, ol, px.round.to_i32, baseline, fg)
          end
        end
        return
      end
      return unless ag = @glyph_cache.glyph(face_id, gid, span, lay)
      return if ag.w == 0 || ag.h == 0
      if ag.color
        x0 = lay.x0 + cell * lay.cell_w + (span * lay.cell_w - ag.w.to_i32) // 2
        y0 = lay.top + (lay.height - ag.h.to_i32) // 2
      else
        x0 = px.round.to_i32 + ag.left
        y0 = lay.top + lay.ascent - ag.top - yoff.round.to_i32
      end
      push(y, x0, y0, ag, fg, ag.color ? Quad::COLOR : 0_u32)
    end

    # Arrows to miscellaneous symbols, private use icons, and pictographs.
    private SYMBOLS = {0x2190_u32..0x2bff_u32, 0xe000_u32..0xf8ff_u32, 0x1f000_u32..0x1fbff_u32, 0xf0000_u32..0x10fffd_u32}

    # Whether *ink* shows a symbol or a private use icon, which fonts often draw
    # wider than its cells. Text keeps its size: accents and slants may reach out.
    private def symbol?(ink : Ink) : Bool
      ink.cluster.nil? && SYMBOLS.any?(&.includes?(ink.rune))
    end

    # How much glyph *ol* shrinks to stay off the text after its *span* cells
    # from *cell* on; 1.0 where it fits or a blank cell follows.
    private def fit(ol : OutlineGlyph, cell : Int32, span : Int32) : Float64
      return 1.0 if ol.empty
      room = span * @lay.cell_w
      width = (ol.x1 - ol.x0) * ol.size * @lay.sx
      return 1.0 if width <= room + 1
      following = @cells[cell + span]?
      following.nil? || (following.blank? && width <= room + @lay.cell_w + 1) ? 1.0 : (room / width).to_f64
    end

    # Adds the quad of *ag* at *x0*, *y0* to row *y*, cut to the layout's
    # clip band.
    private def push(y : Int32, x0 : Int32, y0 : Int32, ag : AtlasGlyph, fg : UInt32, flags : UInt32) : Nil
      ax = ag.x.to_i32
      aw = ag.w.to_i32
      ay = ag.y.to_i32
      ah = ag.h.to_i32
      lay = @lay
      if lay.clip
        if (cut = lay.clip_top - y0) > 0
          ay += cut
          ah -= cut
          y0 += cut
        end
        ah = Math.min(ah, lay.clip_bot - y0)
        if (cut = lay.clip_left.to_i64 - x0) > 0
          cut = Math.min(cut, aw.to_i64).to_i32
          ax += cut
          aw -= cut
          x0 += cut
        end
        aw = Math.min(aw.to_i64, lay.clip_right.to_i64 - x0).to_i32
        return if ah <= 0 || aw <= 0
      end
      @scene.rows[y] << Quad.new(x0.to_i16!, y0.to_i16!, ax.to_u16!, ay.to_u16!, aw.to_u16!, ah.to_u16!, fg, flags)
    end

    # Slug's glyph *ol*, *k* times its size, with its pen at *x*, *baseline* in
    # row *y*.
    private def stamp(y : Int32, ol : OutlineGlyph, x : Int32, baseline : Int32, fg : UInt32, k : Float32 = 1_f32) : Nil
      return if ol.empty
      lay = @lay
      sx = ol.size * lay.sx.to_f32 * k
      sy = ol.size * lay.sy.to_f32 * k
      i = ol.template
      i.xform = StaticArray[sx, 0_f32, ol.slant * sy, -sy]
      origin = i.origin
      origin[0] = x.to_f32
      origin[1] = baseline.to_f32
      i.origin = origin
      i.col = RowBuilder.color(fg)
      add_text(y, i, (baseline - ol.y1 * sy).floor.to_i32 - 1, (baseline - ol.y0 * sy).ceil.to_i32 + 1)
    end

    # Glyph *ol*'s color layers, centered in a box of *w* x *h* pixels at
    # *x*, *top* and shrunk to fit.
    private def emit_layers(y : Int32, ol : OutlineGlyph, x : Int32, top : Int32, w : Int32, h : Int32, fg : UInt32) : Nil
      return if ol.empty
      ew = ol.x1 - ol.x0
      eh = ol.y1 - ol.y0
      return unless ew > 0 && eh > 0
      s = Math.min(ol.size, Math.min(w / ew, h / eh))
      px = x + (w - ew * s) / 2 - ol.x0 * s
      baseline = top + (h - eh * s) / 2 + ol.y1 * s
      style = Style.new(
        transform: StaticArray[s, 0_f32, 0_f32, -s, px.to_f32, baseline.to_f32],
        color: RowBuilder.color(fg))
      bot = (baseline - ol.y0 * s).ceil.to_i32 + 1
      @glyph_cache.emit(ol, style).each { |i| add_text(y, i, (baseline - ol.y1 * s).floor.to_i32 - 1, bot) }
    end

    private def build_decorations(y : Int32, cols : Int32) : Nil
      cols.times do |x|
        g = @cells[x]
        next if g.attr.wdummy?
        span = g.attr.wide? ? 2 : 1
        decorate(x, span, y, g.attr, g.fg, g.ul, g.overline)
      end
    end

    private def decorate(x : Int32, span : Int32, y : Int32, attr : Attr, fg : UInt32, ul : UInt32, overline : Bool) : Nil
      if sprite = underline_sprite(attr.underline_style)
        emit_decoration(sprite, x, span, y, ul == 0 ? fg : ul)
      end
      emit_decoration(Font::Sprite::Strike, x, span, y, fg) if attr.struck?
      emit_decoration(Font::Sprite::Overline, x, span, y, fg) if overline
    end

    # A decoration under cell *x* (*span* cells) of row *y*: one sprite per
    # screen column, moved down with the layout's vertical scale.
    private def emit_decoration(sprite : Font::Sprite, x : Int32, span : Int32, y : Int32, fg : UInt32) : Nil
      return unless ag = @glyph_cache.sprite(sprite)
      return if ag.w == 0 || ag.h == 0
      lay = @lay
      ty = lay.top + (ag.top * lay.sy).round.to_i32
      return if lay.clip && !(lay.clip_top <= ty < lay.clip_bot)
      px = lay.x0 + x * lay.cell_w
      (span * lay.cell_w // @scene.cw).times { |k| push(y, px + k * @scene.cw, ty, ag, fg, 0_u32) }
    end

    # Whether *g* is drawn as a sprite instead of a font glyph.
    private def drawn?(g : Ink) : Bool
      @options.boxdraw && g.cluster.nil? && Font::SpriteGlyphs.covers?(g.rune) &&
        (@options.braille || !Font::SpriteGlyphs.braille?(g.rune))
    end

    # The vector glyph *g* stands for, if any.
    private def vector(g : Ink) : ::Tesserula::Glyphs::Vector?
      return if g.cluster
      @vectors.try(&.[g.rune]?)
    end

    # Vector glyph *vec* in cell *x*, across as many cells as it is wide.
    private def emit_vector(x : Int32, y : Int32, g : Ink, vec : ::Tesserula::Glyphs::Vector) : Nil
      return unless ag = @glyph_cache.registered(vec, vec.width * @lay.cell_w, @lay, g.fg)
      return if ag.w == 0 || ag.h == 0
      push(y, @lay.x0 + x * @lay.cell_w + ag.left, @lay.top + ag.top, ag, g.fg, ag.color ? Quad::COLOR : 0_u32)
    end

    private def emit_drawn(x : Int32, y : Int32, g : Ink) : Nil
      bold = @options.bold && g.attr.bold?
      return unless ag = @glyph_cache.drawn(g.rune, g.attr.wide? ? 2 : 1, bold)
      return if ag.w == 0 || ag.h == 0
      @scene.rows[y] << Quad.new((x * @scene.cw + ag.left).to_i16!, (y * @scene.ch + ag.top).to_i16!, ag.x, ag.y, ag.w,
        ag.h, g.fg, 0_u32)
    end

    # The slice in row *y* of block *b*: its text at its scale, aligned in
    # its area, shrunk to fit and cut to the row.
    private def emit_block(y : Int32, b : Block) : Nil
      return if b.text.empty? || b.cols <= 0 || b.rows <= 0
      bw = b.cols * @scene.cw
      bh = b.rows * @scene.ch
      sc = b.scale
      frac = sc / b.rows
      aw = Math.max((bw * frac).round.to_i32, 1)
      ah = Math.max((bh * frac).round.to_i32, 1)
      left = b.x * @scene.cw
      top = b.y * @scene.ch
      ax = left + align(b.halign, bw - aw)
      ay = top + align(b.valign, bh - ah)
      style = Font::Style.of(b.attr.bold?, b.attr.italic?)
      runs = block_runs(b.text, style)
      natural = runs.sum { |run| run[1].x_advance } * sc
      sc *= aw / natural if natural > aw

      band = y * @scene.ch
      x0, _, x1, _ = b.drawn
      cl, cr = b.part ? {x0 * @scene.cw, x1 * @scene.cw} : {Int32::MIN, Int32::MAX}
      @lay = Layout.new(ax, aw, ay, ah, (@fonts.metrics.ascent * sc).round.to_i32, sc, sc, true, band, band + @scene.ch,
        cl, cr)
      pen = ax.to_f
      runs.each do |(f, sg)|
        adv = sg.x_advance * sc
        emit_block_glyph(y, f, sg, pen, adv, sc, ay, ah, b.fg)
        pen += adv
      end

      @lay = Layout.new(left, @scene.cw, top, bh, 0, 1.0, b.rows.to_f, true, band, band + @scene.ch)
      decorate(x0 - b.x, x1 - x0, y, b.attr, b.fg, b.ul, b.overline)
    end

    private def block_runs(text : String, style : Font::Style) : Array({Int32, Font::ShapedGlyph})
      runs = [] of {Int32, Font::ShapedGlyph}
      first = text[0].ord.to_u32
      emoji = !text.includes?('\u{FE0E}') && (text.includes?('\u{FE0F}') || emoji?(first))
      face_id = @fonts.face_for(first, style, emoji)
      @cps.clear
      @clusters.clear
      text.each_char do |ch|
        @cps << ch.ord.to_u32
        @clusters << 0
      end
      whole = shaped(face_id)
      if whole.none? { |sg| sg.gid == 0 }
        whole.each { |sg| runs << {face_id, sg} }
        return runs
      end
      text.each_char do |ch|
        cp = ch.ord.to_u32
        f = @fonts.face_for(cp, style)
        @cps.clear
        @clusters.clear
        @cps << cp
        @clusters << 0
        shaped(f).each { |sg| runs << {f, sg} }
      end
      runs
    end

    private def emit_block_glyph(y : Int32, f : Int32, sg : Font::ShapedGlyph, pen : Float64, adv : Float64, sc : Float64,
                                 ay : Int32, ah : Int32, fg : UInt32) : Nil
      if ol = @glyph_cache.outline(f, sg.gid)
        if ol.layered
          emit_layers(y, ol, pen.round.to_i32, ay, adv.round.to_i32, ah, fg)
        else
          stamp(y, ol, (pen + sg.x_offset * sc).round.to_i32, ay + @lay.ascent - (sg.y_offset * sc).round.to_i32, fg)
        end
      elsif (ag = @glyph_cache.glyph(f, sg.gid, Math.max((adv / @lay.cell_w).round.to_i, 1), @lay)) && ag.w > 0 && ag.h > 0
        if ag.color
          x0 = (pen + (adv - ag.w) / 2).round.to_i32
          y0 = ay + (ah - ag.h.to_i32) // 2
        else
          x0 = (pen + sg.x_offset * sc).round.to_i32 + ag.left
          y0 = ay + @lay.ascent - ag.top - (sg.y_offset * sc).round.to_i32
        end
        push(y, x0, y0, ag, fg, ag.color ? Quad::COLOR : 0_u32)
      end
    end

    private def align(how : UInt8, room : Int32) : Int32
      case how
      when 1 then room
      when 2 then room // 2
      else        0
      end
    end

    private def underline_sprite(style : UnderlineStyle) : Font::Sprite?
      case style
      in .none?   then nil
      in .single? then Font::Sprite::Underline
      in .double? then Font::Sprite::DoubleUnderline
      in .curly?  then Font::Sprite::CurlyUnderline
      in .dotted? then Font::Sprite::DottedUnderline
      in .dashed? then Font::Sprite::DashedUnderline
      end
    end
  end
end
