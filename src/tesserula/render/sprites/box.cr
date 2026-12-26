require "./shapes"

module Tesserula::Render
  # Box Drawing, U+2500–U+257F. Lines are named by the styles of their arms
  # up, right, down and left: 0 none, 1 light, 2 heavy, 3 double.
  class SpriteCanvas
    private NONE   = 0
    private LIGHT  = 1
    private HEAVY  = 2
    private DOUBLE = 3

    sprites(0x2500, %w(0101 0202 1010 2020)) { |arms| lines(arms) }
    sprite(0x2504..0x250B) { |i| dashes(3 + i // 4, i.odd? ? heavy : light, i & 2 != 0, Math.max(4, light)) }
    sprites(0x250C, %w(
      0110 0210 0120 0220 0011 0012 0021 0022 1100 1200 2100 2200 1001 1002 2001 2002
      1110 1210 2110 1120 2120 2210 1220 2220 1011 1012 2011 1021 2021 2012 1022 2022
      0111 0112 0211 0212 0121 0122 0221 0222 1101 1102 1201 1202 2101 2102 2201 2202
      1111 1112 1211 1212 2111 1121 2121 2112 2211 1122 1221 2212 1222 2122 2221 2222
    )) { |arms| lines(arms) }
    sprite(0x254C..0x254F) { |i| dashes(2, i.odd? ? heavy : light, i >= 2, i == 0 ? light : heavy) }
    sprites(0x2550, %w(
      0303 3030 0310 0130 0330 0013 0031 0033 1300 3100 3300 1003 3001 3003
      1310 3130 3330 1013 3031 3033 0313 0131 0333 1303 3101 3303 1313 3131 3333
    )) { |arms| lines(arms) }
    sprite(0x256D..0x2570) { |i| arc(i >= 2, i == 1 || i == 2) }
    sprite(0x2571..0x2572) { |i| diagonal(i == 0) }
    sprite(0x2573) { compose("╱╲") }
    sprites(0x2574, %w(0001 1000 0100 0010 0002 2000 0200 0020 0201 1020 0102 2010)) { |arms| lines(arms) }

    # Lines from the middle of the cell to the edges.
    private def lines(arms : String) : Nil
      up, right, down, left = StaticArray(Int32, 4).new { |i| arms[i].to_i }
      arm(up, down, left, right, vertical: true, outward: false)
      arm(right, left, up, down, vertical: false, outward: true)
      arm(down, up, left, right, vertical: true, outward: true)
      arm(left, right, up, down, vertical: false, outward: false)
    end

    # One arm of `#lines`, towards the end (*outward*) or the start of its axis,
    # crossed by the arms *before* and *after* it. It reaches the far side of
    # the lines it crosses or ends, the near side of a light line passing by.
    private def arm(style : Int32, opposite : Int32, before : Int32, after : Int32, vertical : Bool,
                    outward : Bool) : Nil
      return if style == NONE
      length, breadth = vertical ? {@height, @width} : {@width, @height}
      near = side(length, LIGHT, outward)
      joint = if before == HEAVY || after == HEAVY
                side(length, HEAVY, !outward)
              elsif before != after || style == opposite
                side(length, before == DOUBLE || after == DOUBLE ? DOUBLE : LIGHT, !outward)
              else
                before == NONE ? side(length, LIGHT, !outward) : near
              end
      lo, hi = band(breadth, style)
      if style == DOUBLE
        inner_lo, inner_hi = band(breadth, LIGHT)
        rail(lo, inner_lo, before == DOUBLE ? near : joint, vertical, outward)
        rail(inner_hi, hi, after == DOUBLE ? near : joint, vertical, outward)
      else
        rail(lo, hi, joint, vertical, outward)
      end
    end

    # The box *lo* to *hi* across, from *joint* to the edge along.
    private def rail(lo : Int32, hi : Int32, joint : Int32, vertical : Bool, outward : Bool) : Nil
      from, to = outward ? {joint, vertical ? @height : @width} : {0, joint}
      vertical ? box(lo, from, hi, to) : box(from, lo, to, hi)
    end

    # Start and end of a middle line of *style* across *size* pixels.
    private def band(size : Int32, style : Int32) : {Int32, Int32}
      if style == DOUBLE
        lo, hi = band(size, LIGHT)
        return {Math.max(0, lo - light), hi + light}
      end
      thick = style == HEAVY ? heavy : light
      lo = Math.max(0, size - thick) // 2
      {lo, lo + thick}
    end

    private def side(size : Int32, style : Int32, high : Bool) : Int32
      band(size, style)[high ? 1 : 0]
    end

    # *count* dashes *thick* wide with gaps of up to *gap*: half a gap at
    # each end of a horizontal line, a whole one below a vertical line.
    private def dashes(count : Int32, thick : Int32, vertical : Bool, gap : Int32) : Nil
      length, breadth = vertical ? {@height, @width} : {@width, @height}
      return lines(vertical ? "1010" : "0101") if length < 2 * count
      gap = Math.min(gap, length // (2 * count))
      dash, extra = (length - count * gap).divmod(count)
      lo = Math.max(0, breadth - thick) // 2
      at = vertical ? 0 : gap // 2
      count.times do |i|
        to = at + dash + (i < extra ? 1 : 0)
        vertical ? box(lo, at, lo + thick, to) : box(at, lo, to, lo + thick)
        at = to + gap
      end
    end

    # A rounded corner joining the edge above (*top*) or below with the one
    # left (*left*) or right.
    private def arc(top : Bool, left : Bool) : Nil
      t = light
      cx = Math.max(0, @width - t) // 2 + t / 2
      cy = Math.max(0, @height - t) // 2 + t / 2
      r = Math.min(@width, @height) / 2
      s = 0.25
      sy = top ? -1 : 1
      sx = left ? -1 : 1
      path = SpritePath.new
        .move_to(cx, top ? 0 : @height)
        .line_to(cx, cy + sy * r)
        .curve_to(cx, cy + sy * s * r, cx + sx * s * r, cy, cx + sx * r, cy)
        .line_to(left ? 0 : @width, cy)
      stroke(path, t)
    end

    # The diagonal from the upper right to the lower left (*rising*) or from
    # the upper left to the lower right, overshooting the corners so
    # neighbors join.
    private def diagonal(rising : Bool) : Nil
      sx = 0.5 * Math.min(1.0, @width / @height)
      sy = 0.5 * Math.min(1.0, @height / @width)
      x0, x1 = -sx, @width + sx
      x0, x1 = x1, x0 if rising
      line(x0, -sy, x1, @height + sy, light)
    end
  end
end
