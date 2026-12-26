require "./dsl"

module Tesserula::Render
  # The words sprites are declared with. Points of the cell are digits,
  # counted in rows of three from the top left: 0 1 2 at the top edge, 6 7 8
  # at the bottom edge.
  class SpriteCanvas
    private MEDIUM = 0x80_u8

    # Draws the sprites of *chars* over each other.
    private def compose(chars : String) : Nil
      chars.each_char { |char| plot(char.ord.to_u32) }
    end

    # Draws the mirror image of the sprite of *cp*.
    private def mirror(cp : UInt32) : Nil
      plot(cp)
      flip_horizontal
    end

    # Fills the cell except what the block draws.
    private def knockout(& : ->) : Nil
      yield
      invert
      clip_to_cell
    end

    # Adds the points *digits* to *path*, on a grid of *rows* rows (`a` and
    # `b` follow 9).
    private def trace(digits : String, rows : Int32 = 3, path : SpritePath = SpritePath.new) : SpritePath
      digits.each_char do |char|
        d = char.to_i(16)
        path.line_to(d % 3 * @width / 2, d // 3 * @height / (rows - 1))
      end
      path
    end

    private def polygon(digits : String, rows : Int32 = 3) : SpritePath
      trace(digits, rows).close
    end

    # Light lines from each point of *digits* to the next.
    private def segments(digits : String) : Nil
      trace(digits).subs.first.points.each_cons_pair do |a, b|
        line(a[0], a[1], b[0], b[1], light)
      end
    end

    # The triangle from the cell center to the edge between *digits*.
    private def wedge(digits : String) : Nil
      center = SpritePath.new.move_to((@width / 2).round(:ties_away), (@height / 2).round(:ties_away))
      fill_path(trace(digits, path: center).close)
    end

    # A circle as big as the cell's smaller side around point *digit*, cut
    # to the cell.
    private def circle(digit : Char, filled : Bool) : Nil
      clip_to_cell
      d = digit.to_i
      x = d % 3 * @width / 2
      y = d // 3 * @height / 2
      r = 0.5 * Math.min(@width, @height)
      if filled
        fill_path(SpritePath.new.circle(x, y, r))
      else
        stroke(SpritePath.new.circle(x, y, r - light / 2), light)
      end
    end

    # A block *wf* by *hf* of the cell, rounded to whole pixels, placed at
    # the start (0), middle (1) or end (2) of each axis by *x* and *y*.
    private def block(wf : Float64, hf : Float64, x : Int32 = 0, y : Int32 = 0, value : UInt8 = 255_u8) : Nil
      w = (@width * wf).round(:ties_away).to_i32
      h = (@height * hf).round(:ties_away).to_i32
      x0 = (@width - w) * x // 2
      y0 = (@height - h) * y // 2
      box(x0, y0, x0 + w, y0 + h, value)
    end

    # Fills parts of a grid 2 wide and *rows* high by *bits*, from the top
    # left, row by row.
    private def grid(rows : Int32, bits : Int32) : Nil
      each_part(rows, bits) do |col, row|
        x = col / 2
        y = row / rows
        fill(x, y, x + 0.5, y + 1 / rows)
      end
    end

    # As `#grid`, with gaps around and between the parts.
    private def separated(rows : Int32, bits : Int32) : Nil
      gap = Math.max(1, @width // 12)
      mid_x = gap * 2 + @width % 2
      mid_y = gap * 2 + (@height % rows) // (rows - 1)
      w = (@width - gap * 2 - mid_x) // 2
      room = @height - gap * 2 - (rows - 1) * mid_y
      h = room // rows
      # The second row takes the pixels left over.
      slack = room - rows * h
      each_part(rows, bits) do |col, row|
        x = gap + col * (w + mid_x)
        y = gap + row * (h + mid_y) + (row > 1 ? slack : 0)
        box(x, y, x + w, y + h + (row == 1 ? slack : 0))
      end
    end

    private def each_part(rows : Int32, bits : Int32, & : Int32, Int32 ->) : Nil
      (rows * 2).times { |i| yield i % 2, i // 2 if bits.bit(i) == 1 }
    end
  end
end
