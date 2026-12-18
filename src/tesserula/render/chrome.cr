require "./gfx"
require "./damage"
require "./gpu/shared"

# What a window draws around and over its panes, straight into the
# target: fills between them and translucent overlays. Rectangles are in
# window device pixels from the top left.
class Tesserula::Render::Chrome
  @vao = 0_u32
  @target = 0_u32
  @w = 1
  @h = 1

  def initialize(@shared : Shared)
    GL.gen_vertex_arrays(1, pointerof(@vao))
  end

  # Starts drawing into *target* of *w* x *h* device pixels; panes may
  # draw between the calls until `#finish`.
  def begin(target : UInt32, w : Int32, h : Int32) : Nil
    @target = target
    @w = w
    @h = h
  end

  # Sets *rects* to *rgba* at opacity *alpha*.
  def fill(rects : Array(Rect), rgba : UInt32, alpha : Float64) : Nil
    return if rects.empty?
    bind
    GL.disable(GL::BLEND)
    r, g, b = Chrome.channels(rgba, alpha)
    GL.clear_color(r, g, b, alpha.to_f32)
    rects.each do |rect|
      next unless scissor(rect)
      GL.clear(GL::COLOR_BUFFER_BIT)
    end
  end

  # Blends *rgba* at opacity *alpha* over *rects*.
  def blend(rects : Array(Rect), rgba : UInt32, alpha : Float64) : Nil
    return if rects.empty? || alpha <= 0
    bind
    GL.enable(GL::BLEND)
    GL.blend_func(GL::ONE, GL::ONE_MINUS_SRC_ALPHA)
    r, g, b = Chrome.channels(rgba, alpha)
    @shared.fill.use(Shaders::Fill.new(StaticArray[r, g, b, alpha.to_f32]))
    GL.bind_vertex_array(@vao)
    rects.each do |rect|
      next unless scissor(rect)
      GL.draw_arrays(GL::TRIANGLES, 0, 3)
    end
  end

  # Ends drawing.
  def finish : Nil
    GL.disable(GL::SCISSOR_TEST)
    GL.disable(GL::BLEND)
    GL.bind_vertex_array(0)
  end

  def close : Nil
    GL.delete_vertex_arrays(1, pointerof(@vao))
  end

  # The premultiplied red, green and blue of *rgba* at *alpha*.
  protected def self.channels(rgba : UInt32, alpha : Float64) : {Float32, Float32, Float32}
    {((rgba & 0xff) / 255.0 * alpha).to_f32, (((rgba >> 8) & 0xff) / 255.0 * alpha).to_f32,
     (((rgba >> 16) & 0xff) / 255.0 * alpha).to_f32}
  end

  # Panes leave their own framebuffer, viewport and scissor state.
  private def bind : Nil
    GL.bind_framebuffer(GL::FRAMEBUFFER, @target)
    GL.viewport(0, 0, @w, @h)
    GL.enable(GL::SCISSOR_TEST)
  end

  private def scissor(r : Rect) : Bool
    r = r.intersect(Rect.new(0, 0, @w, @h))
    return false if r.empty?
    GL.scissor(r.x, @h - r.bottom, r.w, r.h)
    true
  end
end
