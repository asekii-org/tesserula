require "gridutil/buffer_pool"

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
      getter buffer : ::GridUtil::Buffer

      # :nodoc:
      getter pool : ::GridUtil::BufferPool

      # :nodoc:
      def initialize(@pool, @buffer : ::GridUtil::Buffer, @damage : Array(Rect)?, @layer : Layer? = nil)
        @width = @buffer.width
        @height = @buffer.height
        @fourcc = @buffer.dmabuf.fourcc
        @modifier = @buffer.dmabuf.modifier
        @planes = @buffer.dmabuf.planes.map { |p| Plane.new(p.fd, p.offset, p.stride) }
      end
    end

    private alias GL = Render::GL

    # Returns how many buffers the embed keeps at most.
    getter buffers : Int32

    @egl : Render::EGL
    @pool : ::GridUtil::BufferPool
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
    # Pools of layers no longer shown apart, freed once given back.
    @retired = [] of ::GridUtil::BufferPool

    # The buffers and canvas of a layer shown apart.
    private class Output
      getter pool : ::GridUtil::BufferPool
      property canvas : GL::Framebuffer? = nil
      # Whether the layer changed since its last frame.
      property? stale = true

      def initialize(@pool)
      end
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
      @pool = ::GridUtil::BufferPool.new(@egl, @buffers)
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
        @retired.reject!(&.drain?)
        buf = @pool.acquire(@width, @height)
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
          @pool.frame
        else
          rects = @redraw ? nil : renderer.changed(buf.age)
          @redraw = false
          buf.copy(canvas, rects)
          @pool.frame(buf)
          frames << Frame.new(@pool, buf, Embed.rects(rects))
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
      frame.pool.release(frame.buffer)
      @waker.try &.call
    end

    # Returns *frame*'s pixels as straight (not premultiplied) RGBA rows, top
    # row first, for hosts that cannot show its planes. Call it before
    # `#recycle`.
    def pixels(frame : Frame) : Bytes
      @egl.make_current
      frame.buffer.pixels
    end

    def close : Nil
      return if @closed
      @closed = true
      @egl.make_current
      @surface.synchronize do
        @pool.close
        @outputs.each_value(&.pool.close)
        @retired.each(&.close)
        @retired.clear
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

    # Matches the outputs to the layers *renderer* shows apart; returns
    # their places when they changed.
    private def places(renderer : Renderer) : Array(Apart)?
      list = renderer.apart.map do |a|
        Apart.new(a.layer, a.detach, rect(a.place), a.anchor.try { |r| rect(r) }, a.layer.blur > 0)
      end
      @outputs.reject! do |l, o|
        next false if list.any?(&.layer.same?(l))
        o.canvas.try &.delete
        @retired << o.pool unless o.pool.drain?
        true
      end
      list.each { |a| @outputs[a.layer] ||= Output.new(::GridUtil::BufferPool.new(@egl, 2)) }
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
        next unless buf = o.pool.acquire(a.place.w, a.place.h)
        canvas = o.canvas
        if canvas.nil?
          canvas = o.canvas = GL::Framebuffer.new(a.place.w, a.place.h, GL::NEAREST)
        elsif canvas.width != a.place.w || canvas.height != a.place.h
          canvas.resize(a.place.w, a.place.h)
        end
        renderer.draw_apart(a, canvas.id)
        buf.copy(canvas, nil)
        o.pool.frame(buf)
        o.stale = false
        frames << Frame.new(o.pool, buf, nil, a.layer)
      end
    end

    private def rect(r : Render::Rect) : Rect
      Rect.new(r.x, r.y, r.w, r.h)
    end
  end
end
