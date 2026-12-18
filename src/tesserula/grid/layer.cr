module Tesserula::Grid
  # The ways a host shows a layer apart from its window, in a surface of
  # its own (`Layer#detach`, `Surface#detachable`).
  @[Flags]
  enum Detach
    # A popup over the window, which the compositor may move to keep it
    # on screen; for menus, tooltips and other overlays.
    Popup
    # A surface over the window that updates without it; for video.
    Subsurface
  end

  # Returns a region floating over the surface's other regions in a pane of
  # its own, with rounded corners, a shadow, a border and a blurred, see
  # through background on request. Made with `Surface#layer`.
  #
  # Layers are drawn over the root's regions, later layers over earlier
  # ones (`#raise_to_top`, `#lower_to_bottom`); they get events before the
  # regions under them. A layer is placed in cells of the surface and moved
  # by parts of a cell with `#offset=`; `#padding` adds pixels around its
  # cells.
  #
  # ```
  # menu = surface.layer("menu", 4, 2, 24, 6, radius: 8, shadow: 16, padding: 6)
  # menu.draw { |p| p.clear; p.text(1, 1, "Open") }
  # ```
  class Layer < Region
    getter radius : Int32
    getter shadow : Int32
    getter blur : Int32
    getter padding : Int32
    getter border : Color?
    getter opacity : Float64
    getter offset : {Float64, Float64} = {0.0, 0.0}
    # Returns how the layer asks to be shown apart from the window; the
    # host's `Surface#detachable` decides which way applies.
    getter detach = Detach::None
    # Returns the cells (`{x, y, width, height}` on the surface) the layer
    # belongs to, such as the button a menu opened from; a popup turns
    # around them when the screen's edge is near.
    getter anchor : {Int32, Int32, Int32, Int32}? = nil
    # :nodoc:
    # How the layer shows in the last frame, set by the renderer.
    property apart = Detach::None

    # :nodoc:
    def initialize(surface : Surface, name : String, parent : Region, focusable : Bool, background : Style, *,
                   @radius : Int32, @shadow : Int32, @blur : Int32, @padding : Int32, @border : Color?,
                   @opacity : Float64)
      super(surface, name, parent, focusable, background)
    end

    # Sets the corner radius in pixels.
    def radius=(radius : Int32) : Int32
      @radius = Math.max(radius, 0)
      surface.invalidate
      radius
    end

    # Sets the size of the shadow under the layer in pixels (0: none).
    def shadow=(shadow : Int32) : Int32
      @shadow = Math.max(shadow, 0)
      surface.invalidate
      shadow
    end

    # Sets how many pixels the backdrop shows through blurred, where the
    # layer's background is not opaque (0: sharp).
    def blur=(blur : Int32) : Int32
      @blur = Math.max(blur, 0)
      surface.invalidate
      blur
    end

    # Sets the pixels of background around the layer's cells.
    def padding=(padding : Int32) : Int32
      @padding = Math.max(padding, 0)
      surface.invalidate
      padding
    end

    # Sets the color of a one pixel border around the layer (nil: none).
    def border=(border : Color | String | Int | Nil)
      @border = border.try { |c| Style.color(c) }
      surface.invalidate
      border
    end

    # Sets how opaque the layer's background is, from 0.0 to 1.0. Cells with
    # a background color of their own stay opaque.
    def opacity=(opacity : Float64) : Float64
      @opacity = opacity.clamp(0.0, 1.0)
      surface.invalidate
      opacity
    end

    # Moves the layer by *offset* columns and rows from its place, fractions
    # of a cell included, to slide or nudge it.
    def offset=(offset : {X, Y}) forall X, Y
      @offset = {offset[0].to_f, offset[1].to_f}
      surface.invalidate
      offset
    end

    # Asks the host to show the layer apart from the window, *detach*
    # listing the ways in order of preference (`Detach::Popup` first). The
    # layer stays in the window when the host shows none of them, or while
    # a layer drawn in the window covers it.
    def detach=(detach : Detach) : Detach
      return detach if detach == @detach
      @detach = detach
      surface.invalidate
      detach
    end

    # Sets the cells the layer belongs to (`#anchor`); nil: none.
    def anchor=(anchor : {Int32, Int32, Int32, Int32}?) : {Int32, Int32, Int32, Int32}?
      return anchor if anchor == @anchor
      @anchor = anchor
      surface.invalidate
      anchor
    end

    # Draws the layer over the other layers.
    def raise_to_top : Nil
      surface.restack(self, true)
    end

    # Draws the layer under the other layers.
    def lower_to_bottom : Nil
      surface.restack(self, false)
    end

    # :nodoc:
    def origin : {Float64, Float64}
      {x + @offset[0], y + @offset[1]}
    end

    # :nodoc:
    def layer : Layer?
      self
    end
  end
end
