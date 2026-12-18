class Tesserula::Terminal::View
  # The line at the region's bottom the query is typed on.
  @prompt : Grid::Region? = nil
  @query = ""
  @found = true

  # Returns whether the search prompt is open.
  getter? searching = false

  # Opens the search prompt on the region's last row: what is typed is
  # searched for from the bottom up, Return and Up go to the match above,
  # Shift+Return and Down to the one below, Escape ends it.
  #
  # `Terminal#search` searches without the prompt.
  def open_search : Nil
    return if @closed || searching?
    @searching = true
    @query = ""
    @found = true
    prompt = @prompt ||= @region.add("#{@region.name}.search", background: label_style) { |w, h| {0, h - 1, w, 1} }
    prompt.visible = true
    prompt.raise_to_top
    paint_prompt
    redraw
  end

  # Closes the search prompt and ends the search; the view stays where it is.
  def close_search : Nil
    hide_prompt
    @terminal.clear_search
  end

  private def hide_prompt : Nil
    return unless searching?
    @searching = false
    @prompt.try { |prompt| prompt.visible = false }
    redraw
  end

  # Runs the prompt's keys; returns whether *key* is one.
  private def search_key(key : KeyEvent) : Bool
    case key.key
    when Key::Escape
      close_search
    when Key::Return, Key::KPEnter
      if copying?
        hide_prompt
        @terminal.find_from_copy_cursor(@search_back)
      else
        step(!key.mods.shift?)
      end
    when Key::Up   then step(true)
    when Key::Down then step(false)
    when Key::Backspace
      @query = @query.rchop
      research
    else
      return false
    end
    true
  end

  private def type_query(text : String) : Nil
    @query += text
    research
  end

  private def step(back : Bool) : Nil
    @found = @query.empty? || @terminal.search_next(back)
    paint_prompt
  end

  private def research : Nil
    if @query.empty?
      @terminal.clear_search
      @found = true
    else
      @found = @terminal.search(@query)
    end
    paint_prompt
  end

  private def paint_prompt : Nil
    @prompt.try &.paint do |p|
      p.clear
      p.text(1, 0, "Search: #{@query}#{"  (not found)" unless @found}")
    end
  end

  private def label_style : Grid::Style
    Grid::Style.new(MATCH_COLOR, MATCH_BACKGROUND)
  end
end
