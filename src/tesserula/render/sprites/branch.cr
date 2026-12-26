require "./box"

module Tesserula::Render
  # Branch drawing (Kitty's git graph symbols, private use), U+F5D0–U+F60D.
  class SpriteCanvas
    # Arms of the circle nodes as in `#lines`, a filled and a hollow node
    # each.
    private NODES = %w(0000 0100 0001 0101 0010 1000 1010 0110 0011 1100 1001 1110 1011 0111 1101 1111)

    sprites(0xF5D0, %w(─ │)) { |line| compose(line) }
    sprite(0xF5D2..0xF5D5) { |i| fading(i >= 2, i.odd?) }
    sprites(0xF5D6, %w(
      ╭ ╮ ╰ ╯ │╰ │╭ ╰╭ │╯ │╮ ╯╮ ─╮ ─╭ ╮╭ ─╯ ─╰ ╯╰ │╯╰ │╮╭ ─╯╮ ─╰╭ │╯╭ │╰╮ ─╯╭ ─╰╮
    )) { |parts| compose(parts) }
    sprite(0xF5EE..0xF60D) { |i| node(NODES[i // 2], i.even?) }

    # A middle line fading out towards its start or its end.
    private def fading(vertical : Bool, to_start : Bool) : Nil
      length, breadth = vertical ? {@height, @width} : {@width, @height}
      lo, hi = band(breadth, LIGHT)
      length.times do |i|
        value = (255.0 * (to_start ? i : length - i) / length).round.to_u8
        vertical ? box(lo, i, hi, i + 1, value) : box(i, lo, i + 1, hi, value)
      end
    end

    # A circle filling the cell (*filled* or an outline) with middle lines
    # from it to the edges of *arms*.
    private def node(arms : String, filled : Bool) : Nil
      t = light
      left, right = band(@width, LIGHT)
      top, bottom = band(@height, LIGHT)
      cx = left + t / 2
      cy = top + t / 2
      r = {cx, cy, @width - cx, @height - cy}.min
      reach = r - t / 2
      box(left, 0, right, (cy - r + t / 2).ceil.to_i32) if arms[0] == '1'
      box((cx + r - t / 2).floor.to_i32, top, @width, bottom) if arms[1] == '1'
      box(left, (cy + r - t / 2).floor.to_i32, right, @height) if arms[2] == '1'
      box(0, top, (cx - r + t / 2).ceil.to_i32, bottom) if arms[3] == '1'
      if filled
        fill_path(SpritePath.new.circle(cx, cy, r))
      else
        stroke(SpritePath.new.circle(cx, cy, reach), t)
      end
    end
  end
end
