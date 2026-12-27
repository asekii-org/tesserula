require "../../tesserula"
require "../program"
require "../vt"
require "./runner/tmux_panes"

module Tesserula::VT
  # Runs a program in a `View`: what the program writes is read as
  # escape sequences, and keys, text, pastes, the mouse and focus go to it as
  # the bytes it expects.
  #
  # ```
  # surface = Tesserula::Grid::Surface.new(80, 24)
  # view = Tesserula::View.new(surface.root)
  # window = Tesserula::Window.new(surface)
  # window.serve(view)
  # runner = Tesserula::VT::Runner.new(view).start
  # runner.program.on_exit { window.close }
  # surface.root.focus
  # window.run
  # ```
  #
  # Search and copy mode of the view take keys and the mouse first; Shift with
  # the mouse selects unless the program asked for it (XTSHIFTESCAPE).
  class Runner
    # The `TERM` programs get.
    TERM = "xterm-256color"

    # How often and how much file data goes to programs reading files.
    private PUMP_MS    = 10
    private PUMP_BYTES = 256 * 1024
    # Milliseconds after mirrored output until the history is compressed.
    private COMPACT_MS = 1000

    getter view : View
    getter emulator : Emulator
    getter program : Program
    # Returns the records of programs that reported how to resume them
    # (OSC 7577), nil when the runner takes no reports. Set it before
    # `#start`: the program then gets `OSC7577_TOKEN` to sign them with.
    property resume : Resume::Records?
    # Returns the panes of the tmux control mode session running in the
    # program, shown over the view; nil when none runs.
    getter tmux_panes : TmuxPanes?

    # The buttons whose press went to the program, a bit each.
    @reported = 0
    @hold_timer : Grid::Timer?
    @pump_timer : Grid::Timer?
    # The drop the program is told about, and the cell a left press on a
    # program offering drags began at (nil: none, or the gesture began).
    @drop : Grid::DropOffer?
    @drag_from : {Int32, Int32}?
    # The action the target of a drag out chose last.
    @drag_chosen = DragAction::None
    @on_theme : Proc(Grid::Theme, Nil)?
    @closed = false
    @remote_input : Proc(Bytes, Nil)?
    @receiving = false
    @compact_timer : Grid::Timer?

    # Connects *view* to a new `Emulator` with *options* and a `Program`;
    # `#start` starts it. Programs see the name and version of tesserula unless
    # *options* name another terminal.
    def initialize(@view : View, options : Emulator::Options = Emulator::Options.new)
      if options.name == Emulator::Options.new.name
        options = options.copy_with(name: "tesserula", version: Tesserula::VERSION)
      end
      @emulator = Emulator.new(@view.terminal, options)
      @program = Program.new(@view)
      @emulator.on_output { |bytes| answer(bytes) }
      @view.on_region { follow_view }
      @emulator.on_signal_key { |byte| @program.pty.signal_for_key(byte) }
      @emulator.on_drag { |ev| dragged(ev) }
      @emulator.on_activation { |id| activate(id) }
      @emulator.on_tmux { |ev| tmux_changed(ev) }
      # A file of another machine cannot be fetched here.
      @emulator.on_open_url { |request| !request.remote && @view.open_link(request.url) }
      @emulator.file_transfer.try { |transfer| transfer.on_request { |request| ask_transfer(transfer, request) } }
      @emulator.on_resume do |pid, argv, cwd|
        if records = @resume
          argv ? records.report(pid, argv, cwd) : records.clear(pid)
        end
      end
      @program.on_output do |bytes|
        feed(bytes)
        watch_hold
        watch_transfer
      end
      @program.on_exit do |_|
        end_hold
        @emulator.exited
        @pump_timer.try(&.cancel)
        @pump_timer = nil
        @emulator.file_transfer.try(&.close)
        end_tmux
      end
      @emulator.focused = @view.region.focused? && surface.active?
      listen
      @on_theme = surface.on_theme { surface.after_frame { @emulator.color_scheme_changed unless @closed } }
    end

    # Starts *argv*, nil the user's shell, in *dir* with *env* added to the
    # environment, as `Program#start` does with `TERM` set to `TERM`.
    #
    # Raises `IO::Error` when a program runs already, the runner is connected
    # (`#connect`) or the program cannot be started.
    #
    # The program also gets `TERM_PROGRAM` and `TERM_PROGRAM_VERSION` from the
    # emulator's `Emulator::Options#name` and `#version`, and `TERM_FEATURES`.
    def start(argv : Array(String)? = nil, *, dir : String? = nil, env : Hash(String, String)? = nil) : self
      raise IO::Error.new("the runner mirrors a program") if connected?
      vars = {"TERM_PROGRAM"         => @emulator.options.name,
              "TERM_PROGRAM_VERSION" => @emulator.options.version,
              "TERM_FEATURES"        => @emulator.features}
      if records = @resume
        token = Random::Secure.hex(16)
        vars["OSC7577_TOKEN"] = token
        @emulator.resume_token = token
      end
      env.try { |given| vars.merge!(given) }
      @program.start(argv, dir: dir, env: vars, term: TERM)
      @resume.try { |records| records.leader = @program.pty.pid }
      self
    end

    # Lets the program's line survive `exec`, or no longer without *keep*;
    # returns its descriptor and pid for `#adopt` in the next image of this
    # process, nil when no program runs. Hand `Emulator#resume_token` and
    # `#resume` records on too.
    def hand_off(keep : Bool = true) : {Int32, Int32?}?
      @program.hand_off(keep)
    end

    # Takes over a program an earlier image of this process handed off: its
    # line's descriptor *fd*, its *pid* and the *token* it signs resume
    # reports with.
    #
    # Raises `IO::Error` when a program runs already.
    def adopt(fd : Int32, pid : Int32?, *, token : String? = nil) : self
      @program.adopt(fd, pid)
      @emulator.resume_token = token if token
      @resume.try { |records| records.leader = pid }
      self
    end

    # Disconnects the runner from its view: the program is stopped, and keys,
    # the mouse and theme changes no longer reach it. The view stays as it
    # is; close it apart, or give it to a new runner.
    def close(grace : Time::Span = 1.second) : Nil
      return if @closed
      @program.stop(grace)
      @closed = true
      end_hold
      {@hold_timer, @pump_timer, @compact_timer}.each &.try(&.cancel)
      @hold_timer = @pump_timer = @compact_timer = nil
      @remote_input = nil
      @emulator.file_transfer.try(&.close)
      @drop = nil
      @drag_from = nil
      end_tmux
      @on_theme.try { |block| surface.off_theme(block) }
      @on_theme = nil
    end

    # Makes the runner mirror a program that runs elsewhere instead of starting
    # its own: what the program writes comes in through `#receive`, and what
    # keys, text, pastes, the mouse and focus send goes to *input*. The
    # region's size in cells goes to *resize* instead of to the terminal,
    # whose size `#mirror_size` sets. Replies to queries in what comes in are
    # dropped, as the terminal of the program answers them.
    #
    # ```
    # runner.connect(->(bytes : Bytes) { socket.write(bytes) }, ->(cols : Int32, rows : Int32) { send_size(cols, rows) })
    # ```
    #
    # Raises `IO::Error` when a program runs here.
    def connect(input : Bytes ->, resize : Int32, Int32 ->) : self
      raise IO::Error.new("a program runs here") if @program.running?
      @remote_input = input
      @view.on_resize { |cols, rows| resize.call(cols, rows) }
      self
    end

    # Returns whether the runner mirrors a program that runs elsewhere.
    def connected? : Bool
      !@remote_input.nil?
    end

    # Feeds *data* to the emulator as the program's output, with what it
    # reports of the window brought up to date first.
    def feed(data : Bytes | String) : Nil
      sync_window
      @emulator.feed(data)
    end

    # Feeds *data*, which the mirrored program wrote, to the emulator.
    def receive(data : Bytes | String) : Nil
      @receiving = true
      feed(data)
    ensure
      @receiving = false
      @compact_timer ||= surface.after(COMPACT_MS) do
        @compact_timer = nil
        @view.terminal.compact
      end
    end

    # Gives the terminal of a connected runner the size of the mirrored one,
    # *cols* by *rows*.
    def mirror_size(cols : Int32, rows : Int32) : Nil
      term = @view.terminal
      return if cols <= 0 || rows <= 0 || {cols, rows} == term.size
      # The mirrored terminal blanks a prompt its shell draws again, and what
      # it draws then comes in: blanking it here too would lose a prompt
      # drawn before the resize.
      redraws = term.redraws_prompt?
      term.redraws_prompt = false
      term.resize(cols, rows)
      term.redraws_prompt = redraws
    end

    # Sends what the emulator says to the program.
    private def focus(focused : Bool) : Nil
      @emulator.focused = focused unless @tmux_panes
    end

    private def answer(bytes : Bytes) : Nil
      if input = @remote_input
        input.call(bytes) unless @receiving
      else
        @program.write(bytes)
      end
    end

    def closed? : Bool
      @closed
    end

    private def surface : Grid::Surface
      @view.region.surface
    end

    private def listen : Nil
      hear(Grid::Event::Input) { |ev| typed(ev) }
      hear(Grid::Event::Text) do |ev|
        next if @tmux_panes
        @emulator.text(ev.text)
        ev.stop
      end
      hear(Grid::Event::Paste) do |ev|
        next if @tmux_panes
        @emulator.paste(ev.text)
        ev.stop
      end
      # A mirror's server reports the region's focus itself; the window's
      # only this side knows.
      hear(Grid::Event::Focus) { focus(true) if @view.region.surface.active? && !connected? }
      hear(Grid::Event::Blur) { focus(false) if @view.region.surface.active? && !connected? }
      hear(Grid::Event::Activate) { focus(true) }
      hear(Grid::Event::Deactivate) { focus(false) }
      hear(Grid::Event::Press, first: true) { |ev| pressed(ev) }
      hear(Grid::Event::Click) { |ev| clicked(ev) }
      hear(Grid::Event::Release, first: true) { |ev| released(ev) }
      hear(Grid::Event::Motion, first: true) { |ev| moved(ev) }
      hear(Grid::Event::Leave, first: true) { |ev| left(ev) }
      hear(Grid::Event::Scroll, first: true) { |ev| scrolled(ev) }
      hear(Grid::Event::DragOver, first: true) { |ev| drag_over(ev) }
      hear(Grid::Event::DropOffered, first: true) { |ev| drop_offered(ev) }
    end

    # Handles events of type *type* while the runner is open; a region keeps
    # its handlers, so a closed runner passes them on.
    private def hear(type : T.class, *, first : Bool = false, &block : T ->) : Nil forall T
      region = @view.region
      region.on(T, first: first) { |ev| block.call(ev) unless @closed || !region.same?(@view.region) }
    end

    # Tells the emulator what XTWINOPS reports of the window.
    private def sync_window : Nil
      surface = self.surface
      @emulator.iconified = surface.suspended?
      @emulator.screen_pixels = surface.screen_pixels
    end

    # Follows the view to its new region.
    private def follow_view : Nil
      return if @closed
      @emulator.focused = @view.region.focused? && surface.active?
      listen
      return unless (panes = @tmux_panes) && (session = @emulator.tmux)
      panes.close
      @tmux_panes = TmuxPanes.new(@view, session)
    end

    # While tmux shows panes, what the program reads is tmux's control
    # channel: input goes to the panes alone.
    private def typed(ev : Grid::Event::Input) : Nil
      return if @tmux_panes
      return unless @emulator.key(ev.key)
      ev.stop
      @view.terminal.scroll_to_bottom unless ev.key.action.release?
    end

    # Whether the mouse with *mods* goes to the program rather than the view.
    private def reports?(mods : Mods) : Bool
      @tmux_panes.nil? && @emulator.mouse_tracking? && !@view.copying? && !@view.searching? &&
        (@emulator.shift_to_program? || !mods.shift?)
    end

    private def pressed(ev : Grid::Event::Press) : Nil
      @emulator.pressed
      unless reports?(ev.mods)
        if ev.button == 1 && @emulator.offers_drags? && !@view.copying? && !@view.searching?
          @drag_from = {ev.x, ev.y}
          ev.claim
        end
        return
      end
      ev.claim
      @reported |= 1 << ev.button if send(ev, Emulator::MouseAction::Press, ev.button, false)
    end

    # A plain click on the prompt moves the cursor there, as the shell asked
    # (OSC 133 A `click_events`).
    private def clicked(ev : Grid::Event::Click) : Nil
      return if ev.stopped? || ev.button != 1 || ev.count != 1 || !ev.mods.none?
      return if @tmux_panes || reports?(ev.mods) || @view.copying? || @view.searching?
      term = @view.terminal
      return unless term.view_offset == 0 && term.selected_text.nil?
      ev.stop if @emulator.click_prompt(ev.x, ev.y)
    end

    private def released(ev : Grid::Event::Release) : Nil
      if ev.button == 1 && @drag_from
        @drag_from = nil
        @emulator.drag_gesture_end
      end
      bit = 1 << ev.button
      return if @reported & bit == 0
      @reported &= ~bit
      ev.claim
      send(ev, Emulator::MouseAction::Release, ev.button, false)
    end

    private def moved(ev : Grid::Event::Motion) : Nil
      if ev.button == 1 && (from = @drag_from)
        ev.claim
        return if from == {ev.x, ev.y} || from[0] < 0
        @drag_from = {-1, -1}
        col, row, pixel = place(ev)
        @emulator.drag_gesture(col, row, pixel[0], pixel[1])
        return
      end
      held = ev.button != 0
      return unless held ? @reported & (1 << ev.button) != 0 : reports?(ev.mods)
      ev.claim if send(ev, Emulator::MouseAction::Motion, ev.button, held)
    end

    private def left(ev : Grid::Event::Leave) : Nil
      send(ev, Emulator::MouseAction::Leave, 0, false) if reports?(ev.mods)
    end

    private def scrolled(ev : Grid::Event::Scroll) : Nil
      return if @view.copying? || @view.searching?
      tracking = reports?(ev.mods)
      return if @emulator.mouse_tracking? && !tracking
      rows = ev.precise? || tracking ? ev.dy : ev.dy * @view.wheel_rows
      col, row, pixel = place(ev)
      d = ev.detail
      return unless @emulator.mouse_scroll(col, row, ev.dx, rows, ev.mods, pixel, wheel: !ev.precise?,
                      source: ScrollSource.new(d.source.value), phase: ScrollPhase.new(d.phase.value),
                      momentum: d.momentum?, inverted: d.inverted?)
      ev.claim
      ev.stop
    end

    private def send(ev : Grid::Event::Pointer, action : Emulator::MouseAction, button : Int32, held : Bool) : Bool
      col, row, pixel = place(ev)
      @emulator.mouse(action, button, col, row, ev.mods, held: held, pixel: pixel)
    end

    # The cell of *ev* on the screen, and its position in pixels.
    private def place(ev : Grid::Event::Pointer) : {Int32, Int32, {Int32, Int32}}
      term = @view.terminal
      width, height = term.cell_pixels
      col = ev.x.clamp(0, term.cols - 1)
      row = ev.y.clamp(0, term.rows - 1)
      px = ((ev.x + ev.px) * width).to_i.clamp(0, term.cols * width - 1)
      py = ((ev.y + ev.py) * height).to_i.clamp(0, term.rows * height - 1)
      {col, row, {px, py}}
    end

    # Tells the program about data dragged over it, when it takes drops.
    private def drag_over(ev : Grid::Event::DragOver) : Nil
      offer = ev.offer
      if offer.left?
        @emulator.drag_leave if @drop.same?(offer)
        @drop = nil if @drop.same?(offer)
        return
      end
      return unless @emulator.accepts_drops?
      @drop = offer
      col, row, pixel = place(ev)
      @emulator.drag_over(col, row, pixel[0], pixel[1], offer.mimes, vt_action(offer.actions))
      ev.stop
    end

    # Hands a drop to the program, which reads it through `DropRead`.
    private def drop_offered(ev : Grid::Event::DropOffered) : Nil
      return unless @emulator.accepts_drops?
      offer = ev.offer
      offer.keep
      @drop = offer
      col, row, pixel = place(ev)
      @emulator.drop(col, row, pixel[0], pixel[1], offer.mimes, vt_action(offer.actions))
      ev.stop
    end

    private def dragged(ev : DragEvent) : Nil
      case ev
      in DropAccept
        return unless offer = @drop
        action = grid_action(ev.action)
        offer.accept(ev.mimes.first?, action.none? ? Grid::DragAction::Copy : action,
          action.move? ? Grid::DragAction::Move : Grid::DragAction::Copy)
      in DropRead
        offer = @drop
        unless offer && offer.read(ev.mime) { |data| @emulator.drop_data(data) }
          @emulator.drop_data(nil)
        end
      in DropFinish
        @drop.try(&.finish(grid_action(ev.action)))
        @drop = nil
      in DragStart
        @drag_chosen = DragAction::None
        ok = surface.offer_drag(ev.mimes, grid_action(ev.actions)) { |u| drag_update(u) }
        @emulator.drag_started(ok)
      end
    end

    # Passes what happens to the program's drag on to it.
    private def drag_update(u : Grid::DragUpdate) : Nil
      case u.status
      in .target? then @emulator.drag_target(u.mime)
      in .action?
        @drag_chosen = vt_action(u.action)
        @emulator.drag_action(@drag_chosen)
      in .dropped? then @emulator.drag_dropped
      in .finished?
        # Wayland's dnd_finished: the target took the data with the action
        # negotiated last.
        @emulator.drag_finished(false, @drag_chosen)
      in .cancelled? then @emulator.drag_finished(true)
      in .request?
        return unless req = u.request
        @emulator.drag_request(req.mime) { |data| data ? req.reply(data) : req.fail }
      end
    end

    private def vt_action(action : Grid::DragAction) : DragAction
      DragAction.new(action.value & 3)
    end

    private def grid_action(action : DragAction) : Grid::DragAction
      Grid::DragAction.new(action.value)
    end

    # Ends a synchronized update (mode 2026) the program left open too long.
    private def watch_hold : Nil
      return if @hold_timer
      return unless left = @emulator.expire_update
      @hold_timer = surface.after(left) do
        @hold_timer = nil
        watch_hold
      end
    end

    # Sends file data to a program reading files while its input has room.
    # Asks the user, through `Grid::Surface#confirm`, whether the program may
    # send or fetch files; denied when no one can be asked.
    private def ask_transfer(transfer : FileTransfer, request : FileTransfer::Request) : Nil
      name = @program.pty.foreground_argv.try(&.first?).try { |arg| File.basename(arg) } || "A program"
      what = request.access.write? ? "write files to" : "read files from"
      asked = surface.confirm("#{name} wants to #{what} this computer. Allow it?") do |allowed|
        transfer.answer(request.id, allowed)
        watch_transfer
      end
      transfer.answer(request.id, false) unless asked
    end

    private def watch_transfer : Nil
      return if @pump_timer
      return unless (transfer = @emulator.file_transfer) && transfer.pending?
      @pump_timer = surface.after(PUMP_MS) do
        @pump_timer = nil
        transfer.pump(PUMP_BYTES) unless @program.pty.write_pending?
        watch_transfer
      end
    end

    private def end_hold : Nil
      @hold_timer.try(&.cancel)
      @hold_timer = nil
      @emulator.feed("\e[?2026l")
    end

    # Shows the panes of tmux control mode while it runs.
    private def tmux_changed(ev : TmuxEvent) : Nil
      return if @closed
      case ev
      in .started?
        return unless session = @emulator.tmux
        panes = @tmux_panes = TmuxPanes.new(@view, session)
        panes.focus if @view.region.focused?
      in .changed?
        @tmux_panes.try(&.update)
      in .ended?
        end_tmux
      end
    end

    private def end_tmux : Nil
      return unless panes = @tmux_panes
      @tmux_panes = nil
      focused = panes.region.focused? || panes.shown.any? { |id| panes.view?(id).try(&.region.focused?) }
      panes.close
      @view.region.focus if focused
    end

    # Asks the window for the XDG activation token the program wants.
    private def activate(id : String) : Nil
      asked = surface.request_activation_token do |token|
        token ? @emulator.activation_token(id, token) : @emulator.activation_failed(id, :failed)
      end
      @emulator.activation_failed(id, :unsupported) unless asked
    end
  end
end
