class Tesserula::View
  # Returns the actions a view adds to its region: name, default keys, title
  # and description. The names start with `terminal.`.
  ACTIONS = {
    {"copy", "ctrl+shift+c", "Copy", "Copy the selected text to the clipboard"},
    {"paste", "ctrl+shift+v", "Paste", "Paste the clipboard"},
    {"select_all", "ctrl+shift+a", "Select all", "Select the history and the screen"},
    {"search", "ctrl+shift+f", "Search", "Search the history and the screen"},
    {"copy_mode", "ctrl+shift+space", "Copy mode", "Select text with the keyboard"},
    {"hints", "ctrl+shift+e", "Hints", "Label links, paths and hashes to open or copy"},
    {"scroll_line_up", "ctrl+shift+up", "Scroll up a line", "Scroll the history up a line"},
    {"scroll_line_down", "ctrl+shift+down", "Scroll down a line", "Scroll the history down a line"},
    {"scroll_page_up", "shift+page_up", "Scroll up a page", "Scroll the history up a page"},
    {"scroll_page_down", "shift+page_down", "Scroll down a page", "Scroll the history down a page"},
    {"scroll_top", "ctrl+shift+home", "Scroll to the top", "Scroll to the top of the history"},
    {"scroll_bottom", "ctrl+shift+end", "Scroll to the bottom", "Scroll to the bottom of the history"},
    {"previous_prompt", "ctrl+shift+z", "Previous prompt", "Scroll to the prompt above"},
    {"next_prompt", "ctrl+shift+x", "Next prompt", "Scroll to the prompt below"},
    {"previous_mark", "ctrl+shift+k", "Previous mark", "Scroll to the mark above"},
    {"next_mark", "ctrl+shift+j", "Next mark", "Scroll to the mark below"},
    {"copy_last_output", "ctrl+shift+g", "Copy last output", "Copy what the last command printed"},
  }

  # Returns the `ACTIONS` that take the argument `count`, how many lines or
  # pages to scroll, 1 when left out.
  COUNTED = {"scroll_line_up", "scroll_line_down", "scroll_page_up", "scroll_page_down"}

  # Presses at one cell within this many milliseconds count as one click
  # more: two select words, three lines.
  private PRESS_TIME = 400.0
  # How often a drag held past the top or bottom edge scrolls on, in
  # milliseconds.
  private EDGE_MS = 40

  # Returns whether dragging with the left button selects text: words after a
  # double click, lines after a triple click, a block with alt held.
  property? selectable = true
  # Returns whether text goes to the clipboard as soon as the mouse selected
  # it.
  property? copy_on_select = false

  @selection_handlers = [] of Proc(String, Nil)
  # The last press: cell, time and how many in a row.
  @pressed : {Int32, Int32, Float64, Int32}? = nil
  # Whether the left button is held for a selection, and whether the pointer
  # moved since.
  @selecting = false
  @dragged = false
  # Scrolls while a drag is held past an edge, with the rows it is past it
  # (negative above the top) and its column.
  @edge_timer : Grid::Timer? = nil
  @edge = {0, 0}

  # Calls *block* with the text the user selected, by the mouse or in copy
  # mode; it is the primary selection already.
  def on_selection(&block : String ->) : Nil
    @selection_handlers << ->(text : String) { block.call(text); nil }
  end

  # Copies the selected text to the clipboard; returns false when nothing is
  # selected.
  def copy_selection : Bool
    return false unless text = @terminal.selected_text
    @region.surface.copy(text)
    true
  end

  private def add_actions : Nil
    ACTIONS.each do |(name, keys, title, description)|
      full = "terminal.#{name}"
      if COUNTED.includes?(name)
        @region.action(full, description, title: title, category: "Terminal", args: {"count" => "integer?"}) do |c|
          count = c["count"]
          run(name, count.is_a?(Int64) ? count.clamp(Int32::MIN, Int32::MAX).to_i : 1)
        end
      else
        @region.action(full, description, title: title, category: "Terminal") { run(name) }
      end
      @region.surface.bind_default(keys, full)
    end
  end

  # Runs the action `terminal.`*name* of `ACTIONS` on this view, *count* times
  # for the `COUNTED` ones; returns false for an unknown *name* and a count
  # below 1. Jumps with no prompt or mark to go to, and copies with nothing to
  # copy, do nothing.
  #
  # ```
  # view.run("scroll_page_up", 2)
  # ```
  def run(name : String, count : Int32 = 1) : Bool
    t = @terminal
    return false if count < 1 && COUNTED.includes?(name)
    case name
    when "copy"             then return copying? ? copy_out : copy_selection
    when "paste"            then @region.surface.paste
    when "select_all"       then t.select_all
    when "search"           then searching? ? close_search : open_search
    when "copy_mode"        then copying? ? stop_copy_mode : start_copy_mode
    when "hints"            then hinting? ? stop_hints : start_hints
    when "scroll_line_up"   then t.scroll_view(count)
    when "scroll_line_down" then t.scroll_view(-count)
    when "scroll_page_up"   then t.scroll_view((t.rows - 1) * count)
    when "scroll_page_down" then t.scroll_view((1 - t.rows) * count)
    when "scroll_top"       then t.scroll_view(t.history_size)
    when "scroll_bottom"    then t.scroll_to_bottom
    when "previous_prompt"  then t.scroll_to_prompt(-1)
    when "next_prompt"      then t.scroll_to_prompt(1)
    when "previous_mark"    then t.scroll_to_mark(-1)
    when "next_mark"        then t.scroll_to_mark(1)
    when "copy_last_output" then t.last_command_output.try { |text| @region.surface.copy(text) }
    else                         return false
    end
    true
  end

  private def press(ev : Grid::Event::Press) : Nil
    stop_glide
    @dragged = false
    if ev.button == 2 && selectable?
      @region.surface.paste_selection
      return
    end
    return unless ev.button == 1 && ev.y < @terminal.rows && (selectable? || copying?)
    x, y = pointed(ev)
    y = Math.max(y, 0)
    x = text_column(x, y)
    @selecting = true
    if copying?
      @terminal.clear_selection
      @terminal.place_copy_cursor(x, y)
      return
    end
    now = Tesserula.now_ms
    last = @pressed
    count = last && last[0] == ev.col && last[1] == ev.row && now - last[2] <= PRESS_TIME ? last[3] % 3 + 1 : 1
    @pressed = {ev.col, ev.row, now, count}
    kind = case count
           when 2 then Terminal::SelectionKind::Words
           when 3 then Terminal::SelectionKind::Lines
           else        ev.mods.alt? ? Terminal::SelectionKind::Block : Terminal::SelectionKind::Chars
           end
    @terminal.select(x, y, kind)
  end

  private def drag(ev : Grid::Event::Motion) : Nil
    return unless @selecting
    return if !@dragged && (last = @pressed) && !copying? && last[0] == ev.col && last[1] == ev.row
    @dragged = true
    x, y = pointed(ev)
    x = text_column(x, y)
    if copying?
      @terminal.select_from_copy_cursor(ev.mods.alt? ? Terminal::SelectionKind::Block : Terminal::SelectionKind::Chars) unless @terminal.selection?
      @terminal.place_copy_cursor(x, y)
    else
      @terminal.extend_selection(x, y)
    end
    past = ev.y < 0 ? ev.y : Math.max(ev.y - @terminal.rows + 1, 0)
    @edge = {past, x}
    if past == 0
      stop_edge_scroll
    else
      @edge_timer ||= @region.surface.every(EDGE_MS) { scroll_edge }
    end
  end

  # Scrolls on past the edge, faster the farther the pointer is, and takes the
  # selection along.
  private def scroll_edge : Nil
    return stop_edge_scroll unless @selecting
    past, x = @edge
    y = past < 0 ? 0 : @terminal.rows - 1
    if copying?
      @terminal.place_copy_cursor(x, y + past)
    else
      @terminal.scroll_view(-past)
      @terminal.extend_selection(x, y)
    end
  end

  private def stop_edge_scroll : Nil
    @edge_timer.try &.cancel
    @edge_timer = nil
  end

  private def release(ev : Grid::Event::Release) : Nil
    return unless ev.button == 1 && @selecting
    @selecting = false
    stop_edge_scroll
    if !copying? && !@dragged && @pressed.try(&.[3]) == 1
      @terminal.clear_selection
    elsif text = @terminal.selected_text
      selected(text)
      @region.surface.copy(text) if copy_on_select? && !copying?
    end
  end

  private def selected(text : String) : Nil
    @region.surface.select(text)
    @selection_handlers.each &.call(text)
  end

  # The terminal's column at column *x*, row *y* of the region: double width
  # rows show one in two.
  private def text_column(x : Int32, y : Int32) : Int32
    double?(y) ? x // 2 : x
  end

  # The region's column of the terminal's column *x* of row *y*.
  private def grid_column(x : Int32, y : Int32) : Int32
    double?(y) ? x * 2 : x
  end

  private def double?(y : Int32) : Bool
    0 <= y < @terminal.rows && !(@terminal.view_ref(y).flags & Terminal::RowFlags::SIZE).none?
  end
end
