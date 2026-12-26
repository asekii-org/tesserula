require "./box"

module Tesserula::Render
  # Powerline separators, U+E0B0–U+E0BF, U+E0D2 and U+E0D4, and the rounded
  # ends of filled spans, U+100000–U+10000B.
  class SpriteCanvas
    # Round corners of a full block, as points of the cell.
    private ROUND = %w(06 28 0 6 2 8)

    sprite(0xE0B0) { fill_path(polygon("056")) }
    sprite(0xE0B1) { stroke(trace("056"), light) }
    sprite(0xE0B2) { fill_path(polygon("238")) }
    sprite(0xE0B3) { mirror(0xE0B1) }
    sprite(0xE0B4) { fill_path(half_circle(false).close) }
    sprite(0xE0B5) { inner_stroke(half_circle(true), light) }
    sprite(0xE0B6) { mirror(0xE0B4) }
    sprite(0xE0B7) { mirror(0xE0B5) }
    sprite(0xE0B8) { fill_path(polygon("086")) }
    sprite(0xE0B9) { compose("╲") }
    sprite(0xE0BA) { fill_path(polygon("286")) }
    sprite(0xE0BB) { compose("╱") }
    sprite(0xE0BC) { fill_path(polygon("026")) }
    sprite(0xE0BD) { compose("╱") }
    sprite(0xE0BE) { fill_path(polygon("028")) }
    sprite(0xE0BF) { compose("╲") }
    sprite(0xE0D2) { trapezoids }
    sprite(0xE0D4) { mirror(0xE0D2) }

    # The radius is half a cell width, then a full one.
    sprite(0x100000..0x10000B) { |i| rounded(ROUND[i % 6], i < 6 ? 0.5 : 1.0) }

    # The right half circle (squashed when the cell is too narrow); with
    # *rim*, an open path that skips the left edge.
    private def half_circle(rim : Bool) : SpritePath
      h = @height
      r = Math.min(@width.to_f, h / 2)
      k = r * SpritePath::KAPPA
      path = SpritePath.new.move_to(0, 0)
      path.line_to(1, 0) if rim
      path.curve_to(k, 0, r, r - k, r, r)
        .line_to(r, h - r)
        .curve_to(r, h - r + k, k, h, rim ? 1 : 0, h)
      path.line_to(0, h) if rim
      path
    end

    private def trapezoids : Nil
      {0, @height}.each do |edge|
        y = @height / 2 + (edge == 0 ? -light : light) / 2
        fill_path(SpritePath.new.move_to(0, edge).line_to(@width, edge).line_to(@width / 2, y).line_to(0, y).close)
      end
    end

    # A full block with *corners* of one side rounded by *radius* cell
    # widths.
    private def rounded(corners : String, radius : Float64) : Nil
      right = corners[0].in?('2', '8')
      # Capped at half the height so top and bottom curves never overlap.
      r = Math.min(@width * radius, @height / 2)
      k = r * SpritePath::KAPPA
      h = @height
      # Drawn as the left side; the right shapes mirror x.
      x = ->(v : Float64) { right ? @width - v : v }
      path = SpritePath.new.move_to(x.call(@width.to_f), 0)
      if corners.includes?(right ? '2' : '0')
        path.line_to(x.call(r), 0).curve_to(x.call(r - k), 0, x.call(0.0), r - k, x.call(0.0), r)
      else
        path.line_to(x.call(0.0), 0)
      end
      if corners.includes?(right ? '8' : '6')
        path.line_to(x.call(0.0), h - r).curve_to(x.call(0.0), h - r + k, x.call(r - k), h, x.call(r), h)
      else
        path.line_to(x.call(0.0), h)
      end
      fill_path(path.line_to(x.call(@width.to_f), h).close)
    end
  end
end
