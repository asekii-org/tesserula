module Tesserula::Render
  # Returns the eased value of a progress from 0.0 to 1.0, as the CSS timing
  # functions do.
  #
  # ```
  # Tesserula::Render::Easing.parse("ease-out").at(0.5) # => 0.68...
  # ```
  struct Easing
    enum Kind
      Bezier
      Linear
      Steps
    end

    NAMED = {
      "linear"      => new(Kind::Linear, [0.0, 1.0]),
      "ease"        => new(Kind::Bezier, [0.25, 0.1, 0.25, 1.0]),
      "ease-in"     => new(Kind::Bezier, [0.42, 0.0, 1.0, 1.0]),
      "ease-out"    => new(Kind::Bezier, [0.0, 0.0, 0.58, 1.0]),
      "ease-in-out" => new(Kind::Bezier, [0.42, 0.0, 0.58, 1.0]),
      "step-start"  => new(Kind::Steps, [1.0, 1.0]),
      "step-end"    => new(Kind::Steps, [1.0, 0.0]),
    }

    getter kind : Kind

    # :nodoc:
    def initialize(@kind : Kind, @values : Array(Float64))
    end

    # Returns the curve named or written in *source*: a CSS name,
    # `cubic-bezier(x1, y1, x2, y2)`, `linear(p0, p1, …)` or
    # `steps(n, start|end)`. Raises `ArgumentError` for anything else.
    def self.parse(source : String) : Easing
      source = source.strip
      if named = NAMED[source]?
        return named
      end
      match = source.match(/\A(cubic-bezier|linear|steps)\s*\((.*)\)\z/)
      raise ArgumentError.new("unknown curve #{source.inspect}") unless match
      args = match[2].split(',').map(&.strip)
      case match[1]
      when "cubic-bezier"
        values = numbers(args, source)
        raise ArgumentError.new("cubic-bezier needs 4 numbers") unless values.size == 4
        raise ArgumentError.new("cubic-bezier needs x from 0 to 1") unless 0.0 <= values[0] <= 1.0 && 0.0 <= values[2] <= 1.0
        new(Kind::Bezier, values)
      when "linear"
        values = numbers(args, source)
        raise ArgumentError.new("linear needs at least 2 numbers") if values.size < 2
        new(Kind::Linear, values)
      else
        count = args[0].to_i?
        side = args[1]? || "end"
        unless count && count > 0 && args.size <= 2 && side.in?("start", "end")
          raise ArgumentError.new("steps needs a positive count, then start or end")
        end
        new(Kind::Steps, [count.to_f, side == "start" ? 1.0 : 0.0])
      end
    end

    private def self.numbers(args : Array(String), source : String) : Array(Float64)
      args.map { |arg| arg.to_f? || raise ArgumentError.new("#{arg.inspect} in #{source.inspect} is not a number") }
    end

    # Returns the eased value at *progress*.
    def at(progress : Float64) : Float64
      x = progress.clamp(0.0, 1.0)
      case @kind
      in .bezier? then bezier(x)
      in .linear?
        place = x * (@values.size - 1)
        index = Math.min(place.to_i, @values.size - 2)
        @values[index] + (@values[index + 1] - @values[index]) * (place - index)
      in .steps?
        return 1.0 if x >= 1.0
        count, first = @values[0], @values[1]
        Math.min((x * count).floor + first, count) / count
      end
    end

    # Bisection: x(t) only grows, since both x are in 0..1.
    private def bezier(x : Float64) : Float64
      return x if x <= 0.0 || x >= 1.0
      low, high = 0.0, 1.0
      24.times do
        mid = (low + high) / 2.0
        if cubic(@values[0], @values[2], mid) < x
          low = mid
        else
          high = mid
        end
      end
      cubic(@values[1], @values[3], (low + high) / 2.0)
    end

    private def cubic(a : Float64, b : Float64, t : Float64) : Float64
      s = 1.0 - t
      3.0 * s * s * t * a + 3.0 * s * t * t * b + t * t * t
    end
  end
end
