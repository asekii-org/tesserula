module Tesserula::Grid
  # How `Painter#image` fits an image into its block of cells.
  enum Fit : UInt8
    # Shows the whole image as large as fits, centered.
    Contain
    # Covers the whole block, cropping the image's sides, centered.
    Cover
    # Stretches the image over the whole block.
    Stretch
  end

  # Returns a picture of *width* x *height* pixels to paint into regions
  # with `Painter#image`.
  #
  # An image's pixels do not change; a `Texture` is an image whose pixels
  # do.
  #
  # ```
  # logo = Tesserula::Grid::Image.read("logo.png")
  # region.draw { |p| p.clear; p.image(0, 0, 20, 8, logo) }
  # ```
  class Image
    # :nodoc:
    getter image : Render::Image

    # Makes an image from *pixels*: straight (not premultiplied) RGBA, four
    # bytes a pixel, rows top first.
    #
    # Raises `ArgumentError` when a size is not positive or *pixels* holds
    # fewer than *width* x *height* pixels.
    def initialize(width : Int32, height : Int32, pixels : Bytes)
      raise ArgumentError.new("image size #{width}x#{height}") unless width > 0 && height > 0
      raise ArgumentError.new("image needs #{width * height * 4} bytes") if pixels.size < width * height * 4
      @image = Render::Image.new(width, height, pixels[0, width * height * 4].dup)
    end

    # Decodes the PNG file *data*.
    #
    # Raises `ArgumentError` when *data* is no PNG file or is damaged.
    def self.png(data : Bytes) : Image
      png = PNG.decode(data) || raise ArgumentError.new("not a PNG image")
      new(png.width, png.height, png.rgba)
    end

    # Reads the PNG file at *path*.
    #
    # Raises `ArgumentError` when it is no PNG file, and `File::Error` when it
    # cannot be read.
    def self.read(path : String | Path) : Image
      png(File.read(path).to_slice)
    end

    def width : Int32
      @image.width
    end

    def height : Int32
      @image.height
    end

    # Returns true when the image scales to the nearest pixel, sharp, instead
    # of smoothly: for pixel art and screenshots shown at whole multiples.
    def pixelated? : Bool
      @image.pixelated?
    end

    # Sets whether the image scales to the nearest pixel.
    def pixelated=(pixelated : Bool) : Bool
      @image.pixelated = pixelated
    end
  end

  # A Linux dma-buf to show in a `Texture`: GPU memory from a video
  # decoder, a browser engine or another process, in a DRM format.
  #
  # ```
  # buf = Tesserula::Grid::Dmabuf.new(Tesserula::Grid::Dmabuf.fourcc("XR24"),
  #   [Tesserula::Grid::Dmabuf::Plane.new(fd, 0, 1280 * 4)])
  # tex = Tesserula::Grid::Texture.new(1280, 720, buf)
  # ```
  struct Dmabuf
    # The modifier that says none is given: the driver's default layout.
    INVALID_MODIFIER = 0x00ffffffffffffff_u64
    # The modifier of a plain row-by-row layout.
    LINEAR_MODIFIER = 0_u64

    # One plane: its descriptor, and its offset and row stride in bytes.
    record Plane, fd : Int32, offset : UInt32, stride : UInt32

    # How YUV buffers (NV12, P010) turn into RGB.
    enum Matrix : Int32
      BT601
      BT709
      BT2020
    end

    getter fourcc : UInt32
    getter planes : Array(Plane)
    getter modifier : UInt64
    # The YUV matrix of an NV12 or P010 buffer.
    getter matrix : Matrix
    # Whether the YUV values of an NV12 or P010 buffer span the full range
    # instead of the limited video range.
    getter? full_range : Bool

    # Describes a dma-buf of format *fourcc* with *planes*. RGB formats
    # take one plane; NV12 and P010 take two (luma, then interleaved
    # chroma) and convert to RGB with *matrix* and *full_range*.
    def initialize(@fourcc : UInt32, @planes : Array(Plane), @modifier : UInt64 = INVALID_MODIFIER,
                   @matrix : Matrix = Matrix::BT709, @full_range : Bool = false)
    end

    # Returns the DRM format code of the four characters *code*
    # (`"AR24"`, `"XR24"`, `"AB24"`, `"XB24"`, …).
    #
    # Raises `ArgumentError` unless *code* has four ASCII characters.
    def self.fourcc(code : String) : UInt32
      raise ArgumentError.new("fourcc #{code.inspect}") unless code.bytesize == 4 && code.ascii_only?
      b = code.to_slice
      b[0].to_u32 | b[1].to_u32 << 8 | b[2].to_u32 << 16 | b[3].to_u32 << 24
    end

    # :nodoc:
    def to_render : Render::Dmabuf
      Render::Dmabuf.new(@fourcc, @modifier, @planes.map { |p| Render::DmabufPlane.new(p.fd, p.offset, p.stride) }, @matrix.value, @full_range)
    end
  end

  # Returns an image whose pixels change: frames of a video or an
  # animation, a canvas drawn into. Regions showing it redraw after each
  # change, uploading only the changed pixels.
  #
  # Change it on the thread that runs its surfaces.
  #
  # ```
  # tex = Tesserula::Grid::Texture.new(320, 180)
  # region.draw { |p| p.image(0, 0, 40, 10, tex) }
  # tex.write(frame_bytes)            # a whole frame
  # tex.write(10, 10, 16, 16, sprite) # a part of it
  # ```
  class Texture < Image
    # Makes a transparent texture of *width* x *height* pixels.
    #
    # Raises `ArgumentError` when a size is not positive.
    def initialize(width : Int32, height : Int32)
      super(width, height, Bytes.new(Math.max(width, 0) * Math.max(height, 0) * 4))
    end

    # Makes a texture that starts with *pixels*, as `Image.new` does.
    def initialize(width : Int32, height : Int32, pixels : Bytes)
      super
    end

    # Makes a texture of *width* x *height* pixels that shows *buffer*
    # without copying it: see `#import`.
    #
    # Raises `ArgumentError` when a size is not positive.
    def initialize(width : Int32, height : Int32, buffer : Dmabuf)
      @image = Render::Image.new(width, height, buffer.to_render)
    end

    # Shows *buffer* from now on, without copying its pixels, until the next
    # `#import` or `#write`.
    #
    # The texture keeps copies of the descriptors; the caller keeps its own.
    # The GPU reads the buffer's memory whenever it draws, so leave its
    # pixels unchanged until the next import.
    def import(buffer : Dmabuf) : Nil
      @image.import(buffer.to_render)
    end

    # Returns true while the texture shows a dma-buf.
    def imported? : Bool
      @image.dmabuf?
    end

    # Returns why the GPU could not show the last imported buffer, or nil.
    def error : String?
      @image.error
    end

    # Returns how many times the pixels changed.
    def version : UInt64
      @image.version
    end

    # Replaces all pixels with *pixels* (straight RGBA, rows of *stride*
    # bytes, top first). Writing to an imported texture starts from
    # transparent pixels.
    #
    # Raises `ArgumentError` when *pixels* holds fewer bytes than the rows
    # need.
    def write(pixels : Bytes, stride : Int32 = width * 4) : Nil
      @image.write(0, 0, width, height, pixels, stride)
    end

    # Replaces the *w* x *h* pixels at *x*, *y* with *pixels* (straight
    # RGBA, rows of *stride* bytes); the part outside the texture is left
    # out.
    #
    # Raises `ArgumentError` when *pixels* holds fewer bytes than the rows
    # need.
    def write(x : Int32, y : Int32, w : Int32, h : Int32, pixels : Bytes, stride : Int32 = w * 4) : Nil
      @image.write(x, y, w, h, pixels, stride)
    end

    # Yields all pixels (straight RGBA, `width * 4` bytes a row, top first)
    # to change in place: a decoder writes a frame without a copy of its
    # own. The slice is valid only inside the block.
    def update(& : Bytes ->) : Nil
      @image.update { |pixels| yield pixels }
    end

    # Fills the *w* x *h* pixels at *x*, *y* with *color* (`0xRRGGBBAA`).
    def fill(x : Int32, y : Int32, w : Int32, h : Int32, color : UInt32) : Nil
      w = Math.min(w, width - Math.max(x, 0)) + Math.min(x, 0)
      h = Math.min(h, height - Math.max(y, 0)) + Math.min(y, 0)
      return if w <= 0 || h <= 0
      px = Bytes.new(w * 4)
      w.times do |i|
        px[i * 4] = (color >> 24).to_u8!
        px[i * 4 + 1] = (color >> 16).to_u8!
        px[i * 4 + 2] = (color >> 8).to_u8!
        px[i * 4 + 3] = color.to_u8!
      end
      @image.write(Math.max(x, 0), Math.max(y, 0), w, h, px, 0)
    end
  end

  # Returns a picture the app draws with OpenGL: the block runs on the
  # render thread with a framebuffer of the image's size bound, before a
  # frame shows the image and again after each `#repaint` or `#resize`.
  #
  # The block draws straight (not premultiplied) RGBA with the usual GL
  # orientation, y up. It runs in the surface's GL context: load your GL
  # binding's functions with `.proc_address`. It may change any GL state;
  # scissor, blending, depth, stencil, culling and sRGB writes start off.
  # The framebuffer keeps the last drawing until a `#resize`, which leaves
  # it undefined. An exception from the block is kept in `#error` and the
  # last picture stays.
  #
  # ```
  # scene = Tesserula::Grid::GpuImage.new(640, 360) do |target|
  #   gl.clear_color(0.1, 0.2, 0.3, 1.0)
  #   gl.clear(GL_COLOR_BUFFER_BIT)
  # end
  # region.draw { |p| p.image(0, 0, 80, 20, scene) }
  # surface.on_frame { scene.repaint } # draw every frame
  # ```
  class GpuImage < Image
    # Where the block draws: the framebuffer object bound for it and its
    # size in pixels.
    record Target, framebuffer : UInt32, width : Int32, height : Int32

    # Makes an image of *width* x *height* pixels that the block draws;
    # *pixelated* as for `Image#pixelated=`.
    #
    # Raises `ArgumentError` when a size is not positive.
    def initialize(width : Int32, height : Int32, pixelated : Bool = false, &block : Target ->)
      painter = Render::Image::Painter.new { |fb, w, h| block.call(Target.new(fb, w, h)) }
      @image = Render::Image.new(width, height, painter, pixelated)
    end

    # Returns the address of the GL or EGL function *name*, null when
    # missing; for loading a GL binding.
    def self.proc_address(name : String) : Void*
      Render::LibEGL.eglGetProcAddress(name)
    end

    # Draws the image again before the next frame shows it.
    def repaint : Nil
      @image.repaint
    end

    # Gives the image a new size and draws it again at that size.
    #
    # Raises `ArgumentError` when a size is not positive.
    def resize(width : Int32, height : Int32) : Nil
      @image.resize(width, height)
    end

    # Returns the message of the block's last exception, nil after a
    # drawing that succeeded.
    def error : String?
      @image.error
    end

    # Returns how many times the image was asked to draw again.
    def version : UInt64
      @image.version
    end
  end
end
