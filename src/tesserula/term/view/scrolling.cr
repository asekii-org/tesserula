class Tesserula::Terminal::View
  # The slowest speed a glide goes on at, in rows per millisecond, the time it
  # takes to slow to about a third, and the time between its steps.
  private GLIDE_MIN      = 0.002
  private GLIDE_FRICTION = 325.0
  private GLIDE_STEP     =    16
  # Fingers that rested this many milliseconds before lifting do not glide.
  private GLIDE_PAUSE = 100.0

  # Returns whether the wheel and the touchpad scroll the history.
  property? scroll_history = true
  # Returns the rows a notch of the wheel scrolls.
  property wheel_rows : Int32 = 3
  # Returns whether a touchpad scrolls by pixels and glides on after the
  # fingers lift, instead of by whole rows.
  property? smooth_scroll = true
  # Returns whether typing and pasting scroll the view back to the screen.
  property? follow_input = true

  # Rows of the wheel or touchpad that do not make a whole one yet.
  @pending_rows = 0.0
  # The part of a row the view is scrolled by beyond its top row, which it
  # holds for.
  @fraction = 0.0
  @fraction_top = 0
  # Rows per millisecond into the history, and when the fingers last moved.
  @velocity = 0.0
  @scrolled_at = 0.0
  @glide : Grid::Timer? = nil

  private def scroll(ev : Grid::Event::Scroll) : Nil
    stop_glide
    return if !scroll_history? || @terminal.alternate_screen?
    ev.stop
    # A gesture beginning or fingers resting only stop a glide.
    return if ev.dx == 0 && ev.dy == 0 && !ev.ended?
    if !ev.precise?
      scroll_rows(ev.dy * wheel_rows)
    elsif !smooth_scroll?
      scroll_rows(ev.dy)
      @pending_rows = 0.0 if ev.ended?
    elsif ev.ended?
      start_glide
    else
      now = Tesserula.now_ms
      elapsed = now - @scrolled_at
      speed = -ev.dy / Math.max(elapsed, 1.0)
      @velocity = elapsed < GLIDE_PAUSE ? 0.7 * speed + 0.3 * @velocity : 0.0
      @scrolled_at = now
      scroll_by(-ev.dy)
    end
  end

  # Scrolls the whole rows of *rows*, down when positive, and keeps the rest.
  private def scroll_rows(rows : Float64) : Nil
    @pending_rows += rows
    whole = @pending_rows.trunc.to_i
    @pending_rows -= whole
    @terminal.scroll_view(-whole) unless whole == 0
  end

  # Scrolls the view *rows* into the history, by part of a row too; returns
  # whether it moved.
  private def scroll_by(rows : Float64) : Bool
    at = @terminal.view_offset + fraction
    to = (at + rows).clamp(0.0, @terminal.history_size.to_f)
    return false if to == at
    whole = to.floor.to_i
    @terminal.scroll_view(whole - @terminal.view_offset) unless whole == @terminal.view_offset
    @fraction = to - whole
    @fraction_top = @terminal.view_top
    @shifted = true
    @region.surface.invalidate
    true
  end

  # The part of a row the view is drawn scrolled by, 0.0 once something else
  # moved it.
  private def fraction : Float64
    @terminal.view_top == @fraction_top && !@terminal.alternate_screen? ? @fraction : 0.0
  end

  # Scrolls on at the speed the fingers left with, slowing down until it stops
  # or reaches an end of the history.
  private def start_glide : Nil
    return if @velocity.abs < GLIDE_MIN || Tesserula.now_ms - @scrolled_at > GLIDE_PAUSE
    slowing = Math.exp(-GLIDE_STEP / GLIDE_FRICTION)
    @glide = @region.surface.every(GLIDE_STEP) do
      @velocity *= slowing
      stop_glide unless @velocity.abs >= GLIDE_MIN && scroll_by(@velocity * GLIDE_STEP)
    end
  end

  private def stop_glide : Nil
    @glide.try &.cancel
    @glide = nil
  end

  # Shows the screen again when *ev* types something.
  private def follow(ev : Grid::Event) : Nil
    return if !follow_input? || capturing?
    if ev.is_a?(Grid::Event::Input)
      return if ev.key.action.release?
      key = ev.key.key
      return unless key && (key.return? || key.kp_enter? || key.backspace? || key.tab?)
    end
    stop_glide
    @fraction = 0.0
    @shifted = true
    @region.surface.invalidate
    @terminal.scroll_to_bottom
  end

  # The column and row of the region *ev* points at, as the terminal shows them
  # while scrolled by part of a row.
  private def pointed(ev : Grid::Event::Pointer) : {Int32, Int32}
    part = fraction
    return {ev.x, ev.y} if part == 0.0 || ev.y >= @terminal.rows
    {ev.x, (ev.y + ev.py - part).floor.to_i}
  end

  # The view moved down by the part of a row it is scrolled by, the row above
  # it in the gap; nil when it is at a whole row.
  private def scroll_shift(t : Terminal) : Grid::Shift?
    surface = @region.surface
    offset = (fraction * surface.cell_pixels[1] * surface.scale).round.to_i
    return if offset == 0
    edge = Array(Grid::Cell).new(t.cols) { Grid::Cell.new }
    if ref = t.shown_screen.list.offset(t.view_ref(0), -1)
      Math.min(edge.size, ref.page.cols).times { |x| edge[x] = edge_cell(ref, x, true) }
    end
    Grid::Shift.new(0, 0, t.cols, t.rows, 0, offset, edge)
  end
end
