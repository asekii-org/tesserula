require "./shapes"

module Tesserula::Render
  # Braille Patterns, U+2800–U+28FF: square dots on a 2 by 4 grid, leftover
  # pixels going to dot size, then spacing, then margins.
  class SpriteCanvas
    # Column and row of dots 1 to 8.
    private DOTS = { {0, 0}, {0, 1}, {0, 2}, {1, 0}, {1, 1}, {1, 2}, {0, 3}, {1, 3} }

    sprite(0x2800..0x28FF) { |bits| dots(bits) }

    # Whether *cp* is a Braille pattern.
    def self.braille?(cp : UInt32) : Bool
      cp & ~0xff_u32 == 0x2800
    end

    private def dots(bits : Int32) : Nil
      ww = @width
      hh = @height
      w = Math.min(ww // 4, hh // 8)
      xs = ww // 4
      ys = hh // 8
      xm = xs // 2
      ym = ys // 2
      xl = ww - 2 * xm - xs - 2 * w
      yl = hh - 2 * ym - 3 * ys - 4 * w
      if xl >= 2 && yl >= 4 && w == 0
        w += 1
        xl -= 2
        yl -= 4
      end
      if xl >= 2 && xm == 0
        xm = 1
        xl -= 2
      end
      if yl >= 2 && ym == 0
        ym = 1
        yl -= 2
      end
      if xl >= 1
        xs += 1
        xl -= 1
      end
      if yl >= 3
        ys += 1
        yl -= 3
      end
      if xl >= 2
        xm += 1
        xl -= 2
      end
      if yl >= 2
        ym += 1
        yl -= 2
      end
      w += 1 if xl >= 2 && yl >= 4
      DOTS.each_with_index do |(col, row), i|
        next if bits.bit(i) == 0
        x = xm + col * (w + xs)
        y = ym + row * (w + ys)
        box(x, y, x + w, y + w)
      end
    end
  end
end
