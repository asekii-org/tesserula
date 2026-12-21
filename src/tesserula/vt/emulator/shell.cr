require "uri"

# Shell integration: marks of prompts, command lines and output.
class Tesserula::VT::Emulator
  # How the shell takes clicks in its prompt (OSC 133 A `click_events`):
  # 0 not at all, 1 with absolute rows, 2 with rows from the prompt's top.
  @click_events = 0

  # OSC 133: `A` starts a prompt (`k=s` a secondary one), `P` marks one more
  # prompt line, `B` ends the prompt, `C` starts the output (with the command
  # line as `cmdline_url=`, %-escaped UTF-8, or as `cmdline=`, quoted as
  # printf %q quotes, which runs to the end), `D;code` ends the command.
  private def osc_mark(arg : String) : Nil
    kind, _, rest = arg.partition(';')
    options = rest.split(';')
    case kind
    when "A"
      if options.includes?("k=s")
        @terminal.mark_prompt(continuation: true)
      else
        prompt_started(options.find(&.starts_with?("click_events=")).try(&.lchop("click_events=").to_i?) || 0)
      end
    when "P"
      if options.any?(&.in?("k=s", "k=c"))
        @terminal.mark_prompt(continuation: true)
      elsif options.none?(&.starts_with?("k=")) || options.includes?("k=i")
        # Right after `A` it names the same row again.
        prompt_started(@click_events) unless @terminal.cell(0, @terminal.cursor[1]).mark.prompt?
      end
    when "C" then @terminal.mark_output(given_command_line(rest))
    when "D" then @terminal.mark_command_finished(options.first?.try(&.to_i?))
    end
  end

  # The command line in the options of an OSC 133 C mark, nil without one.
  private def given_command_line(options : String) : String?
    until options.empty?
      option, _, rest = options.partition(';')
      if line = option.lchop?("cmdline_url=")
        return URI.decode(line).scrub
      elsif option.starts_with?("cmdline=")
        # %q quoting escapes `;`, so the line runs to the end.
        return shell_unquote(options.lchop("cmdline=")).scrub
      end
      options = rest
    end
  end

  private def prompt_started(click_events : Int32) : Nil
    @click_events = click_events.in?(1, 2) ? click_events : 0
    @said_command_line = nil
    @terminal.mark_prompt
    drop_statuses { |status| !status.state.done? && !status.state.error? }
  end

  # Removes the program statuses the block selects.
  private def drop_statuses(& : Terminal::ProgramStatus -> Bool) : Nil
    @terminal.statuses.each { |status| @terminal.clear_status(status.id) if yield status }
  end

  # The command line OSC 633 E gave for the output to come.
  @said_command_line : String? = nil

  # OSC 633 (VS Code): `A`, `B`, `C` and `D;code` as in OSC 133,
  # `E;command line` and `P;Cwd=dir`; values escape `\\` and `\xHH`.
  private def osc_vscode(arg : String) : Nil
    kind, _, rest = arg.partition(';')
    case kind
    when "A" then prompt_started(0)
    when "C" then @terminal.mark_output(@said_command_line)
    when "D" then @terminal.mark_command_finished(rest.partition(';')[0].to_i?)
    when "E" then @said_command_line = vscode_unescape(rest.partition(';')[0])
    when "P"
      key, _, value = rest.partition('=')
      local_directory(vscode_unescape(value)) if key == "Cwd"
    end
  end

  # Sends a left click at column *x*, row *y* of the screen to a shell that
  # asked for clicks in its prompt (OSC 133 A `click_events`), when the cursor
  # is at a prompt on the main screen at or above *y*; returns whether it did.
  def click_prompt(x : Int32, y : Int32) : Bool
    return false if @click_events == 0 || @terminal.alternate_screen? || !@terminal.cursor_visible?
    return false unless 0 <= x < @terminal.cols && 0 <= y < @terminal.rows
    return false unless top = prompt_top
    return false if y < top
    row = @click_events == 2 ? y - top : y
    csi_reply { |io| io << "<0;" << x + 1 << ';' << row + 1 << 'M' }
    flush
    true
  end

  # The row the prompt at the cursor starts on, nil when the cursor is not in one.
  private def prompt_top : Int32?
    @terminal.cursor[1].downto(0) do |y|
      mark = @terminal.cell(0, y).mark
      return if mark.output?
      return y if mark.prompt? || mark.continuation?
    end
  end

  private def reset_shell : Nil
    @click_events = 0
    @said_command_line = nil
  end

  # Undoes the quoting printf %q gives *text* in bash and zsh: backslash
  # escapes, '...', "..." and ANSI-C $'...'.
  private def shell_unquote(text : String) : String
    bytes = IO::Memory.new
    reader = Char::Reader.new(text)
    while reader.has_next?
      c = reader.current_char
      reader.next_char
      case c
      when '\\'
        if reader.has_next?
          bytes << reader.current_char
          reader.next_char
        end
      when '\''
        while reader.has_next? && reader.current_char != '\''
          bytes << reader.current_char
          reader.next_char
        end
        reader.next_char if reader.has_next?
      when '"'
        while reader.has_next? && reader.current_char != '"'
          if reader.current_char == '\\' && reader.peek_next_char.in?('"', '\\', '$', '`')
            reader.next_char
          end
          bytes << reader.current_char
          reader.next_char
        end
        reader.next_char if reader.has_next?
      when '$'
        if reader.has_next? && reader.current_char == '\''
          reader.next_char
          reader = ansi_c(reader, bytes)
        else
          bytes << c
        end
      else
        bytes << c
      end
    end
    String.new(bytes.to_slice)
  end

  # Reads an ANSI-C quoted string up to its closing quote into *bytes*;
  # returns the reader past it (`Char::Reader` is a struct).
  private def ansi_c(reader : Char::Reader, bytes : IO::Memory) : Char::Reader
    while reader.has_next?
      c = reader.current_char
      reader.next_char
      return reader if c == '\''
      unless c == '\\' && reader.has_next?
        bytes << c
        next
      end
      e = reader.current_char
      reader.next_char
      case e
      when 'a'      then bytes.write_byte(7)
      when 'b'      then bytes.write_byte(8)
      when 'e', 'E' then bytes.write_byte(27)
      when 'f'      then bytes.write_byte(12)
      when 'n'      then bytes.write_byte(10)
      when 'r'      then bytes.write_byte(13)
      when 't'      then bytes.write_byte(9)
      when 'v'      then bytes.write_byte(11)
      when 'c'
        if reader.has_next?
          bytes.write_byte(reader.current_char.ord.to_u8! & 0x1f)
          reader.next_char
        end
      when '0'..'7'
        n, reader = digits(reader, e.to_i, 8, 2)
        bytes.write_byte(n.to_u8!)
      when 'x'
        n, reader = digits(reader, 0, 16, 2)
        bytes.write_byte(n.to_u8!)
      when 'u', 'U'
        n, reader = digits(reader, 0, 16, e == 'u' ? 4 : 8)
        bytes << (n.in?(0..0x10ffff) && !n.in?(0xd800..0xdfff) ? n.unsafe_chr : Char::REPLACEMENT)
      else
        bytes << e
      end
    end
    reader
  end

  # Reads up to *count* more digits in *base* after *value*; returns the
  # number and the reader past them.
  private def digits(reader : Char::Reader, value : Int32, base : Int32, count : Int32) : {Int32, Char::Reader}
    count.times do
      d = reader.has_next? ? reader.current_char.to_i?(base) : nil
      break unless d
      value = value * base + d
      reader.next_char
    end
    {value, reader}
  end

  # Undoes OSC 633's escapes: `\\` and `\\xHH`.
  private def vscode_unescape(text : String) : String
    return text unless text.includes?('\\')
    String.build do |io|
      reader = Char::Reader.new(text)
      while reader.has_next?
        c = reader.current_char
        reader.next_char
        if c == '\\' && reader.current_char == '\\'
          io << '\\'
          reader.next_char
        elsif c == '\\' && reader.current_char == 'x' && (n = text.byte_slice?(reader.pos + 1, 2).try(&.to_u8?(16)))
          io.write_byte(n)
          3.times { reader.next_char }
        else
          io << c
        end
      end
    end.scrub
  end
end
