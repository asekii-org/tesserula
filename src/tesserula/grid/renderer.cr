module Tesserula::Grid
  # :nodoc:
  # Draws a surface with `Render`: the root's regions into the base
  # pane, each visible layer into a pane of its own, then the base and the
  # layers composited over it into a framebuffer. Needs the GL context
  # current that made it.
  class Renderer
    alias Ink = Render::Ink
    alias Rect = Render::Rect
    alias GL = Render::GL

    # Bytes of image textures a pane keeps beyond the ones it draws.
    TEXTURE_LIMIT = 32_i64 << 20

    # A grid of cells drawn into a frame of its own, rebuilding only the
    # rows, edges, images and cursor that changed.
    private class Pane
      getter screen = Screen.new
      getter scene = Render::Scene.new
      getter gpu : Render::GPU
      # The color and opacity of the background where cells have none.
      property clear = {0xff000000_u32, 1.0}

      @builder : Render::RowBuilder
      @size = {0, 0, 0, 0, 0}
      @prev = Slice(Ink).empty
      @prev_bigs = [] of Array(Render::Block)
      @prev_edges = [] of Array(Slice(Ink))
      @prev_views = [] of Render::ImageView
      @prev_versions = [] of UInt64
      @fills = [] of Render::Fill
      @rects : Array(Rect)? = nil
      @no_blocks = [] of Render::Block

      def initialize(shared : Render::Shared, fonts : Render::Font::Collection, cache : Render::GlyphCache)
        @gpu = Render::GPU.new(shared)
        @builder = Render::RowBuilder.new(fonts, cache, @scene)
        metrics(fonts)
      end

      def set_fonts(fonts : Render::Font::Collection, cache : Render::GlyphCache) : Nil
        @builder.set_fonts(fonts, cache)
        metrics(fonts)
        @size = {0, 0, 0, 0, 0}
      end

      # Sizes the frame to *width* x *height* pixels holding *cols* x *rows*
      # cells *border* pixels from the top left.
      def resize(width : Int32, height : Int32, cols : Int32, rows : Int32, border : Int32) : Nil
        size = {width, height, cols, rows, border}
        return if size == @size
        @size = size
        @gpu.resize(width, height)
        @scene.damage.resize(width, height)
        @scene.resize(cols, rows, {border, border})
        @builder.resize(cols)
        @prev = Slice(Ink).new(cols * rows, Ink.new(rune: 0_u32))
        @prev_bigs = Array.new(rows) { [] of Render::Block }
        @prev_edges.clear
        @prev_views.clear
        @prev_versions.clear
        @fills.clear
        @scene.damage.full!
      end

      # Rebuilds what changed in `#screen` since the last call.
      def build(theme : Theme) : Nil
        cols = @screen.cols
        @builder.vectors = @screen.vectors
        @screen.rows.times do |y|
          bigs = row_bigs(y)
          redraw = @scene.force[y] || bigs != @prev_bigs[y]
          next unless redraw || @screen.changed[y]
          @screen.changed[y] = false
          line = @screen.inks[y * cols, cols]
          next unless redraw || line != @prev[y * cols, cols]
          @builder.build_row(y, line, bigs)
          @prev[y * cols, cols].copy_from(line)
          @prev_bigs[y] = bigs
          @scene.force[y] = false
        end
        slide
        views
        fills
      end

      # Ends the frame's damage; returns the frame's rectangles that change,
      # nil for all of them.
      def finish : Array(Rect)?
        @rects = @scene.damage.finish
      end

      # Returns the frame's rectangles changed in the last *age* frames, nil
      # for all of them.
      def since(age : Int32) : Array(Rect)?
        @scene.damage.since(age)
      end

      # Draws the rectangles `#finish` returned over *clear* ({rgba,
      # opacity}), then copies *screen* of the frame into *target*.
      def render(cache : Render::GlyphCache, clear : {UInt32, Float64}, screen : Array(Rect),
                 target : UInt32 = 0_u32) : Nil
        rects = @rects || [@scene.damage.bounds]
        return if rects.empty? && screen.empty?
        @gpu.target = target
        @gpu.textures.next_frame
        @gpu.render(@scene, @screen.views, cache, @fills, clear, false, rects, screen, false, false)
        @gpu.textures.trim(TEXTURE_LIMIT) { true }
      end

      def close : Nil
        @builder.close
        @gpu.close
      end

      private def metrics(fonts : Render::Font::Collection) : Nil
        @scene.cw = fonts.metrics.cell_width
        @scene.ch = fonts.metrics.cell_height
      end

      private def row_bigs(y : Int32) : Array(Render::Block)
        list = [] of Render::Block
        @screen.bigs.each do |b|
          k = b.block
          list << k if b.top <= y < b.bottom && k.drawn[1] <= y < k.drawn[3]
        end
        list
      end

      # Shifts the regions scrolled by part of a cell, the lines uncovered
      # drawn in edge rows after the grid.
      private def slide : Nil
        slides = @screen.slides
        @scene.edges = slides.sum(&.edge.size)
        cw = @scene.cw
        ch = @scene.ch
        top = @scene.border[1]
        e = @scene.nrows
        moved = @prev_edges.size != slides.size
        shifts = slides.map_with_index do |s, i|
          unless !moved && @prev_edges[i] == s.edge
            s.edge.each_with_index { |line, k| @builder.build_row(e + k, line, @no_blocks) }
            @scene.damage.band(top + s.y0 * ch, top + s.y1 * ch)
          end
          last = e + s.edge.size - 1
          shift = if s.dx == 0
                    ey = s.dy > 0 ? s.y0 * ch + s.dy - ch - e * ch : s.y1 * ch + s.dy - e * ch
                    Render::Shift.new(s.x0, s.y0, s.x1 - 1, s.y1 - 1, 0, s.dy, e, last, 0, ey)
                  else
                    ex = s.dx > 0 ? s.dx - cw : cw + s.dx
                    Render::Shift.new(s.x0, s.y0, s.x1 - 1, s.y1 - 1, s.dx, 0, e, last, ex, (s.y0 - e) * ch)
                  end
          e = last + 1
          shift
        end
        @prev_edges = slides.map { |s| s.edge.map(&.dup) }
        @scene.shifts = shifts
      end

      private def views : Nil
        views = @screen.views
        if views == @prev_views
          views.each_with_index do |v, i|
            next if @prev_versions[i]? == v.image.version
            damage(v)
            @prev_versions[i] = v.image.version
          end
          return
        end
        @prev_views.each { |v| damage(v) }
        views.each { |v| damage(v) }
        @prev_views = views.dup
        @prev_versions = views.map(&.image.version)
      end

      # Damages the pixels view *v* draws.
      private def damage(v : Render::ImageView) : Nil
        x0 = Math.max(v.clip_x, v.dst_x)
        y0 = Math.max(v.clip_y, v.dst_y)
        x1 = Math.min(v.clip_x + v.clip_w, v.dst_x + v.dst_w)
        y1 = Math.min(v.clip_y + v.clip_h, v.dst_y + v.dst_h)
        return if x0 >= x1 || y0 >= y1
        b = @scene.border
        @scene.damage.add(b[0] + x0, b[1] + y0, x1 - x0, y1 - y0)
      end

      # The bar, underline or hollow cursors, each clipped to its region; a
      # solid block is in the ink.
      private def fills : Nil
        fills = [] of Render::Fill
        @screen.idle_carets.each { |c| outline(c, fills) }
        if (c = @screen.caret) && !c.solid
          outline(c, fills)
        end
        return if fills == @fills
        {@fills, fills}.each &.each { |f| @scene.damage.add(f.x, f.y, f.w, f.h) }
        @fills = fills
      end

      # Adds the fills of caret *c* to *fills*.
      private def outline(c : Screen::Caret, fills : Array(Render::Fill)) : Nil
        cw = @scene.cw
        ch = @scene.ch
        b = @scene.border
        x = b[0] + c.x * cw + c.dx
        y = b[1] + c.y * ch + c.dy
        t = Math.max(1, ch // 12)
        clip = Rect.new(b[0] + c.clip[0] * cw, b[1] + c.clip[1] * ch,
          (c.clip[2] - c.clip[0]) * cw, (c.clip[3] - c.clip[1]) * ch)
        rects = case c.shape
                in .bar?       then [Rect.new(x, y, Math.max(1, cw // 6), ch)]
                in .underline? then [Rect.new(x, y + ch - t, cw, t)]
                in .block?
                  [Rect.new(x, y, cw, t), Rect.new(x, y + ch - t, cw, t), Rect.new(x, y, t, ch),
                   Rect.new(x + cw - t, y, t, ch)]
                end
        rects.each do |r|
          r = r.intersect(clip)
          fills << Render::Fill.new(r.x, r.y, r.w, r.h, c.rgba) unless r.empty?
        end
      end
    end

    getter fonts : Render::Font::Collection

    @shared : Render::Shared
    @cache : Render::GlyphCache
    @base : Pane
    @compositor : Render::Compositor
    @panes = {} of Layer => Pane
    # The layers laid last frame, bottom first.
    @placed = [] of {Layer, Render::Compositor::Layer}
    # Composites the layers shown apart, each into a target of its own.
    @loose : Render::Compositor
    # What the layers changed on the target, beside the base's damage.
    @overlay = Render::Damage.new
    @width = 0
    @height = 0
    @padding = 0
    @scale = 1.0
    @chain : Render::ShaderChain? = nil
    # What the custom shaders read: the frame as drawn without them.
    @plain : GL::Framebuffer? = nil
    @plain_age = 0

    def initialize(@fonts : Render::Font::Collection)
      @shared = Render::Shared.new
      @cache = @shared.cache(@fonts, 0)
      @base = Pane.new(@shared, @fonts, @cache)
      @compositor = Render::Compositor.new(@shared)
      @loose = Render::Compositor.new(@shared)
    end

    # A layer the host shows apart from the target: *detach* is how,
    # *place* its pixels on the target (shadow included), *anchor* the
    # pixels of `Layer#anchor`, *fresh* true when its drawing changed since
    # the last frame and *drawing* the layer moved to *place*'s corner.
    record Apart, layer : Layer, detach : Detach, place : Rect, anchor : Rect?, fresh : Bool,
      drawing : Render::Compositor::Layer

    # Returns the layers shown apart in the last frame, bottom first.
    getter apart = [] of Apart

    # Switches to *fonts*; everything is drawn anew.
    def fonts=(fonts : Render::Font::Collection) : Render::Font::Collection
      old = @cache
      @fonts = fonts
      @cache = @shared.cache(fonts, 0)
      @base.set_fonts(fonts, @cache)
      @panes.each_value(&.set_fonts(fonts, @cache))
      @shared.release(old)
      fonts
    end

    # Sizes the target to *width* x *height* device pixels, the grid
    # *padding* pixels from the top left, layer geometry at *scale*.
    def resize(width : Int32, height : Int32, padding : Int32, scale : Float64) : Nil
      return if {width, height, padding, scale} == {@width, @height, @padding, @scale}
      @width = width
      @height = height
      @padding = padding
      @scale = scale
      @overlay.resize(width, height)
      @overlay.full!
      @plain.try(&.resize(width, height))
      @plain_age = 0
    end

    # Flattens *surface* and draws what changed into the panes.
    def build(surface : Surface) : Nil
      theme = surface.theme
      cw = @fonts.metrics.cell_width
      ch = @fonts.metrics.cell_height
      @base.screen.compose(surface, surface.root, cw, ch)
      @base.resize(@width, @height, surface.cols, surface.rows, @padding)
      # cells without a background of their own show the theme's: a new
      # one is drawn everywhere, not only where cells changed
      clear = {theme.background_rgba | 0xff000000_u32, theme.opacity}
      unless @base.clear == clear
        @base.clear = clear
        @base.scene.damage.full!
      end
      @base.build(theme)
      drawn = [] of {Layer, Render::Compositor::Layer}
      surface.layers.each do |l|
        unless l.visible? && l.width > 0 && l.height > 0
          l.apart = Detach::None
          next
        end
        drawn << {l, draw(surface, l, theme, cw, ch)}
      end
      placed, apart = split(surface, drawn, cw, ch)
      restacked = placed.map(&.[0]) != @placed.map(&.[0])
      @placed.each do |(l, old)|
        now = placed.find { |(p, _)| p.same?(l) }
        add(old.region) if restacked || now.nil? || now[1] != old
      end
      placed.each do |(l, now)|
        old = @placed.find { |(p, _)| p.same?(l) }
        add(now.region) if restacked || old.nil? || old[1] != now || !@panes[l].scene.damage.empty?
      end
      @panes.reject! do |l, pane|
        next false if drawn.any? { |(p, _)| p.same?(l) }
        pane.close
        true
      end
      @placed = placed
      @apart = apart
      @loose.keep(apart.map(&.drawing))
      @panes.each_value do |pane|
        pane.finish
        pane.render(@cache, pane.clear, [] of Rect)
      end
    end

    # The custom shaders every frame goes through, nil without any.
    getter chain

    # Sends every frame through *pipelines*. Shaders the driver refuses are
    # logged and left out.
    def shaders=(pipelines : Array(Render::ShaderPipeline)) : Nil
      drop_chain
      @base.scene.damage.full!
      @overlay.full!
      return if pipelines.empty?
      @chain = Render::ShaderChain.new(pipelines)
    rescue ex : GL::Error
      Render::Log.error { "custom shaders are off: #{ex.message}" }
    end

    # Draws the frame into *target*, which holds the frame drawn *age*
    # frames ago (0: none), and returns the rectangles it changed, nil for
    # all of it. *inputs* is what custom shaders are told.
    def present(target : UInt32, theme : Theme, age : Int32, inputs : Render::ShaderInputs? = nil) : Array(Rect)?
      return compose(target, theme, age) unless @chain && inputs
      plain = @plain ||= GL::Framebuffer.new(@width, @height)
      compose(plain.id, theme, @plain_age)
      @plain_age = 1
      shade(target, inputs)
      nil
    end

    # Runs the custom shaders again over the frame drawn last.
    def shade(target : UInt32, inputs : Render::ShaderInputs) : Nil
      return unless (chain = @chain) && (plain = @plain)
      now = Tesserula.now_ms
      chain.render(plain, target, @width, @height, inputs.data(now), now)
    end

    # True when `#shade` has a frame to work on.
    def shadeable? : Bool
      !@chain.nil? && @plain_age > 0
    end

    private def drop_chain : Nil
      @chain.try(&.close)
      @chain = nil
      @plain.try(&.delete)
      @plain = nil
      @plain_age = 0
    end

    # Copies what changed into *target* and lays the layers over it.
    private def compose(target : UInt32, theme : Theme, age : Int32) : Array(Rect)?
      @base.finish
      @overlay.finish
      copy = damage(age)
      @base.render(@cache, {theme.background_rgba | 0xff000000_u32, theme.opacity}, copy || [bounds], target)
      unless @placed.empty?
        @compositor.begin(target, @width, @height)
        @placed.each do |(_, c)|
          @compositor.composite(c) if copy.nil? || copy.any?(&.intersects?(c.back))
        end
        @compositor.keep(@placed.map(&.[1]))
      end
      copy
    end

    # Returns the rectangles of the target that changed in the last *age*
    # frames, nil for all of them. Custom shaders may change any pixel.
    def changed(age : Int32) : Array(Rect)?
      damage(age) unless @chain
    end

    private def damage(age : Int32) : Array(Rect)?
      return nil unless (base = @base.since(age)) && (over = @overlay.since(age))
      set = base + over
      bounds = self.bounds
      loop do
        grew = false
        @placed.each do |(_, c)|
          back = c.back.intersect(bounds)
          next if back.empty? || set.includes?(back) || !set.any?(&.intersects?(back))
          set << back
          grew = true
        end
        break unless grew
      end
      set
    end

    # Draws the layer of *apart* into *target*, a framebuffer the size of
    # its place, over transparency.
    def draw_apart(apart : Apart, target : UInt32) : Nil
      w, h = apart.place.w, apart.place.h
      GL.bind_framebuffer(GL::FRAMEBUFFER, target)
      GL.disable(GL::SCISSOR_TEST)
      GL.viewport(0, 0, w, h)
      GL.clear_color(0_f32, 0_f32, 0_f32, 0_f32)
      GL.clear(GL::COLOR_BUFFER_BIT)
      @loose.begin(target, w, h)
      @loose.composite(apart.drawing)
    end

    def close : Nil
      drop_chain
      @compositor.close
      @loose.close
      @panes.each_value(&.close)
      @panes.clear
      @base.close
      @shared.release(@cache)
      @shared.close
    end

    # Splits *drawn* into the layers composited on the target and those
    # the host shows apart, top down: a popup only while no layer drawn on
    # the target or in a subsurface covers it, a subsurface only while no
    # layer drawn on the target does.
    private def split(surface : Surface, drawn : Array({Layer, Render::Compositor::Layer}), cw, ch)
      # Shaders only reach what is drawn on the target.
      ways = @chain ? Detach::None : surface.detachable
      placed = [] of {Layer, Render::Compositor::Layer}
      apart = [] of Apart
      target = [] of Rect
      covered = [] of Rect
      drawn.reverse_each do |(l, c)|
        want = l.detach & ways
        way = if want.popup? && covered.none?(&.intersects?(c.region))
                Detach::Popup
              elsif want.subsurface? && target.none?(&.intersects?(c.region))
                Detach::Subsurface
              else
                Detach::None
              end
        l.apart = way
        if way.none?
          placed << {l, c}
          target << c.region
          covered << c.region
        else
          covered << c.region if way.subsurface?
          apart << apart(l, way, c, cw, ch)
        end
      end
      {placed.reverse!, apart.reverse!}
    end

    private def apart(l : Layer, way : Detach, c : Render::Compositor::Layer, cw, ch) : Apart
      place = c.region
      drawing = c.copy_with(area: moved(c.area, place), frame: moved(c.frame, place))
      anchor = l.anchor.try do |(x, y, w, h)|
        Rect.new(@padding + (x * cw).round.to_i, @padding + (y * ch).round.to_i,
          (w * cw).round.to_i, (h * ch).round.to_i)
      end
      old = @apart.find(&.layer.same?(l))
      fresh = old.nil? || old.drawing != drawing || !@panes[l].scene.damage.empty?
      Apart.new(l, way, place, anchor, fresh, drawing)
    end

    # Returns *r* in the pixels of *place*, from its corner.
    private def moved(r : Rect, place : Rect) : Rect
      Rect.new(r.x - place.x, r.y - place.y, r.w, r.h)
    end

    private def bounds : Rect
      Rect.new(0, 0, @width, @height)
    end

    private def add(r : Rect) : Nil
      @overlay.add(r.x, r.y, r.w, r.h)
    end

    # Flattens layer *l* into its pane and returns where to lay it.
    private def draw(surface : Surface, l : Layer, theme : Theme, cw : Int32,
                     ch : Int32) : Render::Compositor::Layer
      pane = @panes[l] ||= Pane.new(@shared, @fonts, @cache)
      bg = theme.rgba(l.background.bg, background: true)
      bg = theme.background_rgba if bg == 0
      bg |= 0xff000000_u32
      clear = {bg, l.opacity}
      unless pane.clear == clear
        pane.clear = clear
        pane.scene.damage.full!
      end
      pad = (l.padding * @scale).round.to_i
      w = l.width * cw + 2 * pad
      h = l.height * ch + 2 * pad
      pane.screen.compose(surface, l, cw, ch, bg)
      pane.resize(w, h, l.width, l.height, pad)
      pane.build(theme)
      ox, oy = l.origin
      area = Rect.new(@padding + (ox * cw).round.to_i - pad, @padding + (oy * ch).round.to_i - pad, w, h)
      frame = area
      ring = 0_u32
      ring_alpha = 0.0
      if border = l.border
        b = Math.max(1, @scale.round.to_i)
        frame = Rect.new(area.x - b, area.y - b, w + 2 * b, h + 2 * b)
        ring = theme.rgba(border) | 0xff000000_u32
        ring_alpha = 1.0
      end
      Render::Compositor::Layer.new(pane.gpu.texture, area, frame, (l.radius * @scale).round.to_i,
        (l.shadow * @scale).round.to_i, (l.blur * @scale).round.to_i, ring, ring_alpha, 0_u32, 0.0, false)
    end
  end
end
