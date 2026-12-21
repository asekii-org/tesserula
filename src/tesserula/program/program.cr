require "../term/view"
require "./pty"

module Tesserula
  # Runs a program on a pseudo-terminal as large as a terminal, while the
  # terminal's surface is shown.
  #
  # What the program writes is handed on as it is, to write to the terminal
  # yourself: plain text as below, or through something that reads the escape
  # sequences of `TERM`, such as `Tesserula::VT::Runner`.
  #
  # ```
  # program = Tesserula::Program.new(view)
  # program.on_output { |bytes| view.terminal.write(String.new(bytes).scrub) }
  # program.on_exit { |status| view.terminal.write("exit #{status.try(&.exit_code)}\n") }
  # program.start(["ls", "-l"])
  # ```
  #
  # Handlers run on the thread of the surface; call it only from there.
  class Program
    # Returns the program that reads the keyboard: its process id, command line
    # and directory, nil where unknown.
    record Foreground, pid : Int32, argv : Array(String)?, directory : String?

    # Milliseconds one wake may read for, so a flood leaves time to draw.
    private READ_MS = 8.0
    # Milliseconds output pauses before the history is compressed.
    private COMPACT_MS = 1000
    # Milliseconds after output until the foreground program is looked up.
    private FOREGROUND_MS = 100

    getter view : Terminal::View
    getter pty = PTY.new
    # Returns how the program ended, nil while it runs and when it is unknown.
    getter status : Process::Status?
    # Returns the program that reads the keyboard, as last seen.
    getter foreground : Foreground?

    @buffer = Bytes.new(65536)
    @output_handlers = [] of Proc(Bytes, Nil)
    @exit_handlers = [] of Proc(Process::Status?, Nil)
    @foreground_handlers = [] of Proc(Foreground?, Nil)
    @written_at = 0.0
    @compact_timer : Grid::Timer?
    @foreground_timer : Grid::Timer?

    # Makes a place for a program as large as the terminal of *view*; `#start`
    # starts it.
    def initialize(@view : Terminal::View)
      @view.terminal.on(Terminal::Event::Resized) { resize }
    end

    # Calls *block* with what the program writes. The bytes are only good inside
    # the block, and a character may be split over two calls.
    def on_output(&block : Bytes ->) : Nil
      @output_handlers << ->(bytes : Bytes) { block.call(bytes); nil }
    end

    # Calls *block* once the program ended and all it wrote was handed on.
    def on_exit(&block : Process::Status? ->) : Nil
      @exit_handlers << ->(status : Process::Status?) { block.call(status); nil }
    end

    # Calls *block* when another program reads the keyboard, looked up soon after
    # output.
    def on_foreground(&block : Foreground? ->) : Nil
      @foreground_handlers << ->(foreground : Foreground?) { block.call(foreground); nil }
    end

    # Returns whether the program runs or still writes.
    def running? : Bool
      @pty.fd >= 0
    end

    # Starts *argv*, nil the user's shell (see `PTY#spawn`). Once it ended,
    # another may be started.
    #
    # Raises `IO::Error` when one runs already or it cannot be started.
    def start(argv : Array(String)? = nil, *, dir : String? = nil, env : Hash(String, String)? = nil,
              term : String = "dumb") : self
      cols, rows = @view.terminal.size
      @pty.spawn(argv, cols: cols, rows: rows, dir: dir, env: env, term: term)
      resize
      @status = nil
      watch
      self
    end

    # Lets the program's line survive `exec`, or no longer without *keep*;
    # returns its descriptor and the program's pid for `#adopt` in the next
    # image of this process, nil when no program runs.
    def hand_off(keep : Bool = true) : {Int32, Int32?}?
      return unless running?
      {@pty.keep_across_exec(keep), @pty.pid}
    end

    # Takes over a program an earlier image of this process handed off with
    # `#hand_off`: its line's descriptor *fd* and its *pid*.
    #
    # Raises `IO::Error` when a program runs already.
    def adopt(fd : Int32, pid : Int32?) : self
      raise IO::Error.new("a program runs already") if running?
      @pty = PTY.adopt(fd, pid)
      resize
      @status = nil
      watch
      self
    end

    # Writes *data* to the program, as typed; what it does not read now waits.
    def write(data : Bytes | String) : Nil
      return unless running?
      @pty.write(data.to_slice)
      watch
    end

    # Hangs up: the program gets SIGHUP, and SIGKILL when that does not end it
    # within *grace*. `#on_exit` handlers run once it is gone.
    def stop(grace : Time::Span = 1.second) : Nil
      return unless running?
      surface.unwatch(@pty.fd)
      @pty.close
      reap(Tesserula.now_ms + grace.total_milliseconds)
    end

    private def surface : Grid::Surface
      @view.region.surface
    end

    private def resize : Nil
      cols, rows = @view.terminal.size
      width, height = @view.terminal.cell_pixels
      @pty.resize(cols, rows, cols * width, rows * height)
    end

    private def watch : Nil
      ready = @pty.write_pending? ? Grid::Ready::Read | Grid::Ready::Write : Grid::Ready::Read
      surface.watch(@pty.fd, ready) { |got| service(got) }
    end

    private def service(ready : Grid::Ready) : Nil
      if ready.write?
        @pty.flush
        watch
      end
      return unless ready.read? || ready.hangup?
      start = Tesserula.now_ms
      loop do
        count = @pty.read(@buffer)
        return ended if count <= 0
        @output_handlers.each &.call(@buffer[0, count])
        # A handler may have stopped it.
        return unless running?
        break if Tesserula.now_ms - start >= READ_MS || !@pty.readable?
      end
      compact_later
      look_at_foreground
    end

    private def ended : Nil
      surface.unwatch(@pty.fd)
      @pty.close
      reap(Float64::INFINITY)
    end

    # Waits for the program without holding up the surface, killing it at
    # *deadline*.
    private def reap(deadline : Float64) : Nil
      if status = @pty.wait(false)
        @status = status
      elsif pid = @pty.pid
        if Tesserula.now_ms >= deadline
          Process.signal(Signal::KILL, pid) rescue nil
          deadline = Float64::INFINITY
        end
        surface.after(10) { reap(deadline) }
        return
      end
      @foreground_timer.try &.cancel
      @foreground_timer = nil
      tell_foreground(nil)
      @exit_handlers.each &.call(@status)
    end

    private def compact_later : Nil
      @written_at = Tesserula.now_ms
      @compact_timer ||= surface.after(COMPACT_MS) { compact }
    end

    private def compact : Nil
      left = COMPACT_MS - (Tesserula.now_ms - @written_at)
      @compact_timer = left > 0 ? surface.after(left) { compact } : nil
      @view.terminal.compact if left <= 0
    end

    private def look_at_foreground : Nil
      @foreground_timer ||= surface.after(FOREGROUND_MS) do
        @foreground_timer = nil
        tell_foreground(@pty.foreground_pid.try { |pid| Foreground.new(pid, PTY.process_argv(pid), PTY.process_cwd(pid)) })
      end
    end

    private def tell_foreground(foreground : Foreground?) : Nil
      return if foreground == @foreground
      @foreground = foreground
      @foreground_handlers.each &.call(foreground)
    end
  end
end
