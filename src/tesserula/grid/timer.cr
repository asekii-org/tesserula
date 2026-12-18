module Tesserula::Grid
  # Returns a callback the surface runs later, once or repeatedly; made by
  # `Surface#after` and `Surface#every`.
  class Timer
    getter? cancelled = false

    # :nodoc:
    getter due : Float64

    # :nodoc:
    def initialize(@due : Float64, @interval : Float64?, @block : Proc(Nil))
    end

    # Keeps the timer from running again.
    def cancel : Nil
      @cancelled = true
    end

    # Runs the callback and returns whether the timer runs again.
    protected def fire(now : Float64) : Bool
      @block.call
      return false if @cancelled
      return false unless interval = @interval
      @due = Math.max(@due + interval, now)
      true
    end
  end
end
