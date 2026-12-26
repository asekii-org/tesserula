module Tesserula::Render
  # :nodoc:
  # A vector path in cell pixels for `SpriteCanvas`: subpaths of points,
  # cubic curves flattened as they are added.
  class SpritePath
    # Control distance of the cubic curve closest to a quarter circle.
    KAPPA = (Math.sqrt(2) - 1) * 4 / 3

    record Sub, points : Array({Float64, Float64}), closed : Bool

    getter subs = [] of Sub

    def move_to(x : Number, y : Number) : self
      @subs << Sub.new([{x.to_f, y.to_f}], false)
      self
    end

    def line_to(x : Number, y : Number) : self
      return move_to(x, y) if @subs.empty? || @subs.last.closed
      @subs.last.points << {x.to_f, y.to_f}
      self
    end

    def curve_to(x1 : Number, y1 : Number, x2 : Number, y2 : Number, x : Number, y : Number) : self
      pts = @subs.last.points
      x0, y0 = pts.last
      len = Math.hypot(x1 - x0, y1 - y0) + Math.hypot(x2 - x1, y2 - y1) + Math.hypot(x - x2, y - y2)
      n = (len / 2).ceil.to_i32.clamp(8, 64)
      (1..n).each do |i|
        t = i / n
        u = 1 - t
        a = u * u * u
        b = 3 * u * u * t
        c = 3 * u * t * t
        d = t * t * t
        pts << {a * x0 + b * x1 + c * x2 + d * x, a * y0 + b * y1 + c * y2 + d * y}
      end
      self
    end

    def close : self
      sub = @subs.last
      @subs[-1] = Sub.new(sub.points, true)
      self
    end

    # A closed circle of radius *r* around (*cx*, *cy*).
    def circle(cx : Number, cy : Number, r : Number) : self
      k = KAPPA * r
      move_to(cx + r, cy)
      curve_to(cx + r, cy + k, cx + k, cy + r, cx, cy + r)
      curve_to(cx - k, cy + r, cx - r, cy + k, cx - r, cy)
      curve_to(cx - r, cy - k, cx - k, cy - r, cx, cy - r)
      curve_to(cx + k, cy - r, cx + r, cy - k, cx + r, cy)
      close
    end
  end
end
