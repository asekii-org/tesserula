require "deque"

module Tesserula::Render
  # A rectangle in device pixels from the frame's top left.
  record Rect, x : Int32, y : Int32, w : Int32, h : Int32 do
    def right : Int32
      x + w
    end

    def bottom : Int32
      y + h
    end

    def empty? : Bool
      w <= 0 || h <= 0
    end

    def union(o : Rect) : Rect
      x0 = Math.min(x, o.x)
      y0 = Math.min(y, o.y)
      Rect.new(x0, y0, Math.max(right, o.right) - x0, Math.max(bottom, o.bottom) - y0)
    end

    def intersect(o : Rect) : Rect
      x0 = Math.max(x, o.x)
      y0 = Math.max(y, o.y)
      Rect.new(x0, y0, Math.min(right, o.right) - x0, Math.min(bottom, o.bottom) - y0)
    end

    def intersects?(o : Rect) : Bool
      !intersect(o).empty?
    end

    # The parts of this rectangle outside *o*: up to four bands.
    def minus(o : Rect) : Array(Rect)
      cut = intersect(o)
      return empty? ? [] of Rect : [self] if cut.empty?
      parts = [] of Rect
      parts << Rect.new(x, y, w, cut.y - y) if cut.y > y
      parts << Rect.new(x, cut.bottom, w, bottom - cut.bottom) if cut.bottom < bottom
      parts << Rect.new(x, cut.y, cut.x - x, cut.h) if cut.x > x
      parts << Rect.new(cut.right, cut.y, right - cut.right, cut.h) if cut.right < right
      parts
    end

    # The parts of *rects* outside all of *cuts*.
    def self.minus(rects : Array(Rect), cuts : Enumerable(Rect)) : Array(Rect)
      cuts.reduce(rects) { |acc, c| acc.flat_map(&.minus(c)) }
    end
  end

  # What changed in the frame: rectangles collected while a frame is
  # built, merged when it ends, and kept for the last frames so a back
  # buffer of a known age (EGL_EXT_buffer_age) can be brought up to date.
  class Damage
    # More rectangles than this become their bounding box.
    MAX_RECTS = 8
    # Frames remembered; older buffers are redrawn whole.
    HISTORY = 4
    # Damage covering more of the frame than this draws it whole: every
    # pass runs once per rectangle, which costs more than the pixels saved.
    FULL_SHARE = 0.5

    @rects = [] of Rect
    @full = true
    # The damage of the last frames, newest last (nil: the whole frame).
    @history = Deque(Array(Rect)?).new(HISTORY)
    @bounds = Rect.new(0, 0, 1, 1)

    def bounds : Rect
      @bounds
    end

    # A new frame size: the next frame is drawn whole and older buffers
    # are of no use.
    def resize(w : Int32, h : Int32) : Nil
      @bounds = Rect.new(0, 0, w, h)
      @history.clear
      full!
    end

    def full! : Nil
      @full = true
      @rects.clear
    end

    def full? : Bool
      @full
    end

    def empty? : Bool
      !@full && @rects.empty?
    end

    def add(x : Int32, y : Int32, w : Int32, h : Int32) : Nil
      return if @full
      r = Rect.new(x, y, w, h).intersect(@bounds)
      @rects << r unless r.empty?
    end

    # Rows *y0*...*y1* across the whole width.
    def band(y0 : Int32, y1 : Int32) : Nil
      add(0, y0, @bounds.w, y1 - y0)
    end

    # Ends the frame and returns its damage (nil: the whole frame, also
    # when most of it changed).
    def finish : Array(Rect)?
      frame = @full ? nil : most(merge(@rects))
      @history.shift if @history.size >= HISTORY
      @history << frame
      @rects = [] of Rect
      @full = false
      frame
    end

    # What a buffer last drawn *age* frames ago lacks, the frame just
    # finished included (nil: the whole frame, also when most of it).
    def since(age : Int32) : Array(Rect)?
      return nil if age <= 0 || age > @history.size
      all = [] of Rect
      (@history.size - age...@history.size).each do |i|
        return nil unless r = @history[i]
        all.concat(r)
      end
      most(merge(all))
    end

    # Nil when *rects* cover most of the frame.
    private def most(rects : Array(Rect)) : Array(Rect)?
      rects unless rects.sum(0_i64) { |r| r.w.to_i64 * r.h } > FULL_SHARE * @bounds.w * @bounds.h
    end

    # Joins touching rectangles of the same columns (rows of the grid) and
    # falls back to the bounding box when many remain.
    private def merge(rects : Array(Rect)) : Array(Rect)
      rects.sort_by! { |r| {r.x, r.w, r.y} }
      merged = [] of Rect
      rects.each do |r|
        if (last = merged.last?) && last.x == r.x && last.w == r.w && r.y <= last.bottom
          merged[-1] = last.union(r)
        else
          merged << r
        end
      end
      return merged if merged.size <= MAX_RECTS
      [merged.reduce { |a, b| a.union(b) }]
    end
  end
end
