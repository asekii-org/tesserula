# A terminal in a browser tab, running a program, the user's shell by default.
#
#   crystal run examples/terminal-browser.cr
#   crystal run examples/terminal-browser.cr -- htop
#   PORT=9000 crystal run examples/terminal-browser.cr
#
# Open the printed address. The terminal is drawn here, on the GPU, into the
# buffers of a `BufferEmbed`; the page only shows the pixels that changed and
# sends its input back over a WebSocket. Reloading the page keeps the program,
# and opening the address in another tab moves the terminal there. It ends when
# the program does.
#
# ctrl+shift+c copies, ctrl+shift+v pastes. The browser keeps a few keys for
# itself, such as ctrl+w and ctrl+t.
#
# Whoever has the address has your shell: it listens on this machine only, the
# address carries a secret, and other sites' pages are turned away.
require "c/sys/epoll"
require "c/sys/eventfd"
require "crypto/subtle"
require "http/server"
require "json"
require "random/secure"
require "../src/tesserula"
require "../src/tesserula/vt/runner"

alias Grid = Tesserula::Grid

# The file descriptors the embed watches, and its wakes, as one descriptor that
# Crystal's event loop can wait for.
class Poller
  EVENTS = {
    Grid::Ready::Read   => LibC::EPOLLIN,
    Grid::Ready::Write  => LibC::EPOLLOUT,
    Grid::Ready::Hangup => LibC::EPOLLHUP | LibC::EPOLLERR,
  }

  def initialize
    @epoll = LibC.epoll_create1(LibC::EPOLL_CLOEXEC)
    raise IO::Error.from_errno("epoll_create1") if @epoll < 0
    @waker = LibC.eventfd(0, LibC::EFD_CLOEXEC)
    raise IO::Error.from_errno("eventfd") if @waker < 0
    @io = IO::FileDescriptor.new(@epoll)
    watch(@waker, Grid::Ready::Read)
  end

  # Waits for *ready* on *fd* from now on; nil stops.
  def watch(fd : Int32, ready : Grid::Ready?) : Nil
    unless ready
      LibC.epoll_ctl(@epoll, LibC::EPOLL_CTL_DEL, fd, nil)
      return
    end
    event = LibC::EpollEvent.new
    event.events = EVENTS.sum(0_u32) { |flag, bits| ready.includes?(flag) ? bits : 0_u32 }
    event.data.fd = fd
    return if LibC.epoll_ctl(@epoll, LibC::EPOLL_CTL_MOD, fd, pointerof(event)) == 0
    return if LibC.epoll_ctl(@epoll, LibC::EPOLL_CTL_ADD, fd, pointerof(event)) == 0
    raise IO::Error.from_errno("epoll_ctl")
  end

  # Ends the current or the next `#wait`; any thread may call it.
  def wake : Nil
    one = 1_u64
    LibC.write(@waker, pointerof(one).as(Void*), sizeof(UInt64))
  end

  # Lets other fibers run until something is ready or *timeout* milliseconds
  # passed (nil: no limit).
  def wait(timeout : Int32?) : Nil
    return Fiber.yield if timeout == 0
    @io.read_timeout = timeout.try &.milliseconds
    Crystal::EventLoop.current.wait_readable(@io)
  rescue IO::TimeoutError
  end

  # Yields each watched descriptor that is ready, until none is.
  def each_ready(& : Int32, Grid::Ready ->) : Nil
    events = uninitialized LibC::EpollEvent[16]
    while (count = LibC.epoll_wait(@epoll, events.to_unsafe, events.size, 0)) > 0
      events.to_slice[0, count].each do |event|
        fd = event.data.fd
        next clear if fd == @waker
        ready = Grid::Ready::None
        EVENTS.each { |flag, bits| ready |= flag if event.events & bits != 0 }
        yield fd, ready
      end
    end
  end

  private def clear : Nil
    count = 0_u64
    LibC.read(@waker, pointerof(count).as(Void*), sizeof(UInt64))
  end
end

# One browser tab. Sending never blocks: a fiber of its own writes to the
# socket, and a tab that falls too far behind is dropped.
class Client
  BACKLOG = 256

  # Frames the tab has not shown yet, oldest first.
  getter frames = Deque(Grid::BufferEmbed::Frame).new

  @farewell = {HTTP::WebSocket::CloseCode::NormalClosure, ""}

  def initialize(@socket : HTTP::WebSocket)
    @outbox = Channel(String | Bytes).new(BACKLOG)
    @flushed = Channel(Nil).new
    spawn { write }
  end

  def send(message : String | Bytes) : Nil
    return if @outbox.closed?
    select
    when @outbox.send(message)
    else
      close("The page fell too far behind.")
    end
  end

  # Closes the socket once what was sent is out; the page shows *reason*, and
  # offers to connect again unless *code* is `GoingAway`.
  def close(reason : String, code : HTTP::WebSocket::CloseCode = :normal_closure) : Nil
    return if @outbox.closed?
    @farewell = {code, reason}
    @outbox.close
  end

  # Waits until the socket is closed, for at most *limit*.
  def flush(limit : Time::Span) : Nil
    select
    when @flushed.receive?
    when timeout(limit)
    end
  end

  private def write : Nil
    while message = @outbox.receive?
      @socket.send(message)
    end
    @socket.close(*@farewell)
  rescue IO::Error
    @outbox.close
  ensure
    @flushed.close
  end
end

# The terminal, its program and the embed, shown by one tab at a time.
class Host
  SIZES  = 1..8192
  SCALES = 0.5..8.0

  getter embed : Grid::BufferEmbed

  @client : Client? = nil
  @caret : Grid::Rect? = nil
  @selection = ""
  @started = false
  @ended = false

  def initialize(@argv : Array(String)?)
    # What a tab that opens later must hear again, by type.
    @state = {} of String => String
    @poller = Poller.new
    @surface = Grid::Surface.new(100, 30)
    @view = Tesserula::Terminal::View.new(@surface.root)
    @embed = Grid::BufferEmbed.new(@surface, Grid::Font.new("monospace", 12.0))
    @runner = Tesserula::VT::Runner.new(@view)
    connect_embed
    connect_view
    @surface.root.focus
  end

  # Runs the terminal until its program ends.
  def run : Nil
    until @ended
      @poller.each_ready { |fd, ready| @embed.ready(fd, ready) }
      @embed.update
      report_caret
      @poller.wait(@embed.timeout) unless @ended
    end
    if client = @client
      client.close("The program ended.", :going_away)
      client.flush(1.second)
    end
    @runner.close
    @embed.close
  end

  # Shows the terminal in *client* instead of the tab that had it.
  def attach(client : Client) : Nil
    if old = @client
      old.close("The terminal moved to another tab.")
      detach(old)
    end
    @client = client
    @state.each_value { |message| client.send(message) }
    @embed.suspended = false
    @embed.redraw
    @poller.wake
  end

  # Forgets *client*, unless another tab took over already.
  def detach(client : Client) : Nil
    return unless @client.same?(client)
    @client = nil
    client.frames.each { |frame| @embed.recycle(frame) }
    client.frames.clear
    @embed.leave
    @embed.active = false
    @embed.suspended = true
  end

  # Runs *message* of *client*, unless another tab took over.
  def receive(client : Client, message : Message) : Nil
    return unless @client.same?(client)
    message.apply(self)
    # Input does not wake the embed's host, which has to update it after.
    @poller.wake
  end

  # Fits the terminal to the page. The program starts with the first size, so
  # that it never sees a wrong one.
  def resize(width : Int32, height : Int32, scale : Float64) : Nil
    @embed.resize(width.clamp(SIZES), height.clamp(SIZES), scale.clamp(SCALES))
    return if @started
    @started = true
    @runner.start(@argv)
  end

  # Takes back the buffer of the oldest frame, which the page has shown.
  def shown : Nil
    @client.try &.frames.shift?.try { |frame| @embed.recycle(frame) }
  end

  private def connect_embed : Nil
    @embed.on_wake { @poller.wake }
    @embed.on_watch { |fd, ready| @poller.watch(fd, ready) }
    @embed.on_frame { |frame| show(frame) }
    @embed.on_pointer { |shape| tell("pointer", shape.css, keep: true) }
    @embed.on_copy { |text| tell("copy", text) }
    @embed.on_paste { tell("paste", nil) }
    # The page has no middle-click clipboard, so the selection stays here.
    @embed.on_select { |text| @selection = text }
    @embed.on_paste_selection { spawn { @embed.paste(@selection) } }
  end

  private def connect_view : Nil
    @view.terminal.on(Tesserula::Terminal::Event::Title) { |ev| tell("title", ev.text, keep: true) }
    @view.on_link { |link| tell("link", link.uri) }
    @runner.program.on_exit do
      @ended = true
      @poller.wake
    end
  end

  private def tell(type : String, value, *, keep : Bool = false) : Nil
    message = {type: type, value: value}.to_json
    @state[type] = message if keep
    @client.try &.send(message)
  end

  # Input methods open their list of candidates at the caret.
  private def report_caret : Nil
    caret = @embed.cursor_rect
    return if caret == @caret
    @caret = caret
    tell("caret", caret.try { |r| {r.x, r.y, r.width, r.height} }, keep: true)
  end

  # Sends *frame* and holds its buffer until the page has shown it, so that a
  # slow page slows the drawing down instead of queueing up pictures.
  private def show(frame : Grid::BufferEmbed::Frame) : Nil
    unless client = @client
      @embed.recycle(frame)
      return
    end
    client.frames << frame
    client.send(encode(frame))
  end

  # Little-endian UInt32s: width, height, count of rectangles, then x, y, width
  # and height of each; after them the RGBA rows of each rectangle.
  private def encode(frame : Grid::BufferEmbed::Frame) : Bytes
    pixels = @embed.pixels(frame)
    rects = frame.damage || [Grid::Rect.new(0, 0, frame.width, frame.height)]
    header = 12 + rects.size * 16
    io = IO::Memory.new(header + rects.sum { |r| r.width * r.height * 4 })
    {frame.width, frame.height, rects.size}.each { |n| io.write_bytes(n.to_u32, IO::ByteFormat::LittleEndian) }
    rects.each do |r|
      {r.x, r.y, r.width, r.height}.each { |n| io.write_bytes(n.to_u32, IO::ByteFormat::LittleEndian) }
    end
    rects.each do |r|
      r.height.times { |row| io.write(pixels[((r.y + row) * frame.width + r.x) * 4, r.width * 4]) }
    end
    io.to_slice
  end
end

# What the page sends: JSON objects told apart by their `type`.
abstract class Message
  include JSON::Serializable

  use_json_discriminator "type", {
    size: SizeMessage, shown: ShownMessage, active: ActiveMessage, visible: VisibleMessage,
    key: KeyMessage, text: TextMessage, preedit: PreeditMessage, paste: PasteMessage,
    motion: MotionMessage, button: ButtonMessage, scroll: ScrollMessage, leave: LeaveMessage,
  }

  abstract def apply(host : Host) : Nil
end

class SizeMessage < Message
  getter width : Int32
  getter height : Int32
  getter scale : Float64

  def apply(host : Host) : Nil
    host.resize(width, height, scale)
  end
end

class ShownMessage < Message
  def apply(host : Host) : Nil
    host.shown
  end
end

class ActiveMessage < Message
  getter value : Bool

  def apply(host : Host) : Nil
    host.embed.active = value
  end
end

class VisibleMessage < Message
  getter value : Bool

  def apply(host : Host) : Nil
    host.embed.suspended = !value
  end
end

class TextMessage < Message
  getter value : String

  def apply(host : Host) : Nil
    host.embed.text(value)
  end
end

class PreeditMessage < Message
  getter value : String

  def apply(host : Host) : Nil
    host.embed.preedit(value)
  end
end

class PasteMessage < Message
  getter value : String

  def apply(host : Host) : Nil
    host.embed.paste(value)
  end
end

class LeaveMessage < Message
  def apply(host : Host) : Nil
    host.embed.leave
  end
end

# Positions are device pixels; `mods` has the bits of `Tesserula::Mods`.
abstract class PointerMessage < Message
  getter x : Float64
  getter y : Float64
  getter mods : UInt8

  def modifiers : Tesserula::Mods
    Tesserula::Mods.new(mods)
  end
end

class MotionMessage < PointerMessage
  def apply(host : Host) : Nil
    host.embed.motion(x, y, modifiers)
  end
end

class ButtonMessage < PointerMessage
  getter button : Int32
  getter down : Bool

  def apply(host : Host) : Nil
    if down
      host.embed.press(x, y, button, modifiers)
    else
      host.embed.release(x, y, button, modifiers)
    end
  end
end

# `dx` and `dy` are device pixels when `precise`, else notches of a wheel.
class ScrollMessage < PointerMessage
  getter dx : Float64
  getter dy : Float64
  getter precise : Bool

  def apply(host : Host) : Nil
    embed = host.embed
    across, down = precise ? {dx / embed.cell_width, dy / embed.cell_height} : {dx, dy}
    embed.scroll(x, y, across, down, modifiers, precise: precise)
  end
end

# A `KeyboardEvent`: `key` is what the key gives in the user's layout, `code`
# where it is on the keyboard.
class KeyMessage < Message
  alias Key = Tesserula::Key

  # Keys told by their place, as `key` does not tell left from right.
  PLACES = {
    "ShiftLeft" => Key::LeftShift, "ShiftRight" => Key::RightShift,
    "ControlLeft" => Key::LeftControl, "ControlRight" => Key::RightControl,
    "AltLeft" => Key::LeftAlt, "AltRight" => Key::RightAlt,
    "MetaLeft" => Key::LeftSuper, "MetaRight" => Key::RightSuper,
  }

  # Keys whose names differ from those of `Tesserula::Key`.
  NAMES = {
    "ArrowUp" => Key::Up, "ArrowDown" => Key::Down, "ArrowLeft" => Key::Left, "ArrowRight" => Key::Right,
    "Enter" => Key::Return, "ContextMenu" => Key::Menu, "AltGraph" => Key::ISOLevel3Shift,
  }

  # Keys of the keypad, by what they give with and without num lock.
  KEYPAD = {
    "0" => Key::KP0, "1" => Key::KP1, "2" => Key::KP2, "3" => Key::KP3, "4" => Key::KP4,
    "5" => Key::KP5, "6" => Key::KP6, "7" => Key::KP7, "8" => Key::KP8, "9" => Key::KP9,
    "." => Key::KPDecimal, "," => Key::KPSeparator, "/" => Key::KPDivide, "*" => Key::KPMultiply,
    "-" => Key::KPSubtract, "+" => Key::KPAdd, "=" => Key::KPEqual, "Enter" => Key::KPEnter,
    "Home" => Key::KPHome, "End" => Key::KPEnd, "PageUp" => Key::KPPageUp, "PageDown" => Key::KPPageDown,
    "ArrowUp" => Key::KPUp, "ArrowDown" => Key::KPDown, "ArrowLeft" => Key::KPLeft, "ArrowRight" => Key::KPRight,
    "Clear" => Key::KPBegin, "Insert" => Key::KPInsert, "Delete" => Key::KPDelete,
  }

  # What the other keys give on a US keyboard.
  US = {
    "Minus" => '-', "Equal" => '=', "BracketLeft" => '[', "BracketRight" => ']', "Backslash" => '\\',
    "Semicolon" => ';', "Quote" => '\'', "Backquote" => '`', "Comma" => ',', "Period" => '.', "Slash" => '/',
    "Space" => ' ',
  }

  getter key : String
  getter code : String
  getter mods : UInt8
  getter action : UInt8

  def apply(host : Host) : Nil
    event.try { |ev| host.embed.key(ev) }
  end

  private def event : Tesserula::KeyEvent?
    return unless act = Tesserula::KeyAction.from_value?(action)
    modifiers = Tesserula::Mods.new(mods)
    text = key.size == 1 ? key : ""
    if named = named_key
      return Tesserula::KeyEvent.new(named, mods: modifiers, action: act, text: text)
    end
    return if text.empty?
    typed = text[0]
    base = us_char
    plain = modifiers.shift? || modifiers.level3? ? unshifted(typed, base) : typed.downcase
    Tesserula::KeyEvent.new(code: plain.ord.to_u32, mods: modifiers, action: act, text: text,
      shifted: modifiers.shift? && typed != plain ? typed.ord.to_u32 : 0_u32, base: base.try(&.ord.to_u32) || 0_u32)
  end

  private def named_key : Key?
    return KEYPAD[key]? if code.starts_with?("Numpad")
    PLACES[code]? || NAMES[key]? || (Key.parse?(key) if key.size > 1)
  end

  private def us_char : Char?
    US[code]? || code.lchop?("Key").try(&.[0]?.try(&.downcase)) || code.lchop?("Digit").try(&.[0]?)
  end

  # A letter without shift is its small one; for the rest the browser does not
  # say, so a US keyboard has to do.
  private def unshifted(typed : Char, base : Char?) : Char
    small = typed.downcase
    small != typed ? small : base || typed
  end
end

# Lets in only requests with the secret, made to this machine by its own page.
class Gate
  include HTTP::Handler

  def initialize(@token : String, port : Int32)
    @hosts = Set{"127.0.0.1:#{port}", "localhost:#{port}"}
  end

  def call(context : HTTP::Server::Context) : Nil
    request, response = context.request, context.response
    host = request.headers["Host"]?
    origin = request.headers["Origin"]?
    websocket = request.headers["Upgrade"]?.try(&.downcase) == "websocket"
    token = request.query_params["token"]? || ""
    unless host && @hosts.includes?(host) && (origin ? origin == "http://#{host}" : !websocket) &&
           Crypto::Subtle.constant_time_compare(token, @token)
      return response.respond_with_status(:forbidden)
    end
    response.headers["Cache-Control"] = "no-store"
    response.headers["Referrer-Policy"] = "no-referrer"
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Content-Security-Policy"] = "default-src 'none'; script-src 'unsafe-inline'; " \
                                                  "style-src 'unsafe-inline'; connect-src ws://#{host}; " \
                                                  "base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
    call_next(context)
  end
end

PAGE = {{ read_file("#{__DIR__}/terminal-browser.html") }}

host = Host.new(ARGV.empty? ? nil : ARGV)

sockets = HTTP::WebSocketHandler.new do |socket, _|
  client = Client.new(socket)
  socket.on_message do |json|
    host.receive(client, Message.from_json(json))
  rescue JSON::Error
    client.close("The page sent something unreadable.")
  end
  socket.on_close { host.detach(client) }
  host.attach(client)
end

# The port is part of what the gate checks, and is known once bound.
listener = TCPServer.new("127.0.0.1", (ENV["PORT"]? || "7681").to_i)
port = listener.local_address.port
token = Random::Secure.urlsafe_base64(24)

server = HTTP::Server.new([Gate.new(token, port), sockets] of HTTP::Handler) do |context|
  next context.response.respond_with_status(:not_found) unless context.request.path == "/"
  context.response.content_type = "text/html; charset=utf-8"
  context.response.print(PAGE)
end
server.bind(listener)
spawn { server.listen }

puts "http://127.0.0.1:#{port}/?token=#{token}"
host.run
server.close
