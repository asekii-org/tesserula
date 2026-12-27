# A terminal inside a terminal: tesserula draws it on the GPU, and the terminal
# this runs in shows the frames as an image, by the kitty graphics protocol.
#
#   crystal run examples/terminal-in-terminal.cr            # your shell
#   crystal run examples/terminal-in-terminal.cr -- htop    # a program
#
# The outer terminal needs the graphics and the keyboard protocol of kitty;
# `examples/shell.cr` has both, so this runs in there too. Frames go through
# shared memory, or through the terminal's own line where that is not shared, as
# over ssh. After the first one only what changed is sent.
#
# The top row is the outer terminal's and shows the title. Everything else is
# the image. It ends when its program does.
#
# A selection goes to the primary selection, and ctrl+shift+c copies it, unless
# the outer terminal keeps those keys for itself, as kitty does.

require "base64"
require "compress/zlib"
require "../src/tesserula"
require "../src/tesserula/vt/runner"
require "./support/poller"

alias Grid = Tesserula::Grid
alias Key = Tesserula::Key
alias KeyEvent = Tesserula::KeyEvent

# What the outer terminal sends, decoded.

# Text without a key, as an input method commits it.
record Typed, text : String
record Pasted, text : String
record Focus, active : Bool

# *x* and *y* count from 0, in cells or, with mode 1016, in pixels. *button* is
# the number of the report without its flags.
record Mouse, action : MouseAction, x : Int32, y : Int32, button : Int32, mods : Tesserula::Mods

# The answer to a graphics command.
record Graphics, keys : Hash(String, String), message : String do
  def id : UInt32?
    keys["i"]?.try &.to_u32?
  end

  def ok? : Bool
    message == "OK"
  end
end

record CellSize, width : Int32, height : Int32
record KeyboardFlags
record ModeState, mode : Int32, known : Bool

# The answer to `CSI 5 n`: everything sent before it is done.
record Ready

# The answer to `CSI c`, which every terminal gives: what was asked before it
# and is not answered by now never will be.
record Attributes

# The outer terminal is gone.
record Hangup

alias Event = KeyEvent | Typed | Pasted | Focus | Mouse | Graphics | CellSize | KeyboardFlags | ModeState | Ready | Attributes | Hangup

enum MouseAction
  Press
  Release
  Move
  Scroll
end

# Turns the bytes of the outer terminal into events.
class Input
  # Keys by the number before a final `u`.
  KEYS = begin
    keys = {
         27 => Key::Escape,
         13 => Key::Return,
          9 => Key::Tab,
        127 => Key::Backspace,
      57358 => Key::CapsLock,
      57359 => Key::ScrollLock,
      57360 => Key::NumLock,
      57361 => Key::PrintScreen,
      57362 => Key::Pause,
      57363 => Key::Menu,
      57409 => Key::KPDecimal,
      57410 => Key::KPDivide,
      57411 => Key::KPMultiply,
      57412 => Key::KPSubtract,
      57413 => Key::KPAdd,
      57414 => Key::KPEnter,
      57415 => Key::KPEqual,
      57416 => Key::KPSeparator,
      57417 => Key::KPLeft,
      57418 => Key::KPRight,
      57419 => Key::KPUp,
      57420 => Key::KPDown,
      57421 => Key::KPPageUp,
      57422 => Key::KPPageDown,
      57423 => Key::KPHome,
      57424 => Key::KPEnd,
      57425 => Key::KPInsert,
      57426 => Key::KPDelete,
    }
    23.times { |i| keys[57376 + i] = Key::F13 + i }
    10.times { |i| keys[57399 + i] = Key::KP0 + i }
    # The media keys, then the modifiers.
    (Key::ISOLevel5Shift.value - Key::MediaPlay.value + 1).times { |i| keys[57428 + i] = Key::MediaPlay + i }
    keys
  end

  # Keys by the number before a final `~`.
  TILDE_KEYS = {
     2 => Key::Insert,
     3 => Key::Delete,
     5 => Key::PageUp,
     6 => Key::PageDown,
    13 => Key::F3,
    15 => Key::F5,
    17 => Key::F6,
    18 => Key::F7,
    19 => Key::F8,
    20 => Key::F9,
    21 => Key::F10,
    23 => Key::F11,
    24 => Key::F12,
  }

  # Keys with a final letter of their own.
  LETTER_KEYS = {
    'A' => Key::Up,
    'B' => Key::Down,
    'C' => Key::Right,
    'D' => Key::Left,
    'E' => Key::KPBegin,
    'F' => Key::End,
    'H' => Key::Home,
    'P' => Key::F1,
    'Q' => Key::F2,
    'S' => Key::F4,
  }

  @parser = Tesserula::VT::Parser.new
  @events = [] of Event
  @paste : String::Builder?

  # Yields the events *data* completes.
  def feed(data : Bytes, & : Event ->) : Nil
    @parser.feed(data, self)
    events, @events = @events, [] of Event
    events.each { |event| yield event }
  end

  # The parser calls the methods below.

  def print(rune : UInt32) : Nil
    text(rune.unsafe_chr.to_s)
  end

  def print_ascii(bytes : Bytes) : Nil
    text(String.new(bytes))
  end

  def execute(byte : UInt8) : Nil
    @paste.try &.write_byte(byte)
  end

  def csi_dispatch(params : Tesserula::VT::Params, prefix : UInt8, inter : UInt32, final : UInt8) : Nil
    case {prefix.unsafe_chr, final.unsafe_chr}
    when {'\0', 'I'} then @events << Focus.new(true)
    when {'\0', 'O'} then @events << Focus.new(false)
    when {'\0', 'n'} then @events << Ready.new if params[0] == 0
    when {'\0', 't'} then @events << CellSize.new(params[2], params[1]) if params[0] == 6
    when {'\0', '~'} then tilde(params)
    when {'\0', 'u'} then key(params, KEYS[params[0]]?)
    when {'\0', _}   then LETTER_KEYS[final.unsafe_chr]?.try { |named| key(params, named) }
    when {'<', 'M'}  then mouse(params, pressed: true)
    when {'<', 'm'}  then mouse(params, pressed: false)
    when {'?', 'u'}  then @events << KeyboardFlags.new
    when {'?', 'c'}  then @events << Attributes.new
    when {'?', 'y'}  then @events << ModeState.new(params[0], params[1].in?(1..3))
    end
  end

  # The clipboard, when it was asked for.
  def osc_dispatch(data : Bytes, bell : Bool) : Nil
    number, _, rest = String.new(data).partition(';')
    return unless number == "52"
    text = Base64.decode_string(rest.partition(';').last)
    @events << Pasted.new(text.scrub) unless text.empty?
  rescue Base64::Error
  end

  def apc_dispatch(data : Bytes) : Nil
    return unless data.first? === 'G'.ord
    control, _, message = String.new(data + 1).partition(';')
    keys = {} of String => String
    control.split(',') do |pair|
      name, _, value = pair.partition('=')
      keys[name] = value
    end
    @events << Graphics.new(keys, message)
  end

  def esc_dispatch(inter : UInt32, final : UInt8) : Nil
  end

  def dcs_hook(params : Tesserula::VT::Params, prefix : UInt8, inter : UInt32, final : UInt8) : Nil
  end

  def dcs_put(byte : UInt8) : Nil
  end

  def dcs_unhook : Nil
  end

  private def text(text : String) : Nil
    if paste = @paste
      paste << text
    else
      @events << Typed.new(text)
    end
  end

  private def tilde(params) : Nil
    case number = params[0]
    when 200
      @paste = String::Builder.new
    when 201
      @paste.try { |paste| @events << Pasted.new(paste.to_s.scrub) }
      @paste = nil
    else
      TILDE_KEYS[number]?.try { |named| key(params, named) }
    end
  end

  # `code:shifted:base ; modifiers:action ; text:text…`
  private def key(params, named : Key?) : Nil
    code = shifted = base = 0
    mods = action = 1
    text = ""
    field = 0
    params.each_group do |at, more|
      case field
      when 0
        code = params.wide(at)
        shifted = params.wide(at + 1) if more >= 1
        base = params.wide(at + 2) if more >= 2
      when 1
        mods = params[at, 1]
        action = params[at + 1, 1] if more >= 1
      when 2
        text = String.build do |io|
          (at..at + more).each { |i| params.wide(i).try { |rune| io << rune.unsafe_chr if rune > 0 } }
        end
      end
      field += 1
    end
    mods = Tesserula::Keys.mods_of(mods)
    action = Tesserula::KeyAction.from_value?(action) || Tesserula::KeyAction::Press
    @events << if named
      KeyEvent.new(named, mods: mods, action: action, text: text)
    else
      KeyEvent.new(code: code.to_u32, mods: mods, action: action, text: text, shifted: shifted.to_u32, base: base.to_u32)
    end
  end

  private def mouse(params, pressed : Bool) : Nil
    report = params[0]
    mods = Tesserula::Mods::None
    mods |= Tesserula::Mods::Shift if report.bits_set?(4)
    mods |= Tesserula::Mods::Alt if report.bits_set?(8)
    mods |= Tesserula::Mods::Control if report.bits_set?(16)
    action = case
             when report.bits_set?(64) then MouseAction::Scroll
             when report.bits_set?(32) then MouseAction::Move
             when pressed              then MouseAction::Press
             else                           MouseAction::Release
             end
    # Buttons from 128 on are the ones at the side.
    return if report.bits_set?(128)
    @events << Mouse.new(action, params[1, 1] - 1, params[2, 1] - 1, report & 3, mods)
  end
end

# Writes to the outer terminal from a fiber of its own, so that `#<<` never
# blocks and what is written in one go stays together.
class Outbox
  @queue = IO::Memory.new
  @filled = Channel(Nil).new(1)

  def initialize(@io : IO)
    spawn { write }
  end

  def <<(text : String) : self
    @queue << text
    select
    when @filled.send(nil)
    else
    end
    self
  end

  private def write : Nil
    loop do
      @filled.receive
      queue, @queue = @queue, IO::Memory.new
      @io.write(queue.to_slice)
      @io.flush
    end
  rescue IO::Error
    # The terminal is gone, which the reading side reports.
  end
end

# The terminal this runs in, already in raw mode.
class Outer
  # What it is asked before anything shows. A real image and an edit of it tell
  # more than its name or version would.
  PROBE = String.build do |io|
    io << "\e_Ga=q,i=1,s=1,v=1,f=24;AAAA\e\\"
    io << "\e_Ga=t,i=2,s=1,v=1,f=24,q=1;AAAA\e\\"
    io << "\e_Ga=f,i=2,r=1,x=0,y=0,s=1,v=1,f=24,X=1;AAAA\e\\"
    io << "\e_Ga=d,d=I,i=2,q=2\e\\"
    io << "\e[?u\e[?1016$p\e[16t"
  end

  # The alternate screen, all keys as escape codes with their releases, no
  # wrapping, no cursor, mouse, focus and marked pastes.
  ENTER = "\e[?1049h\e[>31u\e[?7l\e[?25l\e[?1003h\e[?1006h\e[?1004h\e[?2004h"
  LEAVE = "\e]22;default\e\\\e[?2004l\e[?1004l\e[?1016l\e[?1006l\e[?1003l\e[?25h\e[?7h\e[<u\e[?1049l"

  TIOCGWINSZ = 0x5413_u64

  record Size, columns : Int32, rows : Int32, cell_width : Int32, cell_height : Int32

  getter outbox : Outbox
  getter? shared_memory = false
  getter? partial = false
  getter? pixel_mouse = false

  @graphics = false
  @keyboard = false
  @cell : CellSize?
  @handler : Event -> Nil = ->(_event : Event) { }

  def initialize(@input_io : IO::FileDescriptor, @output_io : IO::FileDescriptor)
    @outbox = Outbox.new(@output_io)
    spawn { read }
    probe
  end

  # What it lacks to run this, nil when nothing.
  def lacks : String?
    return "This terminal has no kitty graphics." unless @graphics
    return "This terminal has no kitty keyboard protocol." unless @keyboard
    "This terminal does not tell the size of its cells." unless size
  end

  # Its size now, nil when it does not tell how large a cell is.
  def size : Size?
    window = Tesserula::LibPTY::Winsize.new
    return if Tesserula::LibPTY.ioctl(@output_io.fd, TIOCGWINSZ, pointerof(window)) != 0
    columns, rows = window.ws_col.to_i, window.ws_row.to_i
    return if columns == 0 || rows == 0
    if window.ws_xpixel > 0 && window.ws_ypixel > 0
      Size.new(columns, rows, window.ws_xpixel.to_i // columns, window.ws_ypixel.to_i // rows)
    elsif cell = @cell
      Size.new(columns, rows, cell.width, cell.height)
    end
  end

  # Takes the screen; events go to *handler* from here on.
  def enter(&handler : Event -> Nil) : Nil
    @handler = handler
    @outbox << ENTER
    @outbox << "\e[?1016h" if pixel_mouse?
  end

  # Gives the screen back, and waits for what is still on its way here, which
  # the shell would take for typing.
  def leave : Nil
    @outbox << LEAVE
    ask("") { }
  end

  private def probe : Nil
    name = SharedMemory.create(Bytes.new(3))
    ask("#{PROBE}\e_Ga=q,i=3,s=1,v=1,f=24,t=s;#{Base64.strict_encode(name)}\e\\") do |event|
      case event
      when Graphics
        case event.id
        when 1 then @graphics = event.ok?
        when 2 then @partial = event.ok? && event.keys.has_key?("r")
        when 3 then @shared_memory = event.ok?
        end
      when KeyboardFlags then @keyboard = true
      when CellSize      then @cell = event if event.width > 0 && event.height > 0
      when ModeState     then @pixel_mouse = event.known if event.mode == 1016
      end
    end
  ensure
    SharedMemory.delete(name) if name
  end

  # Sends *request* and hands over the answers, until all are in or *limit* is
  # over.
  private def ask(request : String, limit : Time::Span = 2.seconds, &answer : Event -> Nil) : Nil
    answered = Channel(Nil).new
    @handler = ->(event : Event) do
      event.is_a?(Attributes | Hangup) ? answered.close : answer.call(event)
      nil
    end
    @outbox << "#{request}\e[c"
    select
    when answered.receive?
    when timeout(limit)
    end
  end

  private def read : Nil
    input = Input.new
    buffer = Bytes.new(16 * 1024)
    while (count = @input_io.read(buffer)) > 0
      input.feed(buffer[0, count]) { |event| @handler.call(event) }
    end
    @handler.call(Hangup.new)
  rescue IO::Error
    @handler.call(Hangup.new)
  end
end

# POSIX shared memory, which Linux keeps as files.
module SharedMemory
  DIRECTORY = "/dev/shm"

  # Returns the name of a new object that holds *data*. Who reads it deletes it.
  def self.create(data : Bytes) : String
    name = "/tesserula-#{Random::Secure.hex(8)}"
    File.open("#{DIRECTORY}#{name}", "w", 0o600, &.write(data))
    name
  end

  def self.delete(name : String) : Nil
    File.delete?("#{DIRECTORY}#{name}")
  end
end

# Shows the frames of an embed as one image of the outer terminal. A frame goes
# back to the embed once the terminal has taken it, so a slow terminal slows
# drawing instead of piling up frames.
#
# Not every terminal answers an image it has taken, konsole for one. So each
# frame ends in a request for the terminal's status, which all answer in order,
# and graphics commands (`q=1`) are answered only when they fail.
class Canvas
  # A frame on its way, and its shared memory.
  record Flight, frame : Grid::BufferEmbed::Frame, whole : Bool, objects = [] of String

  # Most of what base64 may carry in one escape code.
  CHUNK = 4096

  getter id : UInt32 = Random.rand(1_u32..UInt32::MAX)

  # Why the terminal shows nothing, nil while it does.
  getter failure : String?

  @flights = Deque(Flight).new
  @size : {Int32, Int32}?
  @partial : Bool

  # The image starts at *row*, counted from 1.
  def initialize(@embed : Grid::BufferEmbed, @outer : Outer, @row : Int32)
    @partial = @outer.partial?
  end

  def show(frame : Grid::BufferEmbed::Frame) : Nil
    pixels = @embed.pixels(frame)
    size = {frame.width, frame.height}
    damage = frame.damage if @partial && @size == size
    @size = size
    flight = Flight.new(frame, whole: damage.nil?)
    @flights << flight
    @outer.outbox << "\e[?2026h"
    if damage
      damage.each do |rect|
        send(flight, "a=f,r=1,X=1,x=#{rect.x},y=#{rect.y},s=#{rect.width},v=#{rect.height}", cut(pixels, frame.width, rect), "a=f,")
      end
    else
      @outer.outbox << "\e[#{@row};1H"
      send(flight, "a=T,p=1,C=1,s=#{frame.width},v=#{frame.height}", pixels[0, frame.width * frame.height * 4])
    end
    @outer.outbox << "\e[?2026l\e[5n"
  end

  # The terminal has taken the oldest frame.
  def landed : Nil
    return unless flight = @flights.shift?
    flight.objects.each { |name| SharedMemory.delete(name) }
    @embed.recycle(flight.frame)
  end

  # A command of the oldest frame failed.
  def failed(event : Graphics) : Nil
    return unless flight = @flights.first?
    return @failure = event.message if flight.whole
    # The terminal dropped the image, so start over with a whole frame.
    @size = nil
    @embed.redraw
  end

  # Takes the image off the screen.
  def clear : Nil
    @outer.outbox << "\e_Ga=d,d=I,i=#{@id},q=2\e\\"
  end

  # Deletes shared memory the terminal never read.
  def close : Nil
    @flights.each &.objects.each { |name| SharedMemory.delete(name) }
    @flights.clear
  end

  # *again* are the keys every further chunk has to repeat.
  private def send(flight : Flight, keys : String, pixels : Bytes, again = "") : Nil
    keys = "#{keys},i=#{@id},f=32,q=1"
    if @outer.shared_memory?
      name = SharedMemory.create(pixels)
      flight.objects << name
      @outer.outbox << "\e_G#{keys},t=s;#{Base64.strict_encode(name)}\e\\"
    else
      @outer.outbox << chunks("#{keys},o=z", Base64.strict_encode(deflate(pixels)), again)
    end
  end

  private def chunks(keys : String, data : String, again : String) : String
    String.build(data.bytesize + data.bytesize // CHUNK * 24 + 128) do |io|
      0.step(to: data.bytesize, by: CHUNK, exclusive: true) do |at|
        more = at + CHUNK < data.bytesize ? 1 : 0
        io << "\e_G"
        at == 0 ? (io << keys << ',') : (io << again << "q=1,")
        io << "m=" << more << ';'
        io.write(data.to_slice[at, Math.min(CHUNK, data.bytesize - at)])
        io << "\e\\"
      end
    end
  end

  private def deflate(pixels : Bytes) : Bytes
    packed = IO::Memory.new
    Compress::Zlib::Writer.open(packed, Compress::Deflate::BEST_SPEED, &.write(pixels))
    packed.to_slice
  end

  # The pixels of *rect* alone, out of an image *width* pixels wide.
  private def cut(pixels : Bytes, width : Int32, rect : Grid::Rect) : Bytes
    row = rect.width * 4
    part = Bytes.new(row * rect.height)
    rect.height.times do |y|
      pixels[((rect.y + y) * width + rect.x) * 4, row].copy_to(part + y * row)
    end
    part
  end
end

# Runs the inner terminal: feeds it what the outer one sends, and draws when
# there is something to draw.
class Host
  # Rows of the outer terminal above the image.
  HEADER = 1

  SIZES  = 1..8192
  SCALES = 0.5..8.0

  @poller = Poller.new
  @surface = Grid::Surface.new(100, 30)
  @size : Outer::Size?
  @title = ""
  @selection = ""
  @held = false
  @started = false
  @ended = false
  @failure : String?
  @row_height : Float64

  def initialize(@outer : Outer, @argv : Array(String)?)
    @view = Tesserula::Terminal::View.new(@surface.root)
    @embed = Grid::BufferEmbed.new(@surface, Grid::Font.new("monospace", 12.0))
    # How high a row is at scale 1, to match the outer terminal's.
    @row_height = @embed.cell_height / @embed.scale
    @runner = Tesserula::VT::Runner.new(@view)
    @canvas = Canvas.new(@embed, @outer, HEADER + 1)
    connect
    @surface.root.focus
  end

  # Runs until the program ends. Returns why it could not go on, if so.
  def run : String?
    @outer.enter { |event| receive(event) }
    @embed.active = true
    resize
    until @ended
      @poller.each_ready { |fd, ready| @embed.ready(fd, ready) }
      @embed.update
      @poller.wait(@embed.timeout) unless @ended
    end
    @failure
  ensure
    @canvas.clear
    @outer.leave
    @canvas.close
    @runner.close
    @embed.close
  end

  def stop(failure : String? = nil) : Nil
    @failure ||= failure
    @ended = true
    @poller.wake
  end

  # Takes over the outer terminal's size, and starts the program with the first.
  def resize : Nil
    return unless size = @outer.size
    @size = size
    width = (size.columns * size.cell_width).clamp(SIZES)
    height = (Math.max(size.rows - HEADER, 1) * size.cell_height).clamp(SIZES)
    @embed.resize(width, height, (size.cell_height / @row_height).clamp(SCALES))
    draw_header
    unless @started
      @started = true
      @runner.start(@argv)
    end
    @poller.wake
  end

  private def connect : Nil
    @embed.on_wake { @poller.wake }
    @embed.on_watch { |fd, ready| @poller.watch(fd, ready) }
    @embed.on_frame { |frame| @canvas.show(frame) }
    @embed.on_pointer { |shape| @outer.outbox << "\e]22;#{shape.css}\e\\" }
    @embed.on_attention { @outer.outbox << "\a" }
    @embed.on_copy { |text| copy('c', text) }
    @embed.on_select do |text|
      @selection = text
      copy('p', text)
    end
    # The answer comes as a paste, if the outer terminal allows it.
    @embed.on_paste { @outer.outbox << "\e]52;c;?\e\\" }
    @embed.on_paste_selection { spawn { paste(@selection) } }
    @view.terminal.on(Tesserula::Terminal::Event::Title) do |event|
      @title = event.text
      draw_header
    end
    @runner.program.on_exit { stop }
  end

  private def receive(event : Event) : Nil
    case event
    in KeyEvent then @embed.key(event)
    in Typed    then @embed.text(event.text)
    in Pasted   then @embed.paste(event.text)
    in Focus    then @embed.active = event.active
    in Mouse    then mouse(event)
    in Graphics
      return if event.ok? || event.id != @canvas.id
      @canvas.failed(event)
      @canvas.failure.try { |reason| stop("The terminal refused the image: #{reason}") }
    in Ready  then @canvas.landed
    in Hangup then stop
    in CellSize, KeyboardFlags, ModeState, Attributes
    end
    # Input alone does not wake the loop.
    @poller.wake
  end

  private def mouse(event : Mouse) : Nil
    return unless size = @size
    x, y = event.x.to_f, event.y.to_f
    unless @outer.pixel_mouse?
      x = (x + 0.5) * size.cell_width
      y = (y + 0.5) * size.cell_height
    end
    y -= HEADER * size.cell_height
    # The header is not the embed's, unless a drag goes there.
    return @embed.leave if y < 0 && !@held

    case event.action
    in .press?
      @held = true
      @embed.press(x, y, event.button + 1, event.mods)
    in .release?
      @held = false
      @embed.release(x, y, event.button + 1, event.mods)
    in .move?
      @embed.motion(x, y, event.mods)
    in .scroll?
      across, down = { {0, -1}, {0, 1}, {-1, 0}, {1, 0} }[event.button]
      @embed.scroll(x, y, across.to_f, down.to_f, event.mods, precise: false)
    end
  end

  private def paste(text : String) : Nil
    @embed.paste(text)
    @poller.wake
  end

  private def copy(target : Char, text : String) : Nil
    @outer.outbox << "\e]52;#{target};#{Base64.strict_encode(text)}\e\\"
  end

  private def draw_header : Nil
    title = @title.delete(&.control?)
    @outer.outbox << "\e[H\e[48;5;238;38;5;252m\e[2K #{title.empty? ? "tesserula" : title}\e[0m"
  end
end

abort "Run this in a terminal." unless STDIN.tty? && STDOUT.tty?

# Nothing in the block may exit, or the terminal stays raw.
failure = STDIN.raw do
  outer = Outer.new(STDIN, STDOUT)
  outer.lacks || begin
    host = Host.new(outer, ARGV.empty? ? nil : ARGV)
    Signal::WINCH.trap { host.resize }
    {Signal::TERM, Signal::HUP, Signal::INT}.each &.trap { host.stop }
    host.run
  end
end
abort failure if failure
