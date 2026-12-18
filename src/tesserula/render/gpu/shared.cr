require "../gfx"
require "./shaders"
require "./pass"
require "../glyphs/glyph_cache"
require "../glyphs/outlines"

# What the renderers of one GL context share: the shader programs and a
# glyph cache per font collection and line thickness, counted by its
# users.
class Tesserula::Render::Shared
  getter bg : Pass(Shaders::Bg)
  getter text : GL::Program
  getter image : Pass(Shaders::Image)
  getter final : Pass(Shaders::Final)
  getter fill : Pass(Shaders::Fill)
  getter blur : Pass(Shaders::Blur)
  getter float : Pass(Shaders::Floating)
  getter yuv : Pass(Shaders::Yuv)
  # The drawing area of the bound framebuffer, for the passes of `GPU`.
  getter view : GL::UniformBuffer(Shaders::View)
  # The outline text renderer in this context: programs and the atlas's textures.
  getter slug : TextRenderer

  @caches = {} of {UInt64, Int32} => {GlyphCache, Int32}

  def initialize
    @bg = Pass(Shaders::Bg).new(Shaders::FULLSCREEN_VS, Shaders::BG_FS)
    @text = GL::Program.new(vertex: Shaders::TEXT_VS, fragment: Shaders::TEXT_FS)
    @image = Pass(Shaders::Image).new(Shaders::IMAGE_VS, Shaders::IMAGE_FS)
    @final = Pass(Shaders::Final).new(Shaders::FULLSCREEN_VS, Shaders::FINAL_FS)
    @fill = Pass(Shaders::Fill).new(Shaders::FULLSCREEN_VS, Shaders::FILL_FS)
    @blur = Pass(Shaders::Blur).new(Shaders::FULLSCREEN_VS, Shaders::BLUR_FS)
    @float = Pass(Shaders::Floating).new(Shaders::FULLSCREEN_VS, Shaders::FLOAT_FS)
    @yuv = Pass(Shaders::Yuv).new(Shaders::FULLSCREEN_VS, Shaders::YUV_FS)
    @view = GL::UniformBuffer(Shaders::View).new(Shaders::VIEW_BINDING)
    @slug = TextRenderer.new { |name| LibEGL.eglGetProcAddress(name) }
  end

  # :nodoc:
  # The glyph cache of *fonts* drawn with lines *line* pixels thick; give
  # it back with `#release`.
  def cache(fonts : Font::Collection, line : Int32) : GlyphCache
    key = {fonts.object_id, line}
    if entry = @caches[key]?
      @caches[key] = {entry[0], entry[1] + 1}
      entry[0]
    else
      cache = GlyphCache.new(fonts, line)
      @caches[key] = {cache, 1}
      cache
    end
  end

  def release(cache : GlyphCache) : Nil
    @caches.each do |key, (c, users)|
      next unless c.same?(cache)
      if users > 1
        @caches[key] = {c, users - 1}
      else
        c.close
        @caches.delete(key)
      end
      return
    end
  end

  def close : Nil
    @caches.each_value { |(c, _)| c.close }
    @caches.clear
    @slug.close
    @text.delete
    @view.delete
    {@bg, @image, @final, @fill, @blur, @float, @yuv}.each(&.delete)
  end
end
