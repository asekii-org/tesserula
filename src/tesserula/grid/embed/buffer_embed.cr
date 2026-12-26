module Tesserula::Grid
  # Returns an embed that draws into dma-bufs of its own GL context and
  # hands them to the host to show, for hosts that composite textures
  # (GTK's `GdkDmabufTexture`, Wayland subsurfaces, other GPU toolkits).
  #
  # The embed keeps a few buffers; one handed out with `#on_frame` is not
  # drawn into until the host gives it back with `#recycle`. With every
  # buffer out it waits, and draws once one comes back.
  #
  # ```
  # embed = Tesserula::Grid::BufferEmbed.new(surface)
  # embed.on_wake { schedule { embed.update } }
  # embed.on_frame { |frame| show(frame) } # later: embed.recycle(frame)
  # embed.resize(width, height)
  # ```
  #
  # A host that shows layers apart (`Surface#detachable`) gets their places
  # with `#on_apart` and a frame of each one's own, besides the surface's.
  class BufferEmbed < Embed
    # Returns a layer the host shows apart from the surface: *detach* is
    # how, *place* the pixels it covers on the surface (its shadow
    # included, possibly past the edges), *anchor* the pixels of
    # `Layer#anchor` and *blur* true when what shows through it is to be
    # blurred.
    record Apart, layer : Layer, detach : Detach, place : Rect, anchor : Rect?, blur : Bool

    # Returns a plane of a buffer: its dma-buf file descriptor, owned by
    # the embed, the byte offset of its first pixel and its row stride.
    record Plane, fd : Int32, offset : UInt32, stride : UInt32

    # Returns a drawn buffer: RGBA pixels with premultiplied alpha, top row
    # first, in the DRM format *fourcc* with *modifier*, and the
    # rectangles that changed since the frame the same buffer showed last
    # (nil: all).
    #
    # Its descriptors stay valid until the embed gets it back with
    # `BufferEmbed#recycle` and draws a frame of another size, or closes.
    class Frame
      getter width : Int32
      getter height : Int32
      getter fourcc : UInt32
      getter modifier : UInt64
      getter planes : Array(Plane)
      getter damage : Array(Rect)?
      # Returns the layer shown apart that the frame draws (`#on_apart`),
      # its place's size; nil for the surface.
      getter layer : Layer?

      # :nodoc:
      getter buffer : Buffer

      # :nodoc:
      def initialize(@buffer : Buffer, @damage : Array(Rect)?, @layer : Layer? = nil)
        @width = @buffer.width
        @height = @buffer.height
        @fourcc = @buffer.dmabuf.fourcc
        @modifier = @buffer.dmabuf.modifier
        @planes = @buffer.dmabuf.planes.map { |p| Plane.new(p.fd, p.offset, p.stride) }
      end
    end

    # :nodoc:
    # A texture exported as a dma-buf and the framebuffer that draws it.
    class Buffer
      @@made = Atomic(UInt64).new(0_u64)

      # A number no other buffer of the process has, to tell them apart.
      getter id : UInt64 = @@made.add(1_u64) &+ 1
      getter width : Int32
      getter height : Int32
      getter texture = 0_u32
      getter framebuffer = 0_u32
      getter image : Render::LibEGL::Image
      getter dmabuf : Render::Dmabuf
      # Frames since this buffer was drawn: 0 never.
      property age = 0
      property? held = false

      # The texture is exported before the framebuffer is attached:
      # drivers (iris) otherwise give a buffer the compositor cannot read.
      def initialize(egl : Render::EGL, @width : Int32, @height : Int32)
        GL.gen_textures(1, pointerof(@texture))
        GL.bind_texture(GL::TEXTURE_2D, @texture)
        GL.tex_image2d(GL::TEXTURE_2D, 0, GL::RGBA8, @width, @height, 0, GL::RGBA, GL::UNSIGNED_BYTE, nil)
        GL.tex_parameteri(GL::TEXTURE_2D, GL::TEXTURE_MIN_FILTER, GL::NEAREST)
        GL.tex_parameteri(GL::TEXTURE_2D, GL::TEXTURE_MAG_FILTER, GL::NEAREST)
        @image, @dmabuf = Buffer.export(egl, @texture)
        GL.gen_framebuffers(1, pointerof(@framebuffer))
        GL.bind_framebuffer(GL::FRAMEBUFFER, @framebuffer)
        GL.framebuffer_texture2d(GL::FRAMEBUFFER, GL::COLOR_ATTACHMENT0, GL::TEXTURE_2D, @texture, 0)
        status = GL.check_framebuffer_status(GL::FRAMEBUFFER)
        unless status == GL::FRAMEBUFFER_COMPLETE
          free(egl)
          raise Error.new("framebuffer incomplete (0x#{status.to_s(16)})")
        end
      end

      protected def self.export(egl : Render::EGL, texture : UInt32) : {Render::LibEGL::Image, Render::Dmabuf}
        egl.export(texture)
      rescue ex
        GL.delete_textures(1, pointerof(texture))
        raise Error.new("dma-buf export failed: #{ex.message}", ex)
      end

      def free(egl : Render::EGL) : Nil
        GL.delete_framebuffers(1, pointerof(@framebuffer)) if @framebuffer != 0
        egl.destroy(@image)
        GL.delete_textures(1, pointerof(@texture))
        @dmabuf.close
        @framebuffer = @texture = 0_u32
      end
    end

    private alias GL = Render::GL

    # Returns how many buffers the embed keeps at most.
    getter buffers : Int32

    @egl : Render::EGL
    @pool = [] of Buffer
    @lock = Mutex.new
    @frame_block : Proc(Frame, Nil)? = nil
    @closed = false
    # The frame is drawn here, rows bottom first as OpenGL draws, then
    # copied into a buffer top row first; frames since it was drawn.
    @canvas : GL::Framebuffer? = nil
    @canvas_age = 0
    # Whether the next frame is due even if the surface looks as it did.
    @redraw = false
    @apart_block : Proc(Array(Apart), Nil)? = nil
    # The layers shown apart as `#on_apart` last told.
    @places = [] of Apart
    @outputs = {} of Layer => Output
    # Buffers of layers no longer shown apart, freed once given back.
    @retired = [] of Buffer

    # The buffers and canvas of a layer shown apart.
    private class Output
      getter pool = [] of Buffer
      property canvas : GL::Framebuffer? = nil
      # Whether the layer changed since its last frame.
      property? stale = true
    end

    # Makes an embed for *surface* drawn in *font*, the cells *padding*
    # pixels from the edges, with up to *buffers* buffers (2 or more).
    #
    # Raises `Error` when there is no OpenGL 4.3 core context, dma-buf
    # export or font.
    def initialize(surface : Surface, font : Font = Font.new, padding : Int32 = 4, @buffers : Int32 = 3)
      raise ArgumentError.new("need 2 buffers or more") if @buffers < 2
      @egl = BufferEmbed.egl
      @egl.make_current
      GL.load { |name| Render::LibEGL.eglGetProcAddress(name).as(Void*) } unless GL.loaded?
      super(surface, font, padding)
    end

    # Calls *block* with each frame drawn, on the thread calling
    # `#update`.
    def on_frame(&block : Frame ->) : Nil
      @frame_block = block
    end

    # Calls *block* with the layers shown apart, bottom first, each time
    # they or their places change, on the thread calling `#update` and
    # before the frames that draw them. A layer missing from the list is
    # no longer shown apart.
    def on_apart(&block : Array(Apart) ->) : Nil
      @apart_block = block
    end

    # Runs due timers and, when the surface changed and a buffer is free,
    # draws a frame and passes it to the `#on_frame` block, with a frame
    # for each layer shown apart that changed. A change only to those
    # layers draws no frame of the surface.
    def update : Nil
      return if @closed
      frames = [] of Frame
      places = nil
      @egl.make_current
      @surface.synchronize do
        @lock.synchronize { free_retired }
        buf = acquire(@pool, @width, @height, @buffers)
        @starved = buf.nil?
        unless buf
          @surface.run_timers
          next
        end
        canvas = canvas()
        next unless frame(canvas.id, @canvas_age)
        @canvas_age = 1
        next unless renderer = @renderer
        places = places(renderer)
        draw_apart(renderer, frames)
        latest = renderer.changed(1)
        if latest && latest.empty? && !@redraw
          # The surface looks as it did: no frame, but the buffers age.
          @lock.synchronize { @pool.each { |b| b.age += 1 if b.age > 0 } }
        else
          rects = @redraw ? nil : renderer.changed(buf.age)
          @redraw = false
          blit(canvas, buf, rects)
          @lock.synchronize do
            @pool.each { |b| b.age += 1 if b.age > 0 && !b.same?(buf) }
            buf.age = 1
            buf.held = true
          end
          frames << Frame.new(buf, Embed.rects(rects))
        end
        GL.finish unless frames.empty?
      end
      places.try { |list| @apart_block.try &.call(list) }
      frames.each { |f| @frame_block.try &.call(f) }
    end

    # Draws everything again at the next `#update`, for a host whose
    # window lost its picture, such as a dock shown again.
    def redraw : Nil
      @surface.synchronize do
        @canvas_age = 0
        @redraw = true
        @surface.invalidate
      end
    end

    # Gives *frame*'s buffer back to draw into; any thread may call it.
    def recycle(frame : Frame) : Nil
      @lock.synchronize { frame.buffer.held = false }
      @waker.try &.call
    end

    # Returns *frame*'s pixels as straight (not premultiplied) RGBA rows, top
    # row first, for hosts that cannot show its planes. Call it before
    # `#recycle`.
    def pixels(frame : Frame) : Bytes
      @egl.make_current
      bytes = GL.read_rgba(frame.width, frame.height, frame.buffer.framebuffer, unpremultiply: true)
      # The buffer is top row first already; `read_rgba` flipped it.
      stride = frame.width * 4
      row = Bytes.new(stride)
      (frame.height // 2).times do |y|
        top = bytes[y * stride, stride]
        bottom = bytes[(frame.height - 1 - y) * stride, stride]
        row.copy_from(top)
        top.copy_from(bottom)
        bottom.copy_from(row)
      end
      bytes
    end

    def close : Nil
      return if @closed
      @closed = true
      @egl.make_current
      @surface.synchronize do
        @lock.synchronize do
          @pool.each &.free(@egl)
          @pool.clear
          @outputs.each_value { |o| o.pool.each &.free(@egl) }
          @retired.each &.free(@egl)
          @retired.clear
        end
        @outputs.each_value { |o| o.canvas.try &.delete }
        @outputs.clear
        @canvas.try &.delete
        @canvas = nil
        close_renderer
        close_fonts
      end
      @egl.close
    end

    protected def self.egl : Render::EGL
      Render::EGL.new
    rescue ex : Render::EGL::Error
      raise Error.new(ex.message, ex)
    end

    # The framebuffer frames are drawn into, of the current size.
    private def canvas : GL::Framebuffer
      if c = @canvas
        unless c.width == @width && c.height == @height
          c.resize(@width, @height)
          @canvas_age = 0
        end
        c
      else
        @canvas_age = 0
        @canvas = GL::Framebuffer.new(@width, @height, GL::NEAREST)
      end
    end

    # Copies *rects* (nil: all) of *canvas* into *buf*, upside down.
    private def blit(canvas : GL::Framebuffer, buf : Buffer, rects : Array(Render::Rect)?) : Nil
      h = buf.height
      GL.bind_framebuffer(GL::READ_FRAMEBUFFER, canvas.id)
      GL.bind_framebuffer(GL::DRAW_FRAMEBUFFER, buf.framebuffer)
      GL.disable(GL::SCISSOR_TEST)
      (rects || [Render::Rect.new(0, 0, buf.width, h)]).each do |r|
        GL.blit_framebuffer(r.x, h - r.bottom, r.right, h - r.y, r.x, r.bottom, r.right, r.y,
          GL::COLOR_BUFFER_BIT, GL::NEAREST)
      end
      GL.bind_framebuffer(GL::FRAMEBUFFER, 0)
    end

    # A free buffer of *pool* of *width* x *height*: buffers of other sizes
    # that are not held go, a new one is made while there are fewer than
    # *most*.
    private def acquire(pool : Array(Buffer), width : Int32, height : Int32, most : Int32) : Buffer?
      @lock.synchronize do
        pool.reject! do |b|
          stale = b.width != width || b.height != height
          b.free(@egl) if stale && !b.held?
          stale && !b.held?
        end
        if free = pool.select { |b| !b.held? && b.width == width && b.height == height }.min_by? { |b| b.age == 0 ? Int32::MAX : b.age }
          return free
        end
        return if width <= 0 || height <= 0
        return if pool.count { |b| b.width == width && b.height == height } >= most
        buf = Buffer.new(@egl, width, height)
        pool << buf
        buf
      end
    end

    # Matches the outputs to the layers *renderer* shows apart; returns
    # their places when they changed.
    private def places(renderer : Renderer) : Array(Apart)?
      list = renderer.apart.map do |a|
        Apart.new(a.layer, a.detach, rect(a.place), a.anchor.try { |r| rect(r) }, a.layer.blur > 0)
      end
      @outputs.reject! do |l, o|
        next false if list.any?(&.layer.same?(l))
        o.canvas.try &.delete
        @lock.synchronize { o.pool.each { |b| b.held? ? @retired << b : b.free(@egl) } }
        true
      end
      list.each { |a| @outputs[a.layer] ||= Output.new }
      return if list == @places
      @places = list
    end

    # Draws each layer shown apart that changed into a buffer of its own,
    # adding its frame to *frames*; one without a free buffer waits.
    private def draw_apart(renderer : Renderer, frames : Array(Frame)) : Nil
      renderer.apart.each do |a|
        next unless o = @outputs[a.layer]?
        o.stale = true if a.fresh
        next unless o.stale?
        next unless buf = acquire(o.pool, a.place.w, a.place.h, 2)
        canvas = o.canvas
        if canvas.nil?
          canvas = o.canvas = GL::Framebuffer.new(a.place.w, a.place.h, GL::NEAREST)
        elsif canvas.width != a.place.w || canvas.height != a.place.h
          canvas.resize(a.place.w, a.place.h)
        end
        renderer.draw_apart(a, canvas.id)
        blit(canvas, buf, nil)
        @lock.synchronize { buf.held = true }
        o.stale = false
        frames << Frame.new(buf, nil, a.layer)
      end
    end

    # Frees the retired buffers given back; call it holding `@lock`.
    private def free_retired : Nil
      @retired.reject! do |b|
        next false if b.held?
        b.free(@egl)
        true
      end
    end

    private def rect(r : Render::Rect) : Rect
      Rect.new(r.x, r.y, r.w, r.h)
    end
  end
end
