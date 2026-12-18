module Tesserula::Grid
  # Where text sits in the space it is given.
  enum Align : UInt8
    Start
    End
    Center
  end

  # Returns how cells look: colors, weight, slant and decorations.
  #
  # Colors are `Tesserula::Color`s, color names or `#rrggbb` strings, or
  # palette indices (0-255) the `Theme` resolves. The default colors follow
  # the theme's foreground and background.
  #
  # ```
  # Style.new(fg: "tomato", bold: true, underline: :curly)
  # ```
  struct Style
    # The theme's colors, no decorations.
    DEFAULT = new

    getter fg : Color
    getter bg : Color
    getter attr : Attr
    # The underline's color; nil draws it in the foreground color.
    getter underline_color : Color?
    getter? overline : Bool

    # Returns a style with foreground *fg*, background *bg* and the given
    # decorations.
    #
    # Raises `ArgumentError` when a color string names no color or an index
    # lies outside 0-255.
    def initialize(fg : Color | String | Int = Color::FOREGROUND, bg : Color | String | Int = Color::BACKGROUND, *,
                   bold : Bool = false, faint : Bool = false, italic : Bool = false,
                   underline : UnderlineStyle = UnderlineStyle::None, struck : Bool = false, reverse : Bool = false,
                   invisible : Bool = false, underline_color : Color | String | Int | Nil = nil, @overline : Bool = false)
      @fg = Style.color(fg)
      @bg = Style.color(bg)
      @underline_color = underline_color.try { |c| Style.color(c) }
      attr = Attr::None
      attr |= Attr::Bold if bold
      attr |= Attr::Faint if faint
      attr |= Attr::Italic if italic
      attr |= Attr::Struck if struck
      attr |= Attr::Reverse if reverse
      attr |= Attr::Invisible if invisible
      @attr = attr.with_underline(underline)
    end

    # Returns this style with the given changes.
    def with(*, fg : Color | String | Int = @fg, bg : Color | String | Int = @bg, bold : Bool = bold?,
             faint : Bool = faint?, italic : Bool = italic?, underline : UnderlineStyle = underline,
             struck : Bool = struck?, reverse : Bool = reverse?, invisible : Bool = invisible?,
             underline_color : Color | String | Int | Nil = @underline_color, overline : Bool = @overline) : Style
      Style.new(fg, bg, bold: bold, faint: faint, italic: italic, underline: underline, struck: struck,
        reverse: reverse, invisible: invisible, underline_color: underline_color, overline: overline)
    end

    def bold? : Bool
      @attr.bold?
    end

    def faint? : Bool
      @attr.faint?
    end

    def italic? : Bool
      @attr.italic?
    end

    def struck? : Bool
      @attr.struck?
    end

    def reverse? : Bool
      @attr.reverse?
    end

    def invisible? : Bool
      @attr.invisible?
    end

    def underline : UnderlineStyle
      @attr.underline_style
    end

    protected def self.color(c : Color | String | Int) : Color
      case c
      in Color  then c
      in String then Color.parse(c)
      in Int    then Color.index(c)
      end
    end
  end

  # Returns the colors styles resolve to: the default foreground and
  # background, the cursor and the 256-color palette.
  #
  # ```
  # Theme.new(foreground: "#c8c8d0", background: "#16161c", colors: ["#000000", "#e06c75"])
  # ```
  class Theme
    # A dark theme with the xterm palette.
    DEFAULT = new

    getter foreground : Color
    getter background : Color
    getter cursor : Color
    # How opaque the background is, from 0.0 (clear) to 1.0.
    getter opacity : Float64
    # Returns the shape of a terminal's cursor while its program asks for
    # none.
    getter cursor_shape : CursorShape
    # Returns whether a terminal's cursor blinks while its program asks for
    # no shape.
    getter? cursor_blink : Bool
    # Returns the contrast ratio (WCAG 2, 1.0 to 21.0) terminal text keeps
    # against its background: text with less moves toward white or black
    # until it has it; 1.0 leaves colors alone.
    getter minimum_contrast : Float64

    @rgba = Slice(UInt32).new(256, 0_u32)
    @fg_rgba = 0_u32
    @bg_rgba = 0_u32
    @cursor_rgba = 0_u32

    # Returns a theme of *foreground*, *background* and *cursor* (nil: the
    # foreground), *colors* replacing the first palette entries, the
    # background's *opacity*, and the terminals' cursor: *cursor_shape*,
    # blinking when *cursor_blink*, wherever the program asks for no shape,
    # and the text's *minimum_contrast*.
    #
    # Raises `ArgumentError` when a color names no color or more than 256
    # colors are given.
    def initialize(foreground : Color | String = "#c8c8d0", background : Color | String = "#16161c",
                   cursor : Color | String | Nil = nil, colors : Enumerable(Color | String)? = nil,
                   opacity : Float64 = 1.0, *, @cursor_shape : CursorShape = CursorShape::Block,
                   @cursor_blink : Bool = false, minimum_contrast : Float64 = 1.0)
      @minimum_contrast = minimum_contrast.clamp(1.0, 21.0)
      @foreground = Theme.true_color(foreground)
      @background = Theme.true_color(background)
      @cursor = cursor ? Theme.true_color(cursor) : @foreground
      @opacity = opacity.clamp(0.0, 1.0)
      256.times do |i|
        rgb = i < 16 ? Palette.parse(Palette::COLORS[i]).not_nil! : Palette.cube(i)
        @rgba[i] = Theme.pack(rgb)
      end
      if colors
        raise ArgumentError.new("more than 256 colors") if colors.size > 256
        colors.each_with_index { |c, i| @rgba[i] = rgba(Theme.true_color(c)) }
      end
      @fg_rgba = rgba(@foreground)
      @bg_rgba = rgba(@background)
      @cursor_rgba = rgba(@cursor)
    end

    # :nodoc:
    # The packed RGBA (red in the low byte) of *c*: *background* resolves
    # the default background to a clear color.
    def rgba(c : Color, background : Bool = false) : UInt32
      v = c.value
      return Theme.pack({((v >> 16) & 0xff).to_u8, ((v >> 8) & 0xff).to_u8, (v & 0xff).to_u8}) if TrueColor.true?(v)
      return @rgba[v] if v < 256
      case v
      when Palette::BACKGROUND then background ? 0_u32 : @bg_rgba
      when Palette::CURSOR     then @cursor_rgba
      else                          @fg_rgba
      end
    end

    # :nodoc:
    def background_rgba : UInt32
      @bg_rgba
    end

    # :nodoc:
    def cursor_rgba : UInt32
      @cursor_rgba
    end

    protected def self.true_color(c : Color | String) : Color
      c.is_a?(String) ? Color.parse(c) : c
    end

    protected def self.pack(rgb : Palette::RGB) : UInt32
      r, g, b = rgb
      r.to_u32 | (g.to_u32 << 8) | (b.to_u32 << 16) | 0xff000000_u32
    end
  end
end
