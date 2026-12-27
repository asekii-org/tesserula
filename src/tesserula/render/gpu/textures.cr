require "../gfx"

# The textures of image views (RGBA8, clamped to the edge, mipmapped):
# one per image and source rectangle, so filtering does not blend in
# pixels around a part of an image.
class Tesserula::Render::Textures
  private class Texture
    getter id : UInt32
    property bytes : Int64
    property used = 0_u64
    property version : UInt64
    property pixelated : Bool
    # Whether the texture shares the memory of a dma-buf or is drawn by
    # GL; the pixel path never refreshes such a texture.
    property? imported = false
    # Where GL draws a painted image, before it is copied into `id`.
    property target : GL::Framebuffer?

    def initialize(@id, @bytes, @version, @pixelated)
    end
  end

  @textures = {} of {UInt64, Int32, Int32, Int32, Int32} => Texture
  @bytes = 0_i64
  @frame = 0_u64
  # Framebuffers to copy parts of imported textures with.
  @blit = StaticArray(UInt32, 2).new(0_u32)
  # Textures the planes of a YUV dma-buf are imported into, and the
  # vertex array of the conversion pass.
  @planes = StaticArray(UInt32, 2).new(0_u32)
  # Which of the names in `YUV` the driver takes for chroma planes.
  @chroma = 0
  @vao = 0_u32

  def next_frame : Nil
    @frame += 1
  end

  def id(v : ImageView) : UInt32
    img = v.image
    whole = v.src_x == 0 && v.src_y == 0 && v.src_w == img.width && v.src_h == img.height
    return imported(img, whole, v.src_x, v.src_y, v.src_w, v.src_h).id if img.dmabuf?
    if img.painted?
      t = painted(img)
      return (whole ? t : part(img, t, v.src_x, v.src_y, v.src_w, v.src_h)).id
    end
    key = whole ? {img.serial, 0, 0, 0, 0} : {img.serial, v.src_x, v.src_y, v.src_w, v.src_h}
    if (t = @textures[key]?) && t.imported?
      free(t)
      @textures.delete(key)
      t = nil
    end
    if t
      refresh(t, img, v.src_x, v.src_y, v.src_w, v.src_h) unless t.version == img.version
    else
      t = @textures[key] = upload(img, v.src_x, v.src_y, v.src_w, v.src_h)
    end
    t.used = @frame
    t.id
  end

  # Frees the textures of images the block (given the image serial)
  # says are gone, then the least recently drawn ones beyond *limit*
  # bytes, never one drawn in this frame.
  def trim(limit : Int64, & : UInt64 -> Bool) : Nil
    return if @textures.empty?
    @textures.reject! do |key, t|
      next false if yield key[0]
      free(t)
      true
    end
    return if @bytes <= limit
    @textures.to_a.sort_by!(&.[1].used).each do |key, t|
      break if @bytes <= limit || t.used == @frame
      free(t)
      @textures.delete(key)
    end
  end

  # Draws the pictures among *views* that are drawn on the GPU: lets the
  # painters of painted images draw what changed, and converts YUV
  # dma-bufs to RGB. Call before the frame binds its framebuffer and state.
  def prepare(views : Array(ImageView), shared : Shared) : Nil
    views.each do |v|
      img = v.image
      if img.painted?
        painted(img)
      elsif img.dmabuf?
        convert(img, shared)
      end
    end
  end

  def close : Nil
    @textures.each_value { |t| free(t) }
    @textures.clear
    GL.delete_framebuffers(2, @blit.to_unsafe) unless @blit[0] == 0
    GL.delete_textures(2, @planes.to_unsafe) unless @planes[0] == 0
    GL.delete_vertex_arrays(1, pointerof(@vao)) unless @vao == 0
  end

  private def self.code(s : String) : UInt32
    b = s.to_slice
    b[0].to_u32 | b[1].to_u32 << 8 | b[2].to_u32 << 16 | b[3].to_u32 << 24
  end

  # The YUV formats converted on the GPU: the format to import the luma
  # plane as, those to try for the chroma plane, and the scale of the
  # sampled values. NVIDIA's driver takes two-channel planes only under the
  # RG names, Mesa's only under the GR ones; both sample the same bytes.
  private YUV = {
    code("NV12") => {code("R8  "), {code("GR88"), code("RG88")}, 1.0},
    code("P010") => {code("R16 "), {code("GR32"), code("RG32")}, 65535.0 / 65472.0},
  }

  # Converts the YUV dma-buf *img* shows into its texture, when it is one
  # and changed since; other dma-bufs are left to `#imported`.
  private def convert(img : Image, shared : Shared) : Nil
    key = {img.serial, 0, 0, 0, 0}
    img.read_dmabuf do |buf, ver|
      t = @textures[key]?
      unless yuv = YUV[buf.fourcc]?
        if t && t.target
          free(t)
          @textures.delete(key)
        end
        next
      end
      w, h = img.width, img.height
      unless t && t.target
        if t
          free(t)
          @textures.delete(key)
        end
        tex = 0_u32
        GL.gen_textures(1, pointerof(tex))
        t = @textures[key] = Texture.new(tex, 0_i64, 0_u64, img.pixelated?)
        t.imported = true
        t.target = GL::Framebuffer.new(w, h, GL::NEAREST)
        allocate(t, w, h)
      end
      t.used = @frame
      next if t.version == ver
      target = t.target.not_nil!
      if target.width != w || target.height != h
        target.resize(w, h)
        allocate(t, w, h)
      end
      begin
        raise EGL::Error.new("EGL: YUV dma-buf with #{buf.planes.size} planes") unless buf.planes.size == 2
        luma, chroma, scale = yuv
        GL.gen_textures(2, @planes.to_unsafe) if @planes[0] == 0
        GL.gen_vertex_arrays(1, pointerof(@vao)) if @vao == 0
        GL.active_texture(GL::TEXTURE0)
        GL.bind_texture(GL::TEXTURE_2D, @planes[0])
        EGL.attach(Dmabuf.new(luma, buf.modifier, [buf.planes[0]]), w, h)
        plane_filter(GL::NEAREST)
        GL.active_texture(GL::TEXTURE1)
        GL.bind_texture(GL::TEXTURE_2D, @planes[1])
        attach_chroma(chroma, buf, (w + 1) // 2, (h + 1) // 2)
        plane_filter(GL::LINEAR)
        target.bind
        {GL::SCISSOR_TEST, GL::BLEND, GL::DEPTH_TEST, GL::STENCIL_TEST, GL::CULL_FACE, GL::FRAMEBUFFER_SRGB}.each { |cap| GL.disable(cap) }
        shared.yuv.use(Shaders::Yuv.new(buf.matrix, buf.full_range, scale, w, h))
        GL.bind_vertex_array(@vao)
        GL.draw_arrays(GL::TRIANGLES, 0, 3)
        img.error = nil
      rescue ex : EGL::Error
        img.error = ex.message
      end
      reset
      copy(target.texture, t.id, 0, 0, w, h)
      GL.bind_texture(GL::TEXTURE_2D, t.id)
      t.pixelated = img.pixelated?
      filter(t.pixelated)
      GL.generate_mipmap(GL::TEXTURE_2D) unless t.pixelated
      t.version = ver
    end
  end

  # Attaches the chroma plane of *buf* under the name the driver takes,
  # starting with the one that worked last.
  private def attach_chroma(names : {UInt32, UInt32}, buf : Dmabuf, w : Int32, h : Int32) : Nil
    planes = [buf.planes[1]]
    begin
      EGL.attach(Dmabuf.new(names[@chroma], buf.modifier, planes), w, h)
    rescue EGL::Error
      EGL.attach(Dmabuf.new(names[1 - @chroma], buf.modifier, planes), w, h)
      @chroma = 1 - @chroma
    end
  end

  private def plane_filter(filter : UInt32) : Nil
    GL.tex_parameteri(GL::TEXTURE_2D, GL::TEXTURE_MIN_FILTER, filter)
    GL.tex_parameteri(GL::TEXTURE_2D, GL::TEXTURE_MAG_FILTER, filter)
    GL.tex_parameteri(GL::TEXTURE_2D, GL::TEXTURE_WRAP_S, GL::CLAMP_TO_EDGE)
    GL.tex_parameteri(GL::TEXTURE_2D, GL::TEXTURE_WRAP_T, GL::CLAMP_TO_EDGE)
  end

  # The texture of an image that shows a dma-buf: the whole one shares
  # its memory; a part is copied out of it, since sampling the whole one
  # would blend in the pixels around the part.
  private def imported(img : Image, whole : Bool, x : Int32, y : Int32, w : Int32, h : Int32) : Texture
    key = {img.serial, 0, 0, 0, 0}
    t = @textures[key]?
    if t && t.target
      t.used = @frame
      return whole ? t : part(img, t, x, y, w, h)
    end
    if t && !t.imported?
      free(t)
      t = nil
    end
    unless t
      tex = 0_u32
      GL.gen_textures(1, pointerof(tex))
      t = @textures[key] = Texture.new(tex, 0_i64, 0_u64, img.pixelated?)
      t.imported = true
    end
    t.used = @frame
    unless t.version == img.version
      GL.bind_texture(GL::TEXTURE_2D, t.id)
      img.read_dmabuf do |buf, ver|
        t.version = ver
        begin
          EGL.attach(buf, img.width, img.height)
          img.error = nil
        rescue ex : EGL::Error
          img.error = ex.message
        end
      end
      GL.tex_parameteri(GL::TEXTURE_2D, GL::TEXTURE_WRAP_S, GL::CLAMP_TO_EDGE)
      GL.tex_parameteri(GL::TEXTURE_2D, GL::TEXTURE_WRAP_T, GL::CLAMP_TO_EDGE)
      t.pixelated = img.pixelated?
      filter(t.pixelated, false)
    end
    whole ? t : part(img, t, x, y, w, h)
  end

  # The texture of the part *x*, *y*, *w*, *h* of *img*, copied out of its
  # whole texture *t*, since sampling the whole one would blend in the
  # pixels around the part.
  private def part(img : Image, t : Texture, x : Int32, y : Int32, w : Int32, h : Int32) : Texture
    part_key = {img.serial, x, y, w, h}
    part = @textures[part_key]?
    unless part
      tex = 0_u32
      GL.gen_textures(1, pointerof(tex))
      GL.bind_texture(GL::TEXTURE_2D, tex)
      GL.tex_image2d(GL::TEXTURE_2D, 0, GL::RGBA8, w, h, 0, GL::RGBA, GL::UNSIGNED_BYTE, Pointer(Void).null)
      GL.tex_parameteri(GL::TEXTURE_2D, GL::TEXTURE_WRAP_S, GL::CLAMP_TO_EDGE)
      GL.tex_parameteri(GL::TEXTURE_2D, GL::TEXTURE_WRAP_T, GL::CLAMP_TO_EDGE)
      bytes = w.to_i64 * h * 4
      @bytes += bytes
      part = @textures[part_key] = Texture.new(tex, bytes, 0_u64, !img.pixelated?)
      part.imported = true
    end
    part.used = @frame
    unless part.version == t.version
      copy(t.id, part.id, x, y, w, h)
      part.version = t.version
      GL.bind_texture(GL::TEXTURE_2D, part.id)
      unless part.pixelated == img.pixelated?
        part.pixelated = img.pixelated?
        filter(part.pixelated)
      end
      GL.generate_mipmap(GL::TEXTURE_2D) unless part.pixelated
    end
    part
  end

  # The texture of a painted image: the painter draws into a framebuffer
  # (bottom row first), copied upside down into a texture laid out like
  # the uploaded ones (top row first) when the image changed.
  private def painted(img : Image) : Texture
    key = {img.serial, 0, 0, 0, 0}
    w, h = img.width, img.height
    t = @textures[key]?
    unless t
      tex = 0_u32
      GL.gen_textures(1, pointerof(tex))
      t = @textures[key] = Texture.new(tex, 0_i64, 0_u64, img.pixelated?)
      t.imported = true
      t.target = GL::Framebuffer.new(w, h, GL::NEAREST)
      allocate(t, w, h)
    end
    t.used = @frame
    return t if t.version == img.version
    target = t.target.not_nil!
    if target.width != w || target.height != h
      target.resize(w, h)
      allocate(t, w, h)
    end
    target.bind
    {GL::SCISSOR_TEST, GL::BLEND, GL::DEPTH_TEST, GL::STENCIL_TEST, GL::CULL_FACE, GL::FRAMEBUFFER_SRGB}.each { |cap| GL.disable(cap) }
    t.version = img.paint(target.id)
    reset
    copy(target.texture, t.id, 0, 0, w, h, flip: true)
    GL.bind_texture(GL::TEXTURE_2D, t.id)
    t.pixelated = img.pixelated?
    filter(t.pixelated)
    GL.generate_mipmap(GL::TEXTURE_2D) unless t.pixelated
    t
  end

  # Gives the texture of *t* room for *w* x *h* pixels.
  private def allocate(t : Texture, w : Int32, h : Int32) : Nil
    GL.bind_texture(GL::TEXTURE_2D, t.id)
    GL.tex_image2d(GL::TEXTURE_2D, 0, GL::RGBA8, w, h, 0, GL::RGBA, GL::UNSIGNED_BYTE, Pointer(Void).null)
    GL.tex_parameteri(GL::TEXTURE_2D, GL::TEXTURE_WRAP_S, GL::CLAMP_TO_EDGE)
    GL.tex_parameteri(GL::TEXTURE_2D, GL::TEXTURE_WRAP_T, GL::CLAMP_TO_EDGE)
    bytes = w.to_i64 * h * 8
    @bytes += bytes - t.bytes
    t.bytes = bytes
    t.version = 0_u64
  end

  # Puts back the GL state a painter may have changed that the renderer
  # relies on without setting it.
  private def reset : Nil
    GL.bind_framebuffer(GL::FRAMEBUFFER, 0)
    GL.use_program(0)
    GL.bind_vertex_array(0)
    GL.bind_buffer(GL::ARRAY_BUFFER, 0)
    GL.bind_buffer(GL::PIXEL_UNPACK_BUFFER, 0)
    GL.bind_buffer(GL::PIXEL_PACK_BUFFER, 0)
    GL.active_texture(GL::TEXTURE0)
    {GL::SCISSOR_TEST, GL::BLEND, GL::DEPTH_TEST, GL::STENCIL_TEST, GL::CULL_FACE, GL::FRAMEBUFFER_SRGB}.each { |cap| GL.disable(cap) }
    GL.color_mask(true, true, true, true)
    GL.blend_equation(GL::FUNC_ADD)
    GL.pixel_storei(GL::UNPACK_ALIGNMENT, 4)
    GL.pixel_storei(GL::UNPACK_ROW_LENGTH, 0)
  end

  # Copies the *w* x *h* pixels at *x*, *y* of texture *src* into *dst*,
  # converting the format and turning it upside down when *flip*; keeps
  # the bound framebuffers.
  private def copy(src : UInt32, dst : UInt32, x : Int32, y : Int32, w : Int32, h : Int32, flip : Bool = false) : Nil
    GL.gen_framebuffers(2, @blit.to_unsafe) if @blit[0] == 0
    read = draw = 0
    GL.get_integerv(GL::READ_FRAMEBUFFER_BINDING, pointerof(read))
    GL.get_integerv(GL::DRAW_FRAMEBUFFER_BINDING, pointerof(draw))
    GL.bind_framebuffer(GL::READ_FRAMEBUFFER, @blit[0])
    GL.framebuffer_texture2d(GL::READ_FRAMEBUFFER, GL::COLOR_ATTACHMENT0, GL::TEXTURE_2D, src, 0)
    GL.bind_framebuffer(GL::DRAW_FRAMEBUFFER, @blit[1])
    GL.framebuffer_texture2d(GL::DRAW_FRAMEBUFFER, GL::COLOR_ATTACHMENT0, GL::TEXTURE_2D, dst, 0)
    GL.blit_framebuffer(x, y, x + w, y + h, 0, flip ? h : 0, w, flip ? 0 : h, GL::COLOR_BUFFER_BIT, GL::NEAREST)
    GL.bind_framebuffer(GL::READ_FRAMEBUFFER, read)
    GL.bind_framebuffer(GL::DRAW_FRAMEBUFFER, draw)
  end

  private def upload(img : Image, x : Int32, y : Int32, w : Int32, h : Int32) : Texture
    tex = 0_u32
    GL.gen_textures(1, pointerof(tex))
    GL.bind_texture(GL::TEXTURE_2D, tex)
    GL.tex_parameteri(GL::TEXTURE_2D, GL::TEXTURE_WRAP_S, GL::CLAMP_TO_EDGE)
    GL.tex_parameteri(GL::TEXTURE_2D, GL::TEXTURE_WRAP_T, GL::CLAMP_TO_EDGE)
    filter(img.pixelated?)
    version = 0_u64
    img.read(0_u64) do |pixels, ver, _|
      version = ver
      unpack(img) do
        data = pixels.to_unsafe + (y * img.width + x) * 4
        GL.tex_image2d(GL::TEXTURE_2D, 0, GL::RGBA8, w, h, 0, GL::RGBA, GL::UNSIGNED_BYTE, data.as(Void*))
      end
    end
    GL.generate_mipmap(GL::TEXTURE_2D) unless img.pixelated?
    bytes = w.to_i64 * h * 4
    @bytes += bytes
    Texture.new(tex, bytes, version, img.pixelated?)
  end

  # Uploads the pixels of *img* changed since *t* was made, inside the
  # source rectangle *x*, *y*, *w*, *h*.
  private def refresh(t : Texture, img : Image, x : Int32, y : Int32, w : Int32, h : Int32) : Nil
    GL.bind_texture(GL::TEXTURE_2D, t.id)
    unless t.pixelated == img.pixelated?
      t.pixelated = img.pixelated?
      filter(t.pixelated)
    end
    img.read(t.version) do |pixels, ver, rect|
      t.version = ver
      rx, ry, rw, rh = rect || {x, y, w, h}
      x0 = Math.max(rx, x)
      y0 = Math.max(ry, y)
      x1 = Math.min(rx + rw, x + w)
      y1 = Math.min(ry + rh, y + h)
      if x0 < x1 && y0 < y1
        unpack(img) do
          data = pixels.to_unsafe + (y0 * img.width + x0) * 4
          GL.tex_sub_image2d(GL::TEXTURE_2D, 0, x0 - x, y0 - y, x1 - x0, y1 - y0, GL::RGBA, GL::UNSIGNED_BYTE, data.as(Void*))
        end
      end
    end
    GL.generate_mipmap(GL::TEXTURE_2D) unless t.pixelated
  end

  private def filter(pixelated : Bool, mipmaps : Bool = true) : Nil
    min = pixelated ? GL::NEAREST : (mipmaps ? GL::LINEAR_MIPMAP_LINEAR : GL::LINEAR)
    GL.tex_parameteri(GL::TEXTURE_2D, GL::TEXTURE_MIN_FILTER, min)
    GL.tex_parameteri(GL::TEXTURE_2D, GL::TEXTURE_MAG_FILTER, pixelated ? GL::NEAREST : GL::LINEAR)
  end

  private def unpack(img : Image, &) : Nil
    GL.pixel_storei(GL::UNPACK_ALIGNMENT, 1)
    GL.pixel_storei(GL::UNPACK_ROW_LENGTH, img.width)
    yield
    GL.pixel_storei(GL::UNPACK_ROW_LENGTH, 0)
  end

  private def free(t : Texture) : Nil
    id = t.id
    GL.delete_textures(1, pointerof(id))
    t.target.try &.delete
    @bytes -= t.bytes
  end
end
