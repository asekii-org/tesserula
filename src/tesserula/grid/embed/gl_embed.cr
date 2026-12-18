module Tesserula::Grid
  # Returns an embed that draws into the host's OpenGL framebuffer, with
  # the host's context, which must be OpenGL 4.3 core or later.
  #
  # The host makes its context current around `.new`, `#draw` and
  # `#close`, and calls `#draw` when `Embed#on_wake` fires or
  # `Embed#timeout` runs out.
  #
  # ```
  # embed = Tesserula::Grid::GLEmbed.new(surface) { |name| get_proc_address(name) }
  # embed.resize(width, height)
  # embed.draw(framebuffer)
  # ```
  class GLEmbed < Embed
    # Makes an embed for *surface* drawn in *font*, the cells *padding*
    # pixels from the edges; *proc_address* returns the address of a GL
    # function by name.
    #
    # Raises `Error` when the fonts do not load.
    def initialize(surface : Surface, font : Font = Font.new, padding : Int32 = 4,
                   &proc_address : String -> Void*)
      super(surface, font, padding)
      Render::GL.load { |name| proc_address.call(String.new(name)) } unless Render::GL.loaded?
    end

    # Makes an embed that finds GL functions through EGL.
    def self.new(surface : Surface, font : Font = Font.new, padding : Int32 = 4) : self
      new(surface, font, padding) { |name| Render::LibEGL.eglGetProcAddress(name).as(Void*) }
    end

    # Draws the surface into *framebuffer*, which holds the frame drawn
    # *age* draws ago (0: unknown) or nothing, and returns the rectangles
    # that changed in it, nil for all of it.
    #
    # The framebuffer is bottom row first, as OpenGL draws; the rectangles
    # are top row first.
    def draw(framebuffer : UInt32, age : Int32 = 0) : Array(Rect)?
      @surface.synchronize do
        if r = frame(framebuffer, age, force: age != 1)
          r[0]
        else
          [] of Rect
        end
      end
    end

    # Runs the surface's due timers; needed only while no draws happen.
    def update : Nil
      @surface.synchronize { @surface.run_timers }
    end

    def close : Nil
      @surface.synchronize do
        close_renderer
        close_fonts
      end
    end
  end
end
