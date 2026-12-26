require "./easing"

module Tesserula::Render
  # Holds when a group of a `ShaderPipeline` runs and how far it is. Times are
  # in milliseconds.
  struct Timing
    # Returns the events that turn the group on.
    property start = [] of String
    # Returns the events that turn it off.
    property stop = [] of String
    # Returns the events that turn it on when off and off when on.
    property toggle = [] of String
    # Returns the time after a start at which the group turns off by itself.
    property stop_after : Float64?
    # Returns how long the progress takes from 0.0 to 1.0.
    property duration : Float64?
    # Returns how long the progress takes back to 0.0 after a stop.
    property reverse : Float64?
    # Returns how often the progress goes up and down.
    property loops = 1
    # Returns the time between two frames while the group runs, 0.0 for none.
    property step = 50.0
    property curve : Easing = Easing::NAMED["linear"]
    # Returns whether the group runs along with the one before it.
    property? attach = false

    def initialize
    end

    # Returns whether events turn the group on, so it is off at first.
    def triggered? : Bool
      !@start.empty? || !@toggle.empty?
    end

    # Returns whether the group always runs.
    def constant? : Bool
      !triggered? && !attach?
    end
  end

  # Follows a `Timing` through events and time.
  class Animation
    private enum Phase
      Off
      Up
      Full
      Down
    end

    getter timing : Timing

    @phase = Phase::Off
    # The level at `@since`; it moves from there at the speed of the phase.
    @from = 0.0
    @since = 0.0
    @stop_at : Float64? = nil
    @rounds = 0

    def initialize(@timing : Timing)
    end

    # Returns whether the group is drawn.
    def active? : Bool
      @timing.constant? || !@phase.off?
    end

    # Takes the *events* since the last frame, in order, at the time *now*.
    def advance(now : Float64, events : Array(String)) : Nil
      return unless @timing.triggered?
      settle(now)
      return if events.empty?
      if events.any? { |event| @timing.toggle.includes?(event) }
        @phase.off? || @phase.down? ? begin_at(now) : halt(now)
        return
      end
      # Losing the focus wins over whatever else happened in the frame.
      late, early = events.partition(&.ends_with?("focus-out"))
      {early, late}.each do |list|
        list.each do |event|
          if @timing.start.includes?(event)
            begin_at(now)
          elsif @timing.stop.includes?(event)
            halt(now)
          end
        end
      end
      settle(now)
    end

    # Returns the eased progress at *now*, 0.0 for a group without a duration.
    def progress(now : Float64) : Float64
      @phase.off? ? 0.0 : @timing.curve.at(level(now))
    end

    # Returns when the group needs its next frame after one drawn at *drawn*,
    # or `nil` when it needs none by itself.
    def next_frame(drawn : Float64) : Float64?
      return unless active?
      {(drawn + @timing.step if @timing.step > 0.0), boundary}.each.compact_map(&.itself).min?
    end

    private def begin_at(now : Float64) : Nil
      # What is on its way down, or fades out when it stops, goes up from
      # where it is; anything else starts over.
      @from = @phase.down? || @timing.reverse ? level(now) : 0.0
      @phase = Phase::Up
      @since = now
      @rounds = 0
      @stop_at = @timing.stop_after.try { |after| now + after }
    end

    private def halt(now : Float64) : Nil
      return if @phase.off? || @phase.down? || @rounds > 0
      @from = level(now)
      @since = now
      @stop_at = nil
      @phase = @timing.reverse ? Phase::Down : Phase::Off
    end

    private def level(now : Float64) : Float64
      case @phase
      in .off?  then 0.0
      in .full? then 1.0
      in .up?
        return 0.0 unless duration = @timing.duration
        duration <= 0.0 ? 1.0 : (@from + (now - @since) / duration).clamp(0.0, 1.0)
      in .down?
        reverse = @timing.reverse || 0.0
        reverse <= 0.0 ? 0.0 : (@from - (now - @since) / reverse).clamp(0.0, 1.0)
      end
    end

    # Returns when the phase ends by itself.
    private def boundary : Float64?
      case @phase
      in .off?  then nil
      in .full? then @stop_at
      in .up?
        full = @timing.duration.try { |duration| @since + (1.0 - @from) * duration }
        {full, @stop_at}.each.compact_map(&.itself).min?
      in .down? then @since + @from * (@timing.reverse || 0.0)
      end
    end

    # Moves through every phase that ended by *now*.
    private def settle(now : Float64) : Nil
      while (at = boundary) && at <= now
        case @phase
        in .off?  then return
        in .full? then halt(at)
        in .up?
          if (stop = @stop_at) && stop <= at
            halt(at)
          else
            @from = 1.0
            @since = at
            @phase = @rounds > 0 ? Phase::Down : Phase::Full
          end
        in .down?
          @from = 0.0
          @since = at
          @rounds += 1
          @phase = @rounds < @timing.loops ? Phase::Up : Phase::Off
        end
      end
    end
  end
end
