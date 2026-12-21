# Captures: the terminal as the escape sequences that recreate it.
class Tesserula::VT::Emulator
  # Returns the screen in use, with the history above it unless *history* is
  # false, as the escape sequences that recreate it when fed to an emulator
  # of a fresh terminal of the same size: rows, styles, hyperlinks, wide and
  # sized text, line sizes, shell integration marks, the cursor, its pen,
  # visibility and shape.
  #
  # With *state*, they recreate all a mirror of the program needs: the titles,
  # the main screen and, when in use, the alternate screen above it, the
  # keyboard protocol flags, the modes that differ from their power-on values
  # and the margins.
  #
  # ```
  # copy = Tesserula::VT::Emulator.new(Tesserula::Terminal.new(term.cols, term.rows))
  # copy.feed(emulator.capture(state: true))
  # ```
  def capture(*, history : Bool = true, state : Bool = false) : String
    String.build { |io| capture(io, history: history, state: state) }
  end

  # :ditto:
  def capture(io : IO, *, history : Bool = true, state : Bool = false) : Nil
    if state
      capture_state(io, history)
    else
      @terminal.replay(io, history: history, alternate: @terminal.alternate_screen?, click_events: @click_events)
    end
  end

  # The modes a capture with state leaves alone: the alternate screen and
  # origin mode have their own sequences, DECCOLM clears the screen, the
  # cursor's visibility comes with its place, and synchronized output would
  # hold back what follows.
  private CAPTURE_SKIPPED = {Terminal::Mode::AltScreen, Terminal::Mode::Origin, Mode::Columns132,
                             Terminal::Mode::CursorVisible, Mode::SynchronizedOutput}

  private def capture_state(io : IO, history : Bool) : Nil
    t = @terminal
    io << "\e]2;" << t.title.delete(&.control?) << "\e\\" unless t.title.empty?
    io << "\e]1;" << t.icon_title.delete(&.control?) << "\e\\" unless t.icon_title.empty?
    t.replay(io, history: history, click_events: @click_events)
    capture_keyboard(io, @kitty_main.last)
    if t.alternate_screen?
      io << "\e[?1049h\e[H"
      t.replay(io, history: false, alternate: true, click_events: @click_events)
      capture_keyboard(io, @kitty_alt.last)
    end
    io << "\e[>4;" << @modify_other_keys << 'm' unless @modify_other_keys == 0
    MODES.each do |info|
      next if info.fixed || CAPTURE_SKIPPED.includes?(info.target)
      on = capture_mode?(info.target)
      next if on == power_on?(info)
      io << (info.dec ? "\e[?" : "\e[") << info.number << (on ? 'h' : 'l')
    end
    capture_margins(io)
  end

  private def capture_keyboard(io : IO, flags : KeyboardFlags) : Nil
    io << "\e[>" << flags.value << 'u' unless flags.none?
  end

  private def capture_mode?(mode : Mode | Terminal::Mode) : Bool
    mode.is_a?(Mode) ? @modes[mode] : @terminal.mode?(mode)
  end

  private def power_on?(info : ModeInfo) : Bool
    mode = info.target
    mode.is_a?(Mode) ? info.on : Terminal::POWER_ON.includes?(mode)
  end

  # Writes the scroll margins, then origin mode with the cursor's place in it.
  private def capture_margins(io : IO) : Nil
    t = @terminal
    top, bottom = t.margins
    left, right = t.side_margins
    vertical = !(top == 0 && bottom == t.rows - 1)
    horizontal = t.mode?(Terminal::Mode::LeftRightMargins) && !(left == 0 && right == t.cols - 1)
    if vertical || horizontal
      io << "\e7"
      io << "\e[" << top + 1 << ';' << bottom + 1 << 'r' if vertical
      io << "\e[" << left + 1 << ';' << right + 1 << 's' if horizontal
      io << "\e8"
    end
    return unless t.mode?(Terminal::Mode::Origin)
    x, y = t.cursor
    io << "\e[?6h\e[" << y - top + 1 << ';' << x - left + 1 << 'H'
  end
end
