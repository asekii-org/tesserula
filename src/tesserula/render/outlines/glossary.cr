module Tesserula::Render::Glyphs
  # The registrations of one terminal: at most `CAPACITY`, the oldest
  # evicted first; registering a code point again makes it the newest.
  class Glossary
    CAPACITY = 1024

    @slots = {} of UInt32 => Registration
    @serial = 0_u64

    # Bumped by every change.
    getter generation = 0_u64

    def size : Int32
      @slots.size
    end

    def empty? : Bool
      @slots.empty?
    end

    def []?(cp : UInt32) : Registration?
      @slots[cp]?
    end

    # Width in cells of registered *cp* (nil when not registered).
    def width?(cp : UInt32) : Int32?
      @slots[cp]?.try(&.width)
    end

    protected def next_serial : UInt64
      @serial += 1
    end

    def add(reg : Registration) : Nil
      @slots.delete(reg.cp)
      @slots.delete(@slots.first_key) if @slots.size >= CAPACITY
      @slots[reg.cp] = reg
      @generation += 1
    end

    # Removes *cp* (every registration when nil).
    def clear(cp : UInt32? = nil) : Nil
      if cp
        return unless @slots.delete(cp)
      else
        return if @slots.empty?
        @slots.clear
      end
      @generation += 1
    end

    def each(& : Registration ->) : Nil
      @slots.each_value { |r| yield r }
    end
  end
end
