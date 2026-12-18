require "./gfx"
require "./damage"
require "./gpu/shared"
require "./chrome"

# Lays floating panes over what the target shows beneath them: rounded
# corners, the ring around them, a shadow and a blurred backdrop.
# Rectangles are in window device pixels from the top left.
class Tesserula::Render::Compositor
  # A float to lay over the target: the frame *texture* of its *area*,
  # corners of *radius*, the *ring* color at *ring_alpha* out to *frame*, a
  # *shadow* and a backdrop *blur* that far, *dim* at *dim_alpha* laid over
  # the frame, inverted colors.
  record Layer, texture : UInt32, area : Rect, frame : Rect, radius : Int32, shadow : Int32, blur : Int32,
    ring : UInt32, ring_alpha : Float64, dim : UInt32, dim_alpha : Float64, invert : Bool do
    # How far the shadow drops below the frame.
    def drop : Int32
      shadow // 4
    end

    # The pixels the layer sets.
    def region : Rect
      Rect.new(frame.x - shadow, frame.y - shadow + drop, frame.w + 2 * shadow, frame.h + 2 * shadow).union(frame)
    end

    # The pixels the layer reads.
    def back : Rect
      r = region
      Rect.new(r.x - blur, r.y - blur, r.w + 2 * blur, r.h + 2 * blur)
    end
  end

  # Most halvings of the backdrop a blur takes.
  MAX_LEVELS = 6

  @vao = 0_u32
  @target = 0_u32
  @w = 1
  @h = 1
  # What a layer's texture saw beneath it when last laid: the target's
  # *sharp* pixels of *back*, and them *blurred* by *blur*.
  private record Backdrop, back : Rect, blur : Int32, sharp : GL::Framebuffer,
    blurred : GL::Framebuffer?

  # The halvings of a backdrop being blurred, from the first.
  @levels = [] of GL::Framebuffer
  # Each layer's backdrop by its texture.
  @backdrops = {} of UInt32 => Backdrop

  def initialize(@shared : Shared)
    GL.gen_vertex_arrays(1, pointerof(@vao))
  end

  # Composites into *target* of *w* x *h* device pixels.
  def begin(target : UInt32, w : Int32, h : Int32) : Nil
    @target = target
    @w = w
    @h = h
  end

  # Whether *layer* can be laid with `#composite` and *again* over the
  # backdrop it saw last: the same area and blur.
  def kept?(layer : Layer) : Bool
    return false unless b = @backdrops[layer.texture]?
    b.back == layer.back.intersect(Rect.new(0, 0, @w, @h)) && b.blur == layer.blur
  end

  # Forgets the backdrops of textures not in *layers*.
  def keep(layers : Enumerable(Layer)) : Nil
    @backdrops.reject! do |texture, b|
      next false if layers.any? { |l| l.texture == texture }
      b.sharp.delete
      b.blurred.try(&.delete)
      true
    end
  end

  # Sets the pixels of *layer* in the target, which shows what lies beneath
  # it; *again* lays it over the backdrop it saw last (`#kept?`) instead.
  def composite(layer : Layer, again : Bool = false) : Nil
    bounds = Rect.new(0, 0, @w, @h)
    region = layer.region.intersect(bounds)
    back = layer.back.intersect(bounds)
    return if region.empty?
    GL.bind_vertex_array(@vao)
    GL.disable(GL::BLEND)
    GL.disable(GL::SCISSOR_TEST)
    kept = @backdrops[layer.texture]?
    unless again && kept
      sharp = capture(back, kept.try(&.sharp))
      blurred = blur(sharp, back.w, back.h, layer.blur, kept.try(&.blurred)) if layer.blur > 0
      kept = @backdrops[layer.texture] = Backdrop.new(back, layer.blur, sharp, blurred)
    end
    sharp = kept.sharp
    blurred = kept.blurred || sharp

    GL.bind_framebuffer(GL::FRAMEBUFFER, @target)
    GL.viewport(0, 0, @w, @h)
    GL.enable(GL::SCISSOR_TEST)
    GL.scissor(region.x, @h - region.bottom, region.w, region.h)
    gap = (layer.area.x - layer.frame.x).to_f32
    @shared.float.use(Shaders::Floating.new(
      gl_rect(layer.area), gl_rect(layer.frame),
      StaticArray[back.x.to_f32, (@h - back.bottom).to_f32],
      StaticArray[blurred.width.to_f32, blurred.height.to_f32],
      StaticArray[layer.radius.to_f32, layer.radius > 0 ? layer.radius + gap : 0_f32],
      StaticArray[layer.shadow.to_f32, layer.drop.to_f32],
      color(layer.ring, layer.ring_alpha), color(layer.dim, layer.dim_alpha), layer.invert))
    bind_texture(0, layer.texture)
    bind_texture(1, sharp.texture)
    bind_texture(2, blurred.texture)
    GL.active_texture(GL::TEXTURE0)
    GL.draw_arrays(GL::TRIANGLES, 0, 3)
    GL.disable(GL::SCISSOR_TEST)
    GL.bind_vertex_array(0)
  end

  def close : Nil
    @levels.each(&.delete)
    @levels.clear
    keep([] of Layer)
    GL.delete_vertex_arrays(1, pointerof(@vao))
  end

  # Copies *r* of the target into *fb*, grown to fit.
  private def capture(r : Rect, fb : GL::Framebuffer?) : GL::Framebuffer
    fb = fit(fb, r.w, r.h)
    GL.bind_framebuffer(GL::READ_FRAMEBUFFER, @target)
    GL.bind_framebuffer(GL::DRAW_FRAMEBUFFER, fb.id)
    y = @h - r.bottom
    GL.blit_framebuffer(r.x, y, r.right, y + r.h, 0, 0, r.w, r.h, GL::COLOR_BUFFER_BIT, GL::NEAREST)
    fb
  end

  # Blurs *sharp*'s *w* x *h* pixels about *radius* pixels far: halves
  # them, then doubles them back into *into*, grown to fit.
  private def blur(sharp : GL::Framebuffer, w : Int32, h : Int32, radius : Int32,
                   into : GL::Framebuffer?) : GL::Framebuffer
    n = (Math.log2(Math.max(radius, 2)).floor.to_i - 1).clamp(1, MAX_LEVELS)
    offset = Math.max(radius / (1 << (n + 1)), 1.0).to_f32
    sizes = [{w, h}]
    n.times { |i| sizes << {Math.max((sizes[i][0] + 1) // 2, 1), Math.max((sizes[i][1] + 1) // 2, 1)} }
    @shared.blur.program.use
    GL.active_texture(GL::TEXTURE0)
    (1..n).each { |i| blur_pass(offset, i == 1 ? sharp : level(i - 1, *sizes[i - 1]), sizes[i - 1], level(i, *sizes[i]), sizes[i], false) }
    out = fit(into, w, h)
    n.downto(1) do |i|
      dst = i == 1 ? out : level(i - 1, *sizes[i - 1])
      blur_pass(offset, level(i, *sizes[i]), sizes[i], dst, sizes[i - 1], true)
    end
    out
  end

  private def blur_pass(offset : Float32, src : GL::Framebuffer, used : {Int32, Int32},
                        dst : GL::Framebuffer, size : {Int32, Int32}, up : Bool) : Nil
    GL.bind_framebuffer(GL::FRAMEBUFFER, dst.id)
    GL.viewport(0, 0, size[0], size[1])
    GL.bind_texture(GL::TEXTURE_2D, src.texture)
    @shared.blur.update(Shaders::Blur.new(
      StaticArray[src.width.to_f32, src.height.to_f32], StaticArray[used[0].to_f32, used[1].to_f32],
      StaticArray[(used[0] / size[0]).to_f32, (used[1] / size[1]).to_f32], offset, up))
    GL.draw_arrays(GL::TRIANGLES, 0, 3)
  end

  # Halving *i* (from 1), at least *w* x *h*.
  private def level(i : Int32, w : Int32, h : Int32) : GL::Framebuffer
    fb = fit(@levels[i - 1]?, w, h)
    @levels << fb if i > @levels.size
    fb
  end

  # *fb* grown to at least *w* x *h*: sizes only grow, so floats of
  # different sizes share the textures.
  private def fit(fb : GL::Framebuffer?, w : Int32, h : Int32) : GL::Framebuffer
    return GL::Framebuffer.new(w, h) unless fb
    fb.resize(Math.max(fb.width, w), Math.max(fb.height, h)) if w > fb.width || h > fb.height
    fb
  end

  # *r* in GL window coordinates: x, y, width, height.
  private def gl_rect(r : Rect) : StaticArray(Float32, 4)
    StaticArray[r.x.to_f32, (@h - r.bottom).to_f32, r.w.to_f32, r.h.to_f32]
  end

  # *rgba* at opacity *alpha*, premultiplied.
  private def color(rgba : UInt32, alpha : Float64) : StaticArray(Float32, 4)
    r, g, b = Chrome.channels(rgba, alpha)
    StaticArray[r, g, b, alpha.to_f32]
  end

  private def bind_texture(unit : Int32, texture : UInt32) : Nil
    GL.active_texture(GL::TEXTURE0 + unit)
    GL.bind_texture(GL::TEXTURE_2D, texture)
  end
end
