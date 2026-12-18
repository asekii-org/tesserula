class Tesserula::Terminal::View
  # What the view shows at its top right in copy mode.
  private COPY_LABEL = " COPY "

  # The motion of each character typed, key, and letter held with ctrl.
  private COPY_TEXT = {
    'h' => CopyMotion::Left, 'j' => CopyMotion::Down, 'k' => CopyMotion::Up, 'l' => CopyMotion::Right,
    'w' => CopyMotion::WordNext, 'b' => CopyMotion::WordPrevious, 'e' => CopyMotion::WordEnd,
    '0' => CopyMotion::LineStart, '^' => CopyMotion::LineText, '$' => CopyMotion::LineEnd,
    'H' => CopyMotion::ViewTop, 'M' => CopyMotion::ViewMiddle, 'L' => CopyMotion::ViewBottom,
    'G' => CopyMotion::Bottom,
    '[' => CopyMotion::PreviousPrompt, '{' => CopyMotion::PreviousPrompt,
    ']' => CopyMotion::NextPrompt, '}' => CopyMotion::NextPrompt,
  }
  private COPY_KEYS = {
    Key::Left => CopyMotion::Left, Key::KPLeft => CopyMotion::Left,
    Key::Right => CopyMotion::Right, Key::KPRight => CopyMotion::Right,
    Key::Up => CopyMotion::Up, Key::KPUp => CopyMotion::Up,
    Key::Down => CopyMotion::Down, Key::KPDown => CopyMotion::Down,
    Key::Home => CopyMotion::LineStart, Key::KPHome => CopyMotion::LineStart,
    Key::End => CopyMotion::LineEnd, Key::KPEnd => CopyMotion::LineEnd,
    Key::PageUp => CopyMotion::PageUp, Key::KPPageUp => CopyMotion::PageUp,
    Key::PageDown => CopyMotion::PageDown, Key::KPPageDown => CopyMotion::PageDown,
  }
  private COPY_CTRL = {
    'u' => CopyMotion::HalfPageUp, 'd' => CopyMotion::HalfPageDown,
    'b' => CopyMotion::PageUp, 'f' => CopyMotion::PageDown,
  }
  # The most a count typed before a motion can be.
  private MAX_COUNT = 99_999

  # The count typed so far, whether a `g` waits for its second, and whether
  # the search goes up.
  @count = 0
  @copy_g = false
  @search_back = true

  # Returns whether copy mode is on.
  getter? copying = false

  # Starts copy mode: a cursor moves over the history and the screen with vi's
  # keys. `v`, `V` and Ctrl+V select characters, lines or a block, `y` or
  # Return copies and ends it, `/` and `?` search down and up, `n` and `N` go
  # to further matches, Escape drops the selection or ends it, `q` ends it.
  #
  # `Terminal#start_copy_mode` and `Terminal#move_copy_cursor` do the same
  # without keys.
  def start_copy_mode : Nil
    return if @closed || copying?
    close_search if searching?
    @copying = true
    @count = 0
    @copy_g = false
    @search_back = true
    @terminal.start_copy_mode
    redraw
  end

  # Ends copy mode, its selection and its search, and shows the screen again.
  def stop_copy_mode : Nil
    return unless copying?
    leave_copy_mode
    @terminal.scroll_to_bottom
  end

  private def leave_copy_mode : Nil
    @copying = false
    @selecting = false
    close_search
    @terminal.stop_copy_mode
    @terminal.clear_selection
    redraw
  end

  # Copies the selection and ends copy mode; false when nothing is selected.
  private def copy_out : Bool
    text = @terminal.selected_text
    if text
      selected(text)
      @region.surface.copy(text)
    end
    stop_copy_mode
    !text.nil?
  end

  private def copy_move(motion : CopyMotion) : Nil
    @terminal.move_copy_cursor(motion, Math.max(@count, 1))
  end

  # Runs copy mode's keys that type nothing; returns whether *key* is one.
  private def copy_key(key : KeyEvent) : Bool
    if code = key.key
      if motion = COPY_KEYS[code]?
        copy_move(motion)
      elsif code.escape?
        @terminal.selection? ? @terminal.clear_selection : stop_copy_mode
      elsif code.return? || code.kp_enter?
        copy_out
      else
        return false
      end
    else
      mods = key.mods
      return false unless mods.control? && !mods.shift? && !mods.alt? && !mods.super?
      letter = key.code.unsafe_chr
      if motion = COPY_CTRL[letter]?
        copy_move(motion)
      elsif letter == 'v'
        @terminal.select_from_copy_cursor(SelectionKind::Block)
      elsif letter == 'c'
        stop_copy_mode
      else
        return false
      end
    end
    @count = 0
    @copy_g = false
    true
  end

  # Runs the characters of *text* as copy mode's keys.
  private def copy_text(text : String) : Nil
    text.each_char_with_index do |char, i|
      return unless copying?
      second_g = @copy_g
      @copy_g = false
      if char.in?('1'..'9') || (char == '0' && @count > 0)
        @count = Math.min(@count * 10 + char.to_i, MAX_COUNT)
        next
      end
      if motion = COPY_TEXT[char]?
        copy_move(motion)
      else
        case char
        when 'g'      then second_g ? copy_move(CopyMotion::Top) : (@copy_g = true)
        when 'v'      then @terminal.select_from_copy_cursor(SelectionKind::Chars)
        when 'V'      then @terminal.select_from_copy_cursor(SelectionKind::Lines)
        when 'y'      then copy_out
        when 'q'      then stop_copy_mode
        when 'n', 'N' then Math.max(@count, 1).times { break unless @terminal.find_from_copy_cursor(@search_back == (char == 'n')) }
        when '/', '?'
          @search_back = char == '?'
          @count = 0
          open_search
          # The rest of the same text is the query.
          rest = text[(i + 1)..]
          type_query(rest) unless rest.empty?
          return
        end
      end
      @count = 0
    end
  end

  # Writes `COPY_LABEL` over the top right of *canvas*.
  private def draw_copy_label(canvas : Grid::Canvas) : Nil
    return if canvas.cols < COPY_LABEL.size || canvas.rows == 0
    Grid::Painter.new(canvas, @region.surface.styles, label_style).text(canvas.cols - COPY_LABEL.size, 0, COPY_LABEL,
      label_style.with(bold: true))
  end
end
