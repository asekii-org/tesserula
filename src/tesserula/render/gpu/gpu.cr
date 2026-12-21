require "../gfx"
require "../scene"
require "../glyphs/glyph_cache"
require "./textures"
require "./shared"

# The GL side of a window's terminal: draws a `Scene` into the frame and
# the target. Every pass runs once per damaged rectangle under a scissor.
class Tesserula::Render::GPU
  # The framebuffer the frame ends up in (0: the window).
  property target = 0_u32
  # The frame's bottom left corner in the target, in GL window coordinates.
  property origin = {0, 0}
  # Whether the target's rows run top-down (dma-bufs read by a compositor),
  # not bottom-up as GL draws.
  property? flip = false
  getter textures = Textures.new

  @w = 1
  @h = 1
  # The offset of the bound framebuffer's drawing area: `origin` in the
  # target, none in the frame.
  @off = {0, 0}
  # The frame the passes draw into before the final pass.
  @frame : GL::Framebuffer? = nil
  @vao_text = 0_u32
  @vao_empty = 0_u32
  @quad_buf = 0_u32
  @bg_buf = 0_u32
  # The rectangle the passes draw into (scissor).
  @clip = Rect.new(0, 0, 1, 1)
  @upload = [] of Quad
  # Slug's glyphs in draw order: `Scene#text` by row, then `Scene#clipped`.
  @text = [] of Instance
  @text_batch : TextBatch? = nil
  # Where each row starts in `@text`, one more for the end.
  @text_rows = [] of Int32
  # Clipped runs: their rectangle in the frame, start and count in `@text`.
  @clipped = [] of {Rect, Int32, Int32}
  # Quads of grid rows outside `Scene#shifts`, from the start of `@upload`.
  @plain = 0
  # The quads and Slug glyphs of each region in `Scene#shifts`, moved with
  # it: the rectangle drawn into, start and count in `@upload`, in `@text`.
  @shifted_quads = [] of {Rect, Int32, Int32}
  @shifted_text = [] of {Rect, Int32, Int32}
  @mvp = StaticArray(Float32, 16).new(0_f32)

  def initialize(@shared : Shared)
    GL.gen_vertex_arrays(1, pointerof(@vao_empty))
    GL.gen_vertex_arrays(1, pointerof(@vao_text))
    GL.gen_buffers(1, pointerof(@quad_buf))
    GL.gen_buffers(1, pointerof(@bg_buf))
    GL.bind_vertex_array(@vao_text)
    GL.bind_buffer(GL::ARRAY_BUFFER, @quad_buf)
    attr_i(0, 2, GL::SHORT, offsetof(Quad, @x))
    attr_i(1, 4, GL::UNSIGNED_SHORT, offsetof(Quad, @ax))
    attr_f(2, offsetof(Quad, @fg))
    attr_i(3, 1, GL::UNSIGNED_INT, offsetof(Quad, @flags))
    GL.bind_vertex_array(0)
  end

  private def attr_i(index : Int32, size : Int32, type : UInt32, offset : Int32) : Nil
    GL.enable_vertex_attrib_array(index.to_u32)
    GL.vertex_attrib_i_pointer(index.to_u32, size, type, sizeof(Quad), Pointer(Void).new(offset.to_u64))
    GL.vertex_attrib_divisor(index.to_u32, 1)
  end

  private def attr_f(index : Int32, offset : Int32) : Nil
    GL.enable_vertex_attrib_array(index.to_u32)
    GL.vertex_attrib_pointer(index.to_u32, 4, GL::UNSIGNED_BYTE, true, sizeof(Quad), Pointer(Void).new(offset.to_u64))
    GL.vertex_attrib_divisor(index.to_u32, 1)
  end

  # A frame of *w* x *h* pixels. Raises `GL::Error` when GL cannot
  # make it.
  def resize(w : Int32, h : Int32) : Nil
    @w = w
    @h = h
    if frame = @frame
      frame.resize(w, h)
    else
      @frame = GL::Framebuffer.new(w, h, GL::NEAREST)
    end
    GL.bind_framebuffer(GL::FRAMEBUFFER, 0)
  end

  # Whether the frame exists: false until the first `#resize`.
  def ready? : Bool
    !@frame.nil?
  end

  # The frame's texture.
  def texture : UInt32
    @frame.not_nil!.texture
  end

  private def draw_images(views : Array(ImageView), layer : ImageLayer) : Nil
    return if views.empty?
    pass = @shared.image
    pass.program.use
    GL.bind_vertex_array(@vao_empty)
    GL.active_texture(GL::TEXTURE0)
    views.each do |v|
      next unless v.layer == layer && v.clip_w > 0 && v.clip_h > 0 && v.dst_w > 0 && v.dst_h > 0
      GL.bind_texture(GL::TEXTURE_2D, @textures.id(v))
      u0 = (v.clip_x - v.dst_x) / v.dst_w
      v0 = (v.clip_y - v.dst_y) / v.dst_h
      u1 = (v.clip_x + v.clip_w - v.dst_x) / v.dst_w
      v1 = (v.clip_y + v.clip_h - v.dst_y) / v.dst_h
      pass.update(Shaders::Image.new(
        StaticArray[v.clip_x.to_f32, v.clip_y.to_f32, v.clip_w.to_f32, v.clip_h.to_f32],
        StaticArray[u0.to_f32, v0.to_f32, u1.to_f32, v1.to_f32]))
      GL.draw_arrays(GL::TRIANGLE_STRIP, 0, 4)
    end
  end

  # Sets the passes' drawing area to the bound framebuffer's.
  private def update_view(border : {Int32, Int32}) : Nil
    @shared.view.update(Shaders::View.new(@w, @h, border, @off))
  end

  # Redraws the frame in *rects* and copies *screen* of it into the
  # target; *direct*, draws *screen* (what the target's contents lack)
  # into the target instead.
  def render(scene : Scene, views : Array(ImageView), glyphs : GlyphCache, fills : Array(Fill),
             clear : {UInt32, Float64}, pad_extend : Bool, rects : Array(Rect), screen : Array(Rect),
             invert : Bool, direct : Bool) : Nil
    @textures.prepare(views, @shared)
    bind(direct)
    GL.disable(GL::FRAMEBUFFER_SRGB)
    GL.enable(GL::BLEND)
    GL.blend_func(GL::ONE, GL::ONE_MINUS_SRC_ALPHA)
    GL.enable(GL::SCISSOR_TEST)
    update_view(scene.border)

    changed = scene.changed?
    upload_text(scene)
    project(scene.border)
    upload_cells(scene) if changed
    GL.bind_buffer_base(GL::SHADER_STORAGE_BUFFER, Shaders::CELLS_BINDING, @bg_buf)

    (direct ? screen : rects).each do |r|
      @clip = r
      scissor(r)
      draw_layers(scene, views, glyphs, fills, clear, pad_extend)
    end
    if direct || screen.empty?
      GL.disable(GL::SCISSOR_TEST)
      GL.bind_vertex_array(0)
      return
    end
    bind(true)
    GL.disable(GL::BLEND)
    final_pass(invert, scene.border)
    screen.each do |r|
      @flip ? GL.scissor(@off[0] + r.x, @off[1] + r.y, r.w, r.h) : scissor(r)
      GL.draw_arrays(GL::TRIANGLES, 0, 3)
    end
    GL.disable(GL::SCISSOR_TEST)
    GL.bind_vertex_array(0)
  end

  # Binds the target (*target*) or the frame and their drawing area.
  private def bind(target : Bool) : Nil
    GL.bind_framebuffer(GL::FRAMEBUFFER, target ? @target : @frame.not_nil!.id)
    @off = target ? @origin : {0, 0}
    GL.viewport(@off[0], @off[1], @w, @h)
  end

  # Hands the cell backgrounds and the sprite quads to the GPU.
  private def upload_cells(scene : Scene) : Nil
    bg = scene.bg
    GL.bind_buffer(GL::SHADER_STORAGE_BUFFER, @bg_buf)
    GL.buffer_data(GL::SHADER_STORAGE_BUFFER, Math.max(bg.bytesize, 4), bg.to_unsafe.as(Void*), GL::STREAM_DRAW)
    @upload.clear
    @shifted_quads.clear
    shifts = scene.shifts
    scene.nrows.times do |y|
      row = scene.rows[y]
      if shifts.empty?
        @upload.concat(row)
      else
        row.each { |q| @upload << q unless shifts.any? { |sh| moves?(sh, scene, q.left, y) } }
      end
    end
    @plain = @upload.size
    shifts.each do |sh|
      at = @upload.size
      (sh.top..sh.bottom).each do |y|
        scene.rows[y].each { |q| @upload << q.moved(sh.dx, sh.dy) if moves?(sh, scene, q.left, y) }
      end
      (sh.edge_top..sh.edge_bottom).each { |y| scene.rows[y].each { |q| @upload << q.moved(sh.ex, sh.ey) } }
      @shifted_quads << {sh.rect(scene.cw, scene.ch, scene.border), at, @upload.size - at}
    end
    return if @upload.empty?
    GL.bind_buffer(GL::ARRAY_BUFFER, @quad_buf)
    GL.buffer_data(GL::ARRAY_BUFFER, @upload.size * sizeof(Quad), @upload.to_unsafe.as(Void*), GL::STREAM_DRAW)
  end

  # Hands Slug's glyphs and new atlas contents to the GPU.
  private def upload_text(scene : Scene) : Nil
    check { @shared.slug.sync(Outlines.atlas) }
    return unless scene.changed?
    scene.changed = false
    @text.clear
    @text_rows.clear
    @clipped.clear
    @shifted_text.clear
    shifts = scene.shifts
    scene.nrows.times do |y|
      @text_rows << @text.size
      row = scene.text[y]
      if shifts.empty?
        @text.concat(row)
      else
        row.each { |t| @text << t unless shifts.any? { |sh| moves?(sh, scene, Scene.span(t)[0], y) } }
      end
    end
    @text_rows << @text.size
    cw, ch, border = scene.cw, scene.ch, scene.border
    scene.nrows.times do |y|
      row = scene.clipped[y]
      next if row.empty?
      band = Rect.new(0, border[1] + y * ch, @w, ch)
      spans = scene.clip_x[y]
      i = 0
      while i < row.size
        span = spans[i]
        at = @text.size
        while i < row.size && spans[i] == span
          t = row[i]
          @text << t unless shifts.any? { |sh| moves?(sh, scene, Scene.span(t)[0], y) }
          i += 1
        end
        next unless @text.size > at
        rect = band
        unless span == {Int32::MIN, Int32::MAX}
          x0 = border[0] + span[0].clamp(0, @w)
          rect = Rect.new(x0, band.y, Math.max(border[0] + span[1].clamp(0, @w) - x0, 0), band.h)
        end
        @clipped << {rect, at, @text.size - at}
      end
      shifts.each do |sh|
        at = @text.size
        row.each { |t| @text << Scene.moved(t, sh.dx, sh.dy) if moves?(sh, scene, Scene.span(t)[0], y) }
        next unless @text.size > at
        moved = Rect.new(band.x + sh.dx, band.y + sh.dy, band.w, band.h)
        @clipped << {moved.intersect(sh.rect(cw, ch, border)), at, @text.size - at}
      end
    end
    shifts.each do |sh|
      at = @text.size
      (sh.top..sh.bottom).each do |y|
        scene.text[y].each { |t| @text << Scene.moved(t, sh.dx, sh.dy) if moves?(sh, scene, Scene.span(t)[0], y) }
      end
      (sh.edge_top..sh.edge_bottom).each { |y| scene.text[y].each { |t| @text << Scene.moved(t, sh.ex, sh.ey) } }
      @shifted_text << {sh.rect(cw, ch, border), at, @text.size - at}
    end
    if batch = @text_batch
      check { @shared.slug.update_batch(batch, @text) }
    else
      @text_batch = check { @shared.slug.create_batch(@text) }
    end
  end

  # Whether drawing of grid row *y* starting at pixel *x* moves with *sh*.
  private def moves?(sh : Shift, scene : Scene, x : Number, y : Int32) : Bool
    sh.includes?((x.to_i32 // scene.cw).clamp(0, scene.cols - 1), y)
  end

  # Pixels from the grid's top left to clip space.
  private def project(border : {Int32, Int32}) : Nil
    w = @w.to_f32
    h = @h.to_f32
    @mvp[0] = 2_f32 / w
    @mvp[5] = -2_f32 / h
    @mvp[10] = 1_f32
    @mvp[12] = -1_f32 + 2_f32 * border[0] / w
    @mvp[13] = 1_f32 - 2_f32 * border[1] / h
    @mvp[15] = 1_f32
  end

  # Slug's glyphs in `@clip`: rows reaching it, then parts of taller text
  # under their row's scissor.
  private def draw_text(scene : Scene) : Nil
    return if @text.empty?
    border = scene.border[1]
    top = @clip.y - border
    bot = @clip.bottom - border
    first = last = -1
    scene.nrows.times do |y|
      y0, y1 = scene.extents[y]
      next unless y0 < bot && y1 > top
      first = y if first < 0
      last = y
    end
    if first >= 0
      start = @text_rows[first]
      draw_range(start, @text_rows[last + 1] - start)
    end
    clip = @clip
    {@clipped, @shifted_text}.each do |parts|
      parts.each do |(rect, at, count)|
        r = rect.intersect(clip)
        next if r.empty? || count == 0
        scissor(r)
        draw_range(at, count)
      end
    end
    scissor(clip)
  end

  private def draw_range(first : Int32, count : Int32) : Nil
    return if count == 0
    return unless batch = @text_batch
    check { @shared.slug.draw_batch_range(batch, first, count, @mvp, @w.to_f32, @h.to_f32) }
  end

  private def check(& : -> T) : T? forall T
    yield
  rescue ex : Error
    Log.error { "text: #{ex.message}: #{@shared.slug.error}" }
    nil
  end

  # Binds the final pass's program, the frame and their parameters.
  private def final_pass(invert : Bool, border : {Int32, Int32}) : Nil
    @shared.final.use(Shaders::Final.new(invert, @flip, @h))
    update_view(border)
    GL.bind_vertex_array(@vao_empty)
    GL.active_texture(GL::TEXTURE0)
    GL.bind_texture(GL::TEXTURE_2D, @frame.not_nil!.texture)
  end

  # The passes of the frame, cut to the scissor rectangle `@clip`.
  private def draw_layers(scene : Scene, views : Array(ImageView), glyphs : GlyphCache,
                          fills : Array(Fill), clear : {UInt32, Float64}, pad_extend : Bool) : Nil
    rgba, a = clear
    GL.clear_color(((rgba & 0xff) / 255.0 * a).to_f32, (((rgba >> 8) & 0xff) / 255.0 * a).to_f32,
      (((rgba >> 16) & 0xff) / 255.0 * a).to_f32, a.to_f32)
    GL.clear(GL::COLOR_BUFFER_BIT)

    draw_images(views, ImageLayer::BelowBackground)

    @shared.bg.use(Shaders::Bg.new({scene.cw, scene.ch}, {scene.cols, scene.nrows}, pad_extend, scene.shifts))
    GL.bind_vertex_array(@vao_empty)
    GL.draw_arrays(GL::TRIANGLES, 0, 3)

    draw_images(views, ImageLayer::BelowText)
    draw_images(views, ImageLayer::Placeholder)

    draw_text(scene)

    unless @upload.empty?
      @shared.text.use
      GL.bind_vertex_array(@vao_text)
      GL.active_texture(GL::TEXTURE0)
      GL.bind_texture(GL::TEXTURE_2D, glyphs.gray.texture)
      GL.active_texture(GL::TEXTURE0 + 1)
      GL.bind_texture(GL::TEXTURE_2D, glyphs.color.texture)
      GL.active_texture(GL::TEXTURE0)
      GL.draw_arrays_instanced(GL::TRIANGLE_STRIP, 0, 4, @plain) if @plain > 0
      @shifted_quads.each do |(rect, at, count)|
        r = rect.intersect(@clip)
        next if r.empty? || count == 0
        scissor(r)
        GL.draw_arrays_instanced_base_instance(GL::TRIANGLE_STRIP, 0, 4, count, at)
      end
      scissor(@clip)
    end

    draw_images(views, ImageLayer::AboveText)
    fills.each { |f| fill(f) }
  end

  private def scissor(r : Rect) : Nil
    GL.scissor(@off[0] + r.x, @off[1] + @h - r.bottom, r.w, r.h)
  end

  # Clears *f*, cut to `@clip`.
  private def fill(f : Fill) : Nil
    r = Rect.new(f.x, f.y, f.w, f.h).intersect(@clip)
    return if r.empty?
    scissor(r)
    rgba = f.rgba
    GL.clear_color((rgba & 0xff) / 255_f32, ((rgba >> 8) & 0xff) / 255_f32, ((rgba >> 16) & 0xff) / 255_f32, 1_f32)
    GL.clear(GL::COLOR_BUFFER_BIT)
    scissor(@clip)
  end

  def close : Nil
    @textures.close
    if batch = @text_batch
      @shared.slug.destroy_batch(batch)
    end
    GL.delete_buffers(1, pointerof(@quad_buf))
    GL.delete_buffers(1, pointerof(@bg_buf))
    GL.delete_vertex_arrays(1, pointerof(@vao_text))
    GL.delete_vertex_arrays(1, pointerof(@vao_empty))
    @frame.try(&.delete)
    @frame = nil
  end
end
