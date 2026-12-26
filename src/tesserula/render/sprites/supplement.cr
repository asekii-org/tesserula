require "./legacy"

module Tesserula::Render
  # Symbols for Legacy Computing Supplement: U+1CC1B–U+1CC1E,
  # U+1CC21–U+1CC3F, octants U+1CD00–U+1CDE5, U+1CE00–U+1CE01,
  # U+1CE0B–U+1CE0C, U+1CE16–U+1CE19 and U+1CE51–U+1CEAF. Bold does not
  # thicken the lines added here.
  class SpriteCanvas
    # Bits of the octants: all but those encoded elsewhere.
    private OCTANTS = (0..255).to_a - [
      0x00, 0x01, 0x02, 0x03, 0x05, 0x0a, 0x0f, 0x14, 0x28, 0x3f, 0x40, 0x50, 0x55,
      0x5a, 0x5f, 0x80, 0xa0, 0xa5, 0xaa, 0xaf, 0xc0, 0xf0, 0xf5, 0xfa, 0xfc, 0xff,
    ]

    sprite(0x1CC1B..0x1CC1C) do |i|
      lines("0101")
      half = @height // 2
      box(@width - thin, i == 0 ? 0 : half, @width, i == 0 ? half : @height)
    end
    sprite(0x1CC1D) do
      box(0, 0, @width, thin)
      box(0, 0, thin, @height // 2)
    end
    sprite(0x1CC1E) do
      box(0, @height - thin, @width, @height)
      box(0, @height // 2, thin, @height)
    end
    sprite(0x1CC21..0x1CC2F) { |i| separated(2, i + 1) }
    # A circle 4 cells wide around one 2 cells wide.
    sprite(0x1CC30..0x1CC3F) do |i|
      row, col = i.divmod(4)
      inner = col.in?(1, 2) && row.in?(1, 2) ? 1 : 0
      piece(col - inner, row - inner, 2 - inner, 2 - inner, right: col >= 2, bottom: row >= 2)
    end
    sprite(0x1CD00..0x1CDE5) { |i| grid(4, OCTANTS[i]) }
    sprites(0x1CE00, %w(35 17)) { |centers| centers.each_char { |center| circle(center, filled: false) } }
    sprite(0x1CE0B..0x1CE0C) do |i|
      {false, true}.each { |bottom| piece(i, 0, 1, 0.5, right: i == 1, bottom: bottom) }
    end
    sprite(0x1CE16..0x1CE19) do |i|
      lines("1010")
      half = @width // 2
      top = i.odd? ? @height - thin : 0
      box(i < 2 ? half : 0, top, i < 2 ? @width : half, top + thin)
    end
    sprite(0x1CE51..0x1CE8F) { |i| separated(3, i + 1) }
    sprite(0x1CE90..0x1CE9F) { |i| quarters(i % 4, i // 4, i % 4 + 1, i // 4 + 1) }
    sprites(0x1CEA0, {
      {2, 3, 4, 4}, {1, 3, 4, 4}, {0, 3, 3, 4}, {0, 3, 2, 4}, {0, 2, 1, 4}, {0, 1, 1, 4}, {0, 0, 1, 3}, {0, 0, 1, 2},
      {0, 0, 2, 1}, {0, 0, 3, 1}, {1, 0, 4, 1}, {2, 0, 4, 1}, {3, 0, 4, 2}, {3, 0, 4, 3}, {3, 1, 4, 4}, {3, 2, 4, 4},
    }) { |x0, y0, x1, y1| quarters(x0, y0, x1, y1) }

    private def thin : Int32
      @metrics.box_thickness
    end

    # Fills between quarters of the cell.
    private def quarters(x0 : Int32, y0 : Int32, x1 : Int32, y1 : Int32) : Nil
      fill(x0 / 4, y0 / 4, x1 / 4, y1 / 4)
    end

    # A quarter of the ellipse with radii of *pw* by *ph* cells, seen from
    # the cell *x*, *y* of the ones it spans.
    private def piece(x : Int32, y : Int32, pw : Number, ph : Number, right : Bool, bottom : Bool) : Nil
      clip_to_cell
      rx = @width * pw.to_f
      ry = @height * ph.to_f
      left = @width * x
      top = @height * y
      half = thin / 2
      kx = SpritePath::KAPPA * rx
      ky = SpritePath::KAPPA * ry
      end_x = (right ? rx * 2 - half : half) - left
      end_y = (bottom ? ry * 2 - half : half) - top
      points = [
        {rx - left, end_y},
        {(right ? rx + kx : rx - kx) - left, end_y},
        {end_x, (bottom ? ry + ky : ry - ky) - top},
        {end_x, ry - top},
      ]
      points.reverse! if bottom
      a, b, c, d = points
      stroke(SpritePath.new.move_to(*a).curve_to(*b, *c, *d), thin)
    end
  end
end
