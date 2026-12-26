require "./block"
require "./box"

module Tesserula::Render
  # Symbols for Legacy Computing, U+1FB00–U+1FBAF, U+1FBBD–U+1FBBF and
  # U+1FBCE–U+1FBEF.
  class SpriteCanvas
    # Sextants; the two half blocks among them are in Block Elements.
    sprite(0x1FB00..0x1FB3B) { |i| grid(3, i + i // 20 + 1) }
    # Smooth mosaics on a grid of 4 rows.
    sprites(0x1FB3C, %w(
      69a 69b 39a 39b 09a 39b21 39b2 69b21 69b2 9b21 69b5 ab8 9b8 ab5 9b5 ab2 09b51 09b5 09b81 09b8 09b1 39b8
      06ab2 06b2 03ab2 03b2 0ab2 031 032 061 062 091 0652 09a82 0982 09a52 0952 09a2 521 052 821 082 b21 0382
    )) { |points| fill_path(polygon(points, rows: 4)) }
    sprites(0x1FB68, %w(06 20 82 68)) { |edge| knockout { wedge(edge) } }
    sprites(0x1FB6C, %w(06 20 82 68)) { |edge| wedge(edge) }
    sprite(0x1FB70..0x1FB75) { |i| fill((i + 1) / 8, 0, (i + 2) / 8, 1) }
    sprite(0x1FB76..0x1FB7B) { |i| fill(0, (i + 1) / 8, 1, (i + 2) / 8) }
    sprites(0x1FB7C, %w(▏▁ ▏▔ ▕▔ ▕▁ ▔▁)) { |parts| compose(parts) }
    sprite(0x1FB81) { {0, 2, 4, 7}.each { |n| fill(0, n / 8, 1, (n + 1) / 8) } }
    sprites(0x1FB82, {2, 3, 5, 6, 7}) { |n| block(1, n / 8) }
    sprites(0x1FB87, {2, 3, 5, 6, 7}) { |n| block(n / 8, 1, x: 2) }
    sprite(0x1FB8C..0x1FB8D) { |i| block(0.5, 1, x: i * 2, value: MEDIUM) }
    sprite(0x1FB8E..0x1FB8F) { |i| block(1, 0.5, y: i * 2, value: MEDIUM) }
    # U+1FB93 is unassigned: blank rather than a missing glyph.
    sprites(0x1FB90, {"▒", "▒▀", "▒▄", "", "▒▐"}) { |parts| compose(parts) }
    sprite(0x1FB95..0x1FB96) { |i| checker(i) }
    sprite(0x1FB97) { {1, 3}.each { |n| box(0, n * @height // 4, @width, (n + 1) * @height // 4) } }
    sprite(0x1FB98..0x1FB99) { |i| hatch(i == 1) }
    sprites(0x1FB9A, { {"20", "68"}, {"06", "82"} }) { |a, b| wedge(a); wedge(b) }
    sprites(0x1FB9C, %w(062 082 682 068)) { |points| fill_path(polygon(points), MEDIUM) }
    sprites(0x1FBA0, {1, 2, 4, 8, 5, 10, 12, 3, 9, 6, 14, 13, 11, 7, 15}) { |bits| corner_lines(bits) }
    sprite(0x1FBAF) { lines("2121") }

    sprite(0x1FBBD) { knockout { compose("╱╲") } }
    sprites(0x1FBBE, {8, 15}) { |bits| knockout { corner_lines(bits) } }

    sprite(0x1FBCE..0x1FBCF) { |i| block((2 - i) / 3, 1) }
    sprites(0x1FBD0, %w(56 23 05 38 07 18 27 16 042 248 648 046 072 238 618 056)) { |points| segments(points) }
    sprite(0x1FBE0..0x1FBE3) { |i| circle("1573"[i], filled: false) }
    sprites(0x1FBE4, { {1, 0}, {1, 2}, {0, 1}, {2, 1} }) { |x, y| block(0.5, 0.5, x, y) }
    sprite(0x1FBE8..0x1FBEF) { |i| circle("15732680"[i], filled: true) }

    # A checkerboard 4 squares wide, its top left square filled unless
    # *parity* is 1.
    private def checker(parity : Int32) : Nil
      w = @width
      h = @height
      rows = Math.max(1, (4.0 * h / w).round(:ties_away).to_i32)
      rows.times do |y|
        4.times do |x|
          next unless (x + y) % 2 == parity
          box(w * x // 4, h * y // rows, w * (x + 1) // 4, h * (y + 1) // rows)
        end
      end
    end

    # Diagonal hatching falling to the right, or rising (*rising*).
    private def hatch(rising : Bool) : Nil
      clip_to_cell
      n = Math.max(1, @width // (2 * light))
      stride = (@width / n).round(:ties_away)
      (-n..n).each do |i|
        x0 = i * stride
        x1 = @width + x0
        x0, x1 = x1, x0 if rising
        line(x0, 0, x1, @height, light)
      end
    end

    # Lines from the middle of the top or bottom edge to the middle of the
    # side, by *bits*: 1 top left, 2 top right, 4 bottom left, 8 bottom
    # right.
    private def corner_lines(bits : Int32) : Nil
      cx = @width // 2 + @width % 2
      cy = @height // 2 + @height % 2
      each_part(2, bits) { |col, row| line(cx, row * @height, col * @width, cy, light) }
    end
  end
end
