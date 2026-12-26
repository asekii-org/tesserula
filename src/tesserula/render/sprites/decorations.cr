require "./canvas"

module Tesserula::Render
  # :nodoc:
  # Shapes drawn by name: underlines, other text lines and cursors.
  enum Sprite : UInt32
    Underline
    DoubleUnderline
    CurlyUnderline
    DottedUnderline
    DashedUnderline
    Strike
    Overline
    CursorHollow
    CursorBar
    CursorUnderline
  end

  class SpriteCanvas
    # Draws special sprite *sprite* in one cell.
    def draw(sprite : Sprite) : Bitmap
      start(@metrics.cell_width, false)
      m = @metrics
      cw = m.cell_width
      ch = m.cell_height
      t = m.underline_thickness
      case sprite
      in .underline?
        rect(0, m.underline_top, cw, t)
      in .double_underline?
        top = Math.max(0, Math.min(m.underline_top, ch - 3 * t))
        rect(0, top, cw, t)
        rect(0, top + 2 * t, cw, t)
      in .curly_underline?
        curly(t)
      in .dotted_underline?
        n = Math.max(1, cw // (2 * t))
        spacing = cw / n
        n.times do |i|
          rect((i * spacing + (spacing - t) / 2).round.to_i32, m.underline_top, t, t)
        end
      in .dashed_underline?
        gap = cw // 6
        rect(gap, m.underline_top, cw - 2 * gap, t)
      in .strike?
        rect(0, m.strike_top, cw, m.strike_thickness)
      in .overline?
        rect(0, m.overline_top, cw, m.overline_thickness)
      in .cursor_hollow?
        top = (ch - m.cursor_height) // 2
        ch2 = m.cursor_height
        rect(0, top, cw, @line)
        rect(0, top + ch2 - @line, cw, @line)
        rect(0, top, @line, ch2)
        rect(cw - @line, top, @line, ch2)
      in .cursor_bar?
        rect(0, (ch - m.cursor_height) // 2, m.cursor_thickness, m.cursor_height)
      in .cursor_underline?
        rect(0, ch - m.cursor_thickness, cw, m.cursor_thickness)
      end
      clip_to_cell
      trim
    end

    private def curly(t : Int32) : Nil
      m = @metrics
      cw = m.cell_width
      ch = m.cell_height
      band = Math.min(Math.max(3 * t, cw // 3), ch)
      top = (m.underline_top - (band - t) // 2).clamp(0, ch - band)
      amp = (band - t) / 2.0
      w = 2 * Math::PI / cw
      cw.times do |px|
        x = px + 0.5
        yc = top + t / 2.0 + amp * (1 - Math.cos(w * x))
        slope = amp * w * Math.sin(w * x)
        norm = Math.sqrt(1 + slope * slope)
        (top...top + band).each do |py|
          d = (py + 0.5 - yc).abs / norm
          cov = (t / 2.0 - d + 0.5).clamp(0.0, 1.0)
          next if cov <= 0
          i = (py + @py) * @sw + px + @px
          v = (cov * 255).round.to_u8
          @data[i] = v if v > @data[i]
        end
      end
    end
  end
end
