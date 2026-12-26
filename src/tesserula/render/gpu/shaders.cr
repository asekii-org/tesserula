require "../gfx"

# The renderer's passes, Slang modules in `shaders/` compiled to GLSL when
# the app is built, and the uniform blocks they read. Colors stay sRGB
# encoded: the frame is premultiplied and blended as it is stored.
#
# Binding points: samplers from 0, `View` at `VIEW_BINDING`, a pass's
# parameters at `PARAMS_BINDING`, the background cells at `CELLS_BINDING`
# (`TextRenderer` takes uniform block 2), a custom shader's parameters at
# `ShaderParams::BINDING`. Each struct below mirrors its
# block's std140 layout field by field.
module Tesserula::Render::Shaders
  VIEW_BINDING   = 3
  PARAMS_BINDING = 4
  CELLS_BINDING  = 5

  FULLSCREEN_VS = GL.slang("shaders/fullscreen.slang", "vertex_main")
  BG_FS         = GL.slang("shaders/bg.slang", "fragment_main")
  TEXT_VS       = GL.slang("shaders/text.slang", "vertex_main")
  TEXT_FS       = GL.slang("shaders/text.slang", "fragment_main")
  IMAGE_VS      = GL.slang("shaders/image.slang", "vertex_main")
  IMAGE_FS      = GL.slang("shaders/image.slang", "fragment_main")
  FINAL_FS      = GL.slang("shaders/final.slang", "fragment_main")
  FILL_FS       = GL.slang("shaders/fill.slang", "fragment_main")
  BLUR_FS       = GL.slang("shaders/blur.slang", "fragment_main")
  FLOAT_FS      = GL.slang("shaders/float.slang", "fragment_main")
  YUV_FS        = GL.slang("shaders/yuv.slang", "fragment_main")
  DECODE_FS     = GL.slang("shaders/linear.slang", "decode_main")
  ENCODE_FS     = GL.slang("shaders/linear.slang", "encode_main")

  # The drawing area: *w* x *h* pixels, the grid *border* in the frame and
  # the *origin* of the bound framebuffer's drawing area.
  @[Extern]
  struct View
    @viewport : StaticArray(Float32, 2)
    @border : StaticArray(Int32, 2)
    @origin : StaticArray(Float32, 2)
    @pad = StaticArray(Float32, 2).new(0_f32)

    def initialize(w : Int32, h : Int32, border : {Int32, Int32}, origin : {Int32, Int32})
      @viewport = StaticArray[w.to_f32, h.to_f32]
      @border = StaticArray[border[0], border[1]]
      @origin = StaticArray[origin[0].to_f32, origin[1].to_f32]
    end
  end

  # Cells of *cell* pixels in a *grid* of columns and rows; *extend*, edge
  # cells fill the border. *shifts*: the smooth scroll regions drawn
  # shifted, at most `SHIFTS`.
  @[Extern]
  struct Bg
    SHIFTS = 4

    @cell : StaticArray(Int32, 2)
    @grid : StaticArray(Int32, 2)
    @extend : Int32
    @count : Int32
    @pad = StaticArray(Int32, 2).new(0)
    @rect = StaticArray(Int32, 16).new(0)
    @shift = StaticArray(Int32, 16).new(0)
    @edge = StaticArray(Int32, 16).new(0)

    def initialize(cell : {Int32, Int32}, grid : {Int32, Int32}, extend extend_ : Bool, shifts : Array(Render::Shift))
      @cell = StaticArray[cell[0], cell[1]]
      @grid = StaticArray[grid[0], grid[1]]
      @extend = extend_ ? 1 : 0
      @count = Math.min(shifts.size, SHIFTS)
      @count.times do |i|
        s = shifts[i]
        k = i * 4
        @rect[k] = s.left * cell[0]
        @rect[k + 1] = s.top * cell[1]
        @rect[k + 2] = (s.right + 1) * cell[0]
        @rect[k + 3] = (s.bottom + 1) * cell[1]
        @shift[k] = s.dx
        @shift[k + 1] = s.dy
        @edge[k] = s.ex
        @edge[k + 1] = s.ey
        @edge[k + 2] = s.edge_top
        @edge[k + 3] = s.edge_bottom
      end
    end
  end

  # The *dst* part of an image in pixels (x, y, width, height) and its
  # texture coordinates *src* (left, top, right, bottom).
  @[Extern]
  struct Image
    @dst : StaticArray(Float32, 4)
    @src : StaticArray(Float32, 4)

    def initialize(@dst : StaticArray(Float32, 4), @src : StaticArray(Float32, 4))
    end
  end

  # The parameters of the final pass, which copies the frame to the
  # target: colors inverted or not; with *flip*, rows turned over for a
  # target whose rows run top-down; *height* the frame's height in pixels.
  @[Extern]
  struct Final
    @invert : Int32
    @flip : Int32
    @height : Int32
    @pad = 0

    def initialize(invert : Bool, flip : Bool, height : Int32)
      @invert = invert ? 1 : 0
      @flip = flip ? 1 : 0
      @height = height
    end
  end

  # YUV to RGB: a row per output channel over (Y, U, V, 1) and the frame
  # size. *matrix* 0 BT.601, 1 BT.709, 2 BT.2020; *scale* stretches the
  # sampled values (P010 keeps 10 bits in the top of 16).
  @[Extern]
  struct Yuv
    # Kr and Kb of each matrix.
    private KS = { {0.299, 0.114}, {0.2126, 0.0722}, {0.2627, 0.0593} }

    @r : StaticArray(Float32, 4)
    @g : StaticArray(Float32, 4)
    @b : StaticArray(Float32, 4)
    @size : StaticArray(Float32, 2)
    @pad = StaticArray(Float32, 2).new(0_f32)

    def initialize(matrix : Int32, full_range : Bool, scale : Float64, w : Int32, h : Int32)
      kr, kb = KS[matrix.clamp(0, 2)]
      kg = 1.0 - kr - kb
      ys = (full_range ? 1.0 : 255.0 / 219.0) * scale
      cs = (full_range ? 1.0 : 255.0 / 224.0) * scale
      yo = full_range ? 0.0 : -16.0 / 255.0 * 255.0 / 219.0
      co = -128.0 / 255.0 * (full_range ? 1.0 : 255.0 / 224.0)
      rv = 2.0 * (1.0 - kr)
      bu = 2.0 * (1.0 - kb)
      gu = -bu * kb / kg
      gv = -rv * kr / kg
      @r = StaticArray[ys.to_f32, 0_f32, (rv * cs).to_f32, (yo + rv * co).to_f32]
      @g = StaticArray[ys.to_f32, (gu * cs).to_f32, (gv * cs).to_f32, (yo + (gu + gv) * co).to_f32]
      @b = StaticArray[ys.to_f32, (bu * cs).to_f32, 0_f32, (yo + bu * co).to_f32]
      @size = StaticArray[w.to_f32, h.to_f32]
    end
  end

  # One premultiplied color.
  @[Extern]
  struct Fill
    @fill : StaticArray(Float32, 4)

    def initialize(@fill : StaticArray(Float32, 4))
    end
  end

  # One blur step: the source texture's *size*, the *used* part of it, the
  # source pixels per target pixel *scale*, the tap spread *offset*, halving
  # or doubling (*up*).
  @[Extern]
  struct Blur
    @size : StaticArray(Float32, 2)
    @used : StaticArray(Float32, 2)
    @scale : StaticArray(Float32, 2)
    @offset : Float32
    @up : Int32

    def initialize(@size : StaticArray(Float32, 2), @used : StaticArray(Float32, 2),
                   @scale : StaticArray(Float32, 2), @offset : Float32, up : Bool)
      @up = up ? 1 : 0
    end
  end

  # A floating pane, in GL window coordinates: its *area* and the ring's
  # outer edge *frame* (x, y, width, height), where the backdrop textures
  # start (*back*), the blurred one's size *bsize*, the corner *radii* of
  # area and frame, the *shadow* size and drop, the premultiplied *ring*
  # and *dim* colors, inverted colors.
  @[Extern]
  struct Floating
    @area : StaticArray(Float32, 4)
    @frame : StaticArray(Float32, 4)
    @back : StaticArray(Float32, 2)
    @bsize : StaticArray(Float32, 2)
    @radii : StaticArray(Float32, 2)
    @shadow : StaticArray(Float32, 2)
    @ring : StaticArray(Float32, 4)
    @dim : StaticArray(Float32, 4)
    @invert : Int32
    @pad = StaticArray(Int32, 3).new(0)

    def initialize(@area : StaticArray(Float32, 4), @frame : StaticArray(Float32, 4),
                   @back : StaticArray(Float32, 2), @bsize : StaticArray(Float32, 2),
                   @radii : StaticArray(Float32, 2), @shadow : StaticArray(Float32, 2),
                   @ring : StaticArray(Float32, 4), @dim : StaticArray(Float32, 4), invert : Bool)
      @invert = invert ? 1 : 0
    end
  end
end
